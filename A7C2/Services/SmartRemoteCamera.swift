@preconcurrency import Foundation
import UIKit
import Network

private struct SmartMethodError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

private class CameraHTTPDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class SmartFrameReceiver: CameraHTTPDelegate, URLSessionDataDelegate {
    // URLSession serializes delegate callbacks. Only the newest complete JPEG
    // crosses to the monitor, even when rendering is slower than the camera.
    private var packets = SmartRemotePackets()
    private let lock = NSLock()
    private var image: Data?
    private var failure: Error?
    func next() throws -> UIImage {
        lock.lock()
        let data = image, error = failure
        image = nil
        lock.unlock()
        if let error { throw error }
        guard let data else { throw CameraError.frameUnavailable }
        guard let result = UIImage(data: data) else { throw CameraError.invalidImage }
        return result
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler((response as? HTTPURLResponse)?.statusCode == 200 ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            if let jpeg = try packets.append(data) {
                lock.lock(); image = jpeg; lock.unlock()
            }
        } catch {
            lock.lock(); failure = error; lock.unlock()
            dataTask.cancel()
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); defer { lock.unlock() }
        if failure == nil { failure = error ?? CameraError.unsupported("机身结束了实时画面。") }
    }
}

@MainActor final class SmartRemoteCamera: CameraFileCapture {
    private let address: String
    private let http: URLSession
    private let configuration: URLSessionConfiguration
    private var model = "Sony Smart Remote"
    private var endpoint: URL?
    private var methods = Set<String>()
    private var sequence = 0
    private var stream: URLSession?
    private var receiver: SmartFrameReceiver?
    private var firstFrame: UIImage?
    private var active = true
    private var choices: [Int: [Int64: Any]] = [:]
    private(set) var properties: [RemoteProperty] = []
    private(set) var information: CameraSessionInfo?
    private(set) var liveViewError: String?
    var capabilities: CameraCapabilities {
        .init(exposure: properties.contains { $0.writable }, capture: methods.contains("actTakePicture"), liveView: information?.liveView == true)
    }

    private static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return config
    }
    init(address: String, configuration: URLSessionConfiguration? = nil) {
        self.configuration = configuration ?? Self.configuration()
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        http = URLSession(configuration: self.configuration, delegate: CameraHTTPDelegate(), delegateQueue: nil)
    }
    private func rpc(_ method: String, _ params: [Any] = []) async throws -> [Any] {
        try Task.checkCancellation()
        guard active, let endpoint else { throw CameraError.disconnected }
        sequence += 1
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["method": method, "params": params, "id": sequence, "version": "1.0"]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await http.data(for: request)
        guard active, (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MonitorWireError.malformed }
        if let error = object["error"] as? [Any] {
            throw SmartMethodError(reason: "智能遥控 \(method)：\(error.map { String(describing: $0) }.joined(separator: " "))")
        }
        guard let result = object["result"] as? [Any] else { throw MonitorWireError.malformed }
        return result
    }
    private func available() async throws -> Set<String> {
        guard let names = try await rpc("getAvailableApiList").first as? [String] else { throw MonitorWireError.malformed }
        return Set(names)
    }
    func connect() async throws {
        var candidates: [URL]
        if IPv4Address(address) != nil {
            candidates = [8080, 10000].compactMap { URL(string: "http://\(address):\($0)/sony/camera") }
            let host = address
            if let location = await Task.detached(operation: { SmartServiceDiscovery.location(host: host) }).value,
               let (data, response) = try? await http.data(from: location),
               (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 256 * 1024 {
                let description = SmartDescription(), parser = XMLParser(data: data)
                parser.shouldProcessNamespaces = true
                parser.delegate = description
                if parser.parse(), let url = description.actionURL, url.scheme == "http", url.host == host, url.user == nil {
                    candidates.removeAll { $0 == url }
                    candidates.insert(url, at: 0)
                    if !description.model.isEmpty { model = description.model }
                }
            }
        } else if let url = URL(string: address), url.scheme == "http", let host = url.host,
                  IPv4Address(host) != nil, url.user == nil, url.password == nil, !url.path.isEmpty {
            candidates = [url]
        } else { throw CameraError.unsupported("请加入机身 Wi-Fi，或填写相机 IPv4 地址或完整的遥控服务 URL。") }
        var lastError: Error = CameraError.disconnected
        for url in candidates {
            endpoint = url
            do { methods = try await available(); break } catch { lastError = error }
        }
        guard !methods.isEmpty else { throw CameraError.unsupported("找不到智能遥控服务，请检查机身应用和网络地址。\(lastError.localizedDescription)") }
        if methods.contains("startRecMode") {
            _ = try await rpc("startRecMode")
            for _ in 0..<15 {
                methods = try await available()
                if methods.contains("startLiveview") { break }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        do { try await restartLiveView() } catch { liveViewError = error.localizedDescription }
        _ = try await readProperties()
        guard firstFrame != nil || !properties.isEmpty || methods.contains("actTakePicture") else {
            throw CameraError.unsupported(liveViewError ?? "机身当前未开放取景或拍摄。")
        }
        updateInformation()
    }
    private func updateInformation() {
        information = .init(model: model, firmware: "", capture: methods.contains("actTakePicture"),
                            movie: false, touch: false, liveView: firstFrame != nil)
    }
    private func mediaURL(_ string: String) throws -> URL {
        guard let url = URL(string: string, relativeTo: endpoint)?.absoluteURL,
              url.scheme == "http", let host = endpoint?.host, url.host == host, url.user == nil, url.password == nil else {
            throw CameraError.unsupported("机身返回了无效的媒体地址。")
        }
        return url
    }
    func restartLiveView() async throws {
        let wasStreaming = receiver != nil
        stream?.invalidateAndCancel(); stream = nil; receiver = nil; firstFrame = nil
        if wasStreaming && methods.contains("stopLiveview") { _ = try? await rpc("stopLiveview") }
        guard methods.contains("startLiveview"), let address = try await rpc("startLiveview").first as? String else {
            throw CameraError.unsupported("机身尚未开放实时画面，请检查智能遥控拍摄模式。")
        }
        let url = try mediaURL(address)
        let reader = SmartFrameReceiver()
        let session = URLSession(configuration: configuration, delegate: reader, delegateQueue: nil)
        stream = session; receiver = reader
        session.dataTask(with: url).resume()
        for _ in 0..<60 {
            do { firstFrame = try reader.next(); liveViewError = nil; updateInformation(); return }
            catch CameraError.frameUnavailable { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        throw CameraError.unsupported("智能遥控未返回首帧，请在机身确认连接或重连画面。")
    }
    func liveFrame() async throws -> UIImage {
        if let image = firstFrame { firstFrame = nil; return image }
        guard let receiver else { throw CameraError.disconnected }
        return try receiver.next()
    }
    private let parameters = [(0x5005, "WhiteBalance", "白平衡"), (0x500a, "FocusMode", "对焦模式"),
                              (0x500e, "ExposureMode", "曝光模式"), (0x5013, "ContShootingMode", "驱动模式"),
                              (0x10001, "ShootMode", "拍摄模式"), (0xd22c, "FocusArea", "对焦区域"),
                              (0xd0df, "ShutterType", "快门类型"), (0x5010, "ExposureCompensation", "曝光补偿"), (0x5007, "FNumber", "光圈"), (0xd20d, "ShutterSpeed", "快门"), (0xd21e, "IsoSpeedRate", "ISO")]
    private func modeID(_ text: String) -> Int64 {
        // Stable across sessions and independent of the order of the choices.
        var hash: UInt32 = 2166136261
        for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        return Int64(hash) + 0x1_0000_0000
    }
    private let modeLabels = ["still": "照片", "movie": "视频", "Program Auto": "P 程序自动", "Manual Exposure": "M 手动",
                              "Aperture": "A 光圈优先", "Shutter": "S 快门优先", "Intelligent Auto": "智能自动",
                              "Single": "单张", "Continuous": "连续拍摄", "Spd Priority Cont.": "速度优先连续拍摄",
                              "Auto WB": "自动", "Daylight": "日光", "Cloudy": "阴天", "Incandescent": "钨丝灯",
                              "Color Temperature": "色温", "Shade": "阴影", "Wide": "广域", "Center": "中央", "Zone": "区"]
    private func numeric(_ text: String, code: Int) -> Int64? {
        switch code {
        case 0x5007:
            guard let f = Double(text), f > 0 && f < 1000 else { return nil }
            return Int64((f * 100).rounded())
        case 0xd21e: return text.uppercased() == "AUTO" ? 0xffffff : Int64(text)
        default:
            let parts = text.replacingOccurrences(of: "\"", with: "").split(separator: "/")
            if parts.count == 2, let n = UInt16(parts[0]), let d = UInt16(parts[1]) { return Int64(n) << 16 | Int64(d) }
            guard let s = Double(parts.first ?? ""), s > 0, s < 650 else { return nil }
            return Int64((s * 100).rounded()) << 16 | 100
        }
    }
    func readProperties() async throws -> [RemoteProperty] {
        methods = try await available()
        var result: [RemoteProperty] = [], allChoices: [Int: [Int64: Any]] = [:]
        for (code, method, name) in parameters {
            let getAll = "getAvailable" + method, get = "get" + method
            guard methods.contains(getAll) || methods.contains(get) else { continue }
            let values: [Any]
            do { values = try await rpc(methods.contains(getAll) ? getAll : get) }
            catch let error as SmartMethodError {
                ConnectionDiagnostics.log(error.localizedDescription)
                continue
            }
            if code == 0x5005 {
                guard let current = values.first as? [String: Any], let mode = current["whiteBalanceMode"] as? String else { continue }
                let modes = values.count > 1 ? values[1] as? [[String: Any]] ?? [] : []
                var labels = [modeID(mode): modeLabels[mode] ?? mode], options: [Int64: Any] = [:]
                for entry in modes {
                    guard let name = entry["whiteBalanceMode"] as? String else { continue }
                    let id = modeID(name)
                    labels[id] = modeLabels[name] ?? name
                    if name == "Color Temperature" {
                        guard let range = entry["colorTemperatureRange"] as? [Int], range.count == 3,
                              range[0] <= 100_000, range[1] > 0, range[0] >= range[1], range[2] > 0,
                              (range[0] - range[1]) / range[2] < 1000 else { continue }
                        let temps = stride(from: range[1], through: range[0], by: range[2]).map(Int64.init)
                        let temp = (current["colorTemperature"] as? Int).map(Int64.init)
                        options[id] = [name, true, temp.flatMap { temps.contains($0) ? $0 : nil } ?? temps[0]] as [Any]
                        if mode == name, let temp, temp > 0 {
                            allChoices[0xd20f] = Dictionary(uniqueKeysWithValues: temps.map { ($0, [name, true, $0] as [Any]) })
                            result.append(.init(code: 0xd20f, name: "色温", group: "白平衡", current: temp,
                                                writable: methods.contains("setWhiteBalance"), values: temps))
                        }
                    } else { options[id] = [name, false, -1] as [Any] }
                }
                allChoices[code] = options
                result.append(.init(code: code, name: "白平衡", group: "白平衡", current: modeID(mode),
                                    writable: !options.isEmpty && methods.contains("setWhiteBalance"),
                                    values: options.keys.sorted(), displayLabels: labels))
                continue
            }
            if [0x500a, 0x500e, 0x5013, 0x10001, 0xd22c, 0xd0df].contains(code) {
                let drive = code == 0x5013 ? values.first as? [String: Any] : nil
                guard let current = drive?["contShootingMode"] as? String ?? values.first as? String else { continue }
                let candidates = drive?["candidate"] as? [String] ?? (values.count > 1 ? values[1] as? [String] ?? [] : [])
                var labels = [modeID(current): modeLabels[current] ?? current], options: [Int64: Any] = [:]
                for label in candidates {
                    labels[modeID(label)] = modeLabels[label] ?? label
                    if drive != nil { options[modeID(label)] = ["contShootingMode": label] }
                    else { options[modeID(label)] = label }
                }
                allChoices[code] = options
                result.append(.init(code: code, name: name, group: "机身", current: modeID(current),
                                    writable: !options.isEmpty && methods.contains("set" + method),
                                    values: options.keys.sorted(), displayLabels: labels))
                continue
            }
            if code == 0x5010 {
                guard let range = values as? [Int], range.count == 4, [1, 2].contains(range[3]),
                      (-100...100).contains(range[2]), (range[2]...100).contains(range[1]),
                      (range[2]...range[1]).contains(range[0]) else { continue }
                let divisor = range[3] == 1 ? 3.0 : 2.0
                func milliEV(_ index: Int) -> Int64 { Int64((Double(index) * 1000 / divisor).rounded()) }
                var indices: [Int64: Any] = [:]
                for index in range[2]...range[1] { indices[milliEV(index)] = index }
                allChoices[code] = indices
                result.append(.init(code: code, name: name, group: "曝光", current: milliEV(range[0]),
                                    writable: methods.contains("set" + method), values: indices.keys.sorted()))
                continue
            }
            guard let text = values.first as? String, let current = numeric(text, code: code) else { continue }
            var lookup: [Int64: String] = [:]
            if values.count > 1, let list = values[1] as? [String] {
                for label in list { if let number = numeric(label, code: code) { lookup[number] = label } }
            }
            allChoices[code] = lookup
            result.append(.init(code: code, name: name, group: "曝光", current: current,
                                writable: methods.contains("set" + method) && !lookup.isEmpty, values: lookup.keys.sorted()))
        }
        choices = allChoices; properties = result
        return result
    }
    func setProperty(_ code: Int, value: Int64) async throws {
        _ = try await readProperties()
        guard let method = parameters.first(where: { $0.0 == code })?.1 ?? (code == 0xd20f ? "WhiteBalance" : nil),
              properties.contains(where: { $0.code == code && $0.writable }), let label = choices[code]?[value] else {
            throw CameraError.unsupported("机身当前未开放该档位。")
        }
        _ = try await rpc("set" + method, label as? [Any] ?? [label])
        for _ in 0..<4 {
            if try await readProperties().contains(where: { $0.code == code && $0.current == value }) { return }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        throw CameraError.unsupported("机身尚未确认参数更改。")
    }
    private func takePhoto() async throws -> (Data, URL) {
        guard methods.contains("actTakePicture"), let urls = try await rpc("actTakePicture").first as? [String],
              let first = urls.first else { throw CameraError.unsupported("机身未返回照片，请在存储卡确认。") }
        let url = try mediaURL(first)
        let (data, response) = try await http.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.starts(with: [0xff,0xd8]), UIImage(data: data) != nil else {
            throw CameraError.invalidImage
        }
        return (data, url)
    }
    func capture() async throws -> Data { try await takePhoto().0 }
    func captureOriginal(to destination: URL) async throws -> CameraOriginalMetadata {
        var originalSize = false
        if methods.contains("getAvailablePostviewImageSize") {
            let sizes = try await rpc("getAvailablePostviewImageSize")
            if sizes.first as? String == "Original" { originalSize = true }
            else if methods.contains("setPostviewImageSize"), sizes.count > 1,
                    (sizes[1] as? [String])?.contains("Original") == true {
                _ = try await rpc("setPostviewImageSize", ["Original"])
                originalSize = try await rpc("getAvailablePostviewImageSize").first as? String == "Original"
            }
        }
        if !originalSize, methods.contains("getPostviewImageSize") {
            originalSize = try await rpc("getPostviewImageSize").first as? String == "Original"
        }
        let (data, url) = try await takePhoto()
        let leaf = url.lastPathComponent
        let name = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? leaf : "SmartRemote-" + UUID().uuidString + ".jpg"
        try await Task.detached { try data.write(to: destination, options: .atomic) }.value
        return .init(name: name, format: 0x3801, size: UInt64(data.count), created: nil,
                     rendition: originalSize ? "机身原尺寸 JPEG" : "机身回传预览 JPEG")
    }
    func disconnect() {
        active = false; stream?.invalidateAndCancel(); stream = nil; receiver = nil
        http.invalidateAndCancel()
    }
}

/// Query only the camera's own Wi-Fi address. Some older bodies advertise
/// a different port or action-list path in their UPnP description.
private enum SmartServiceDiscovery {
    static func location(host: String) -> URL? {
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = UInt16(1900).bigEndian
        guard inet_pton(AF_INET, host, &destination.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 1, tv_usec: 500_000)
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 else { return nil }
        let result = withUnsafePointer(to: &destination) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else { return nil }
        let request = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-sony-com:service:ScalarWebAPI:1\r\n\r\n"
        guard request.withCString({ send(fd, $0, request.utf8.count, 0) }) == request.utf8.count else { return nil }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let size = recv(fd, &buffer, buffer.count, 0)
        guard size > 0 else { return nil }
        for line in String(decoding: buffer.prefix(size), as: UTF8.self).components(separatedBy: "\r\n") {
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2, pair[0].lowercased() == "location",
               let url = URL(string: pair[1].trimmingCharacters(in: .whitespaces)), url.scheme == "http", url.host == host {
                return url
            }
        }
        return nil
    }
}

private final class SmartDescription: NSObject, XMLParserDelegate {
    private var text = "", type = "", action = ""
    private(set) var actionURL: URL?
    private(set) var model = ""
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        text = ""
        if elementName == "X_ScalarWebAPI_Service" { type = ""; action = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "modelName": model = value
        case "X_ScalarWebAPI_ServiceType": type = value
        case "X_ScalarWebAPI_ActionList_URL": action = value
        case "X_ScalarWebAPI_Service" where type == "camera": actionURL = URL(string: action)?.appendingPathComponent("camera")
        default: break
        }
    }
}
