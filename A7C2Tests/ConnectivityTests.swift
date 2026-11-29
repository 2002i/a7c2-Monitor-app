import UIKit
import XCTest
@testable import A7C2

@MainActor final class ConnectivityTests: XCTestCase {
    func testMissingSSDPStillOffersReachableAddressWithoutClaimingCameraIdentity() async {
        let discovery = CameraDiscovery(discover: { _ in [] }, probe: { _, port in port == 22 })
        discovery.updateNetwork(available: true, gateways: ["192.0.2.1"])
        await discovery.searchAutomatically()
        XCTAssertEqual(discovery.wifiDevices.count, 1)
        XCTAssertEqual(discovery.wifiDevices.first?.host, "192.0.2.1")
        XCTAssertEqual(discovery.wifiDevices.first?.openPorts, [22])
        XCTAssertEqual(discovery.wifiDevices.first?.identifiedAsSony, false)
        let flow = CameraAutoConnector(probe: { _, _ in true })
        flow.beginBluetooth(name: "lido")
        XCTAssertNil(flow.matchingCamera(in: [DiscoveredCamera(host: "192.0.2.1", name: "lido", identifiedAsSony: false)]))
    }
    func testStaleDiscoveryCannotRepopulateAfterNetworkChanges() async {
        var reply: CheckedContinuation<[DiscoveredCamera], Error>?
        let discovery = CameraDiscovery(discover: { _ in try await withCheckedThrowingContinuation { reply = $0 } }, probe: { _, _ in XCTFail("Must discard stale result before probing"); return true })
        discovery.updateNetwork(available: true, gateways: ["192.0.2.1"])
        let search = Task { await discovery.searchAutomatically() }
        for _ in 0..<200 { if reply != nil { break }; try? await Task.sleep(nanoseconds: 1_000_000) }
        guard let pending = reply else { search.cancel(); XCTFail("No discovery request"); return }
        // A new AP can reuse the same gateway address; a string-key comparison
        // alone must not admit the response from the previous network.
        discovery.updateNetwork(available: true, gateways: ["192.0.2.1"])
        pending.resume(returning: [DiscoveredCamera(host: "192.0.2.1", name: "old camera")])
        await search.value
        XCTAssertTrue(discovery.wifiDevices.isEmpty)
    }
    func testNoWiFiDoesNotStartAutomaticNetworkRequests() async {
        let discovery = CameraDiscovery(discover: { _ in XCTFail("No Wi-Fi"); return [] }, probe: { _, _ in XCTFail("No Wi-Fi"); return false })
        discovery.updateNetwork(available: false, gateways: [])
        await discovery.searchAutomatically(rememberedHost: "192.0.2.1")
        XCTAssertFalse(discovery.wifiAvailable)
        XCTAssertTrue(discovery.wifiDevices.isEmpty)
    }
    func testNetworkChangeInvalidatesPendingAuthentication() async {
        let flow = CameraAutoConnector(probe: { _, _ in true })
        flow.select(DiscoveredCamera(host: "192.0.2.1", name: "lido"), credentials: nil) { _, _ in XCTFail("No credentials"); return nil }
        for _ in 0..<200 { if flow.phase == .needsAuthentication { break }; try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(flow.phase, .needsAuthentication)
        flow.networkChanged()
        XCTAssertEqual(flow.phase, .failed)
        XCTAssertNil(flow.selectedHost)
        flow.authenticate(CameraCredentials(user: "test", password: "test", fingerprint: "test")) { _, _ in XCTFail("Old authentication must not continue"); return nil }
        XCTAssertEqual(flow.phase, .failed)
    }
    func testProbeCancellationAndInvalidPortDoNotWaitForTimeout() async {
        do { _ = try await NetworkProbe().check(host: "192.0.2.1", port: 0); XCTFail("Port zero") }
        catch { XCTAssertTrue(error is ProbeError) }
        let task = Task { try await NetworkProbe().check(host: "192.0.2.1") }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled probe") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}

private final class SmartRemoteFixture: URLProtocol {
    static var jpeg = Data()
    static var whiteBalance = "Auto WB"
    static var temperature = 4500
    static var postview = "2M"
    static var shutterCount = 0
    static var drive = "Single"
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "192.168.122.1" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path == "/live" {
            let bytes = Self.jpeg
            var header = Data(repeating: 0, count: 136)
            header[0] = 255; header[1] = 1
            header.replaceSubrange(8..<12, with: [0x24,0x35,0x68,0x79])
            header[12] = UInt8(truncatingIfNeeded: bytes.count >> 16)
            header[13] = UInt8(truncatingIfNeeded: bytes.count >> 8)
            header[14] = UInt8(truncatingIfNeeded: bytes.count)
            client?.urlProtocol(self, didLoad: header + bytes)
            return // A camera keeps its stream open until stopped.
        }
        if url.path == "/DSC00091.JPG" {
            client?.urlProtocol(self, didLoad: Self.jpeg)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body: Data
        if let data = request.httpBody { body = data }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = stream.read(&bytes, maxLength: bytes.count)
            body = count > 0 ? Data(bytes.prefix(count)) : Data()
        } else { body = Data() }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse)); return
        }
        let result: [Any]
        switch object["method"] as? String {
        case "getAvailableApiList":
            var apis = ["startLiveview", "getAvailableFNumber", "getAvailableExposureCompensation"]
            if url.path.hasSuffix("/controls") {
                apis += ["getAvailableContShootingMode", "setContShootingMode", "getAvailableWhiteBalance", "setWhiteBalance", "getAvailablePostviewImageSize", "setPostviewImageSize", "actTakePicture"]
            }
            result = [apis]
        case "getAvailableContShootingMode": result = [["contShootingMode": Self.drive, "candidate": ["Single", "Continuous"]] as [String: Any]]
        case "setContShootingMode":
            Self.drive = (object["params"] as? [[String: String]])?.first?["contShootingMode"] ?? ""
            result = []
        case "getAvailableWhiteBalance":
            let current: [String: Any] = ["whiteBalanceMode": Self.whiteBalance, "colorTemperature": Self.temperature]
            let modes: [[String: Any]] = [["whiteBalanceMode": "Auto WB"], ["whiteBalanceMode": "Color Temperature", "colorTemperatureRange": [4700, 4300, 100]]]
            result = [current, modes]
        case "setWhiteBalance":
            let args = object["params"] as? [Any] ?? []
            if args.count == 3, let mode = args[0] as? String, args[1] as? Bool == true, let kelvin = args[2] as? Int {
                Self.whiteBalance = mode; Self.temperature = kelvin
            }
            result = [0]
        case "getAvailablePostviewImageSize": result = [Self.postview, ["2M", "Original"]]
        case "setPostviewImageSize":
            Self.postview = (object["params"] as? [String])?.first ?? ""
            result = [0]
        case "actTakePicture":
            Self.shutterCount += 1
            result = [["http://192.168.122.1/DSC00091.JPG"]]
        case "startLiveview": result = ["http://192.168.122.1/live"]
        case "getAvailableExposureCompensation": result = [-2, 6, -6, 1]
        case "getAvailableFNumber": result = ["5.6", ["4.0", "5.6"]]
        default: result = []
        }
        let json = try! JSONSerialization.data(withJSONObject: ["result": result, "id": object["id"] ?? 1])
        client?.urlProtocol(self, didLoad: json)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class SmartRemoteConnectionTests: XCTestCase {
    @MainActor func testWhiteBalanceReadbackAndOriginalJPEG() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).image { _ in UIColor.blue.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 12, height: 8)) }
        SmartRemoteFixture.jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 1))
        SmartRemoteFixture.whiteBalance = "Auto WB"
        SmartRemoteFixture.temperature = 4500
        SmartRemoteFixture.postview = "2M"
        SmartRemoteFixture.shutterCount = 0
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SmartRemoteFixture.self]
        let camera = SmartRemoteCamera(address: "http://192.168.122.1/controls", configuration: config)
        defer { camera.disconnect() }
        try await camera.connect()
        let drive = try XCTUnwrap(camera.properties.first { $0.code == 0x5013 })
        let continuous = try XCTUnwrap(drive.values.first { drive.label($0) == "连续拍摄" })
        try await camera.setProperty(drive.code, value: continuous)
        XCTAssertEqual(SmartRemoteFixture.drive, "Continuous")
        let balance = try XCTUnwrap(camera.properties.first { $0.code == 0x5005 })
        let mode = try XCTUnwrap(balance.values.first { balance.label($0) == "色温" })
        try await camera.setProperty(balance.code, value: mode)
        try await camera.setProperty(0xd20f, value: 4600)
        XCTAssertEqual(camera.currentSettings().whiteBalance, "4600K")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let photo = try await camera.captureOriginal(to: file)
        XCTAssertEqual(SmartRemoteFixture.shutterCount, 1)
        XCTAssertEqual(photo.filename, "DSC00091.JPG")
        XCTAssertEqual(photo.rendition, "机身原尺寸 JPEG")
        XCTAssertEqual(try Data(contentsOf: file), SmartRemoteFixture.jpeg)
    }

    @MainActor func testConnectsThroughStoreWithRealFrameAndOnlyReportedControls() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 16)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
        }
        SmartRemoteFixture.jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SmartRemoteFixture.self]
        let camera = SmartRemoteCamera(address: "http://192.168.122.1:8080/sony/camera", configuration: config)
        let store = CameraStore()
        await store.connectRemote(camera, via: "智能遥控")
        defer { store.disconnect() }
        XCTAssertTrue(store.isConnected, store.connectionStatus)
        for _ in 0..<30 where store.frame == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(store.frame?.cgImage?.width, image.cgImage?.width)
        XCTAssertEqual(store.settings.aperture, "F5.6")
        XCTAssertEqual(store.settings.iso, "—")
        XCTAssertEqual(store.settings.compensation, "-0.7")
        XCTAssertFalse(store.canShoot)
        XCTAssertFalse(store.canEdit)
        XCTAssertFalse(store.supportsCameraFiles)
    }
}
