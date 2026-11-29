@preconcurrency import ImageCaptureCore
import SwiftUI

@MainActor final class SonyUSBDiscovery: NSObject, ObservableObject, ICDeviceBrowserDelegate {
    private let browser = ICDeviceBrowser()
    @Published private(set) var cameras: [ICCameraDevice] = []
    @Published private(set) var status = "连接 USB 数据线，在机身选择「遥控拍摄 / PC Remote」。"
    private var generation = UUID()
    private var authorizing = false

    var authorized: Bool { browser.contentsAuthorizationStatus() == .authorized && browser.controlAuthorizationStatus() == .authorized }

    func start() async {
        guard !browser.isBrowsing, !authorizing else { return }
        authorizing = true
        let token = generation
        defer { if token == generation { authorizing = false } }
        let contents = await browser.requestContentsAuthorization()
        guard generation == token, !Task.isCancelled else { return }
        guard contents == .authorized else { status = "请在系统设置允许访问外接相机的内容。"; return }
        let control = await browser.requestControlAuthorization()
        guard generation == token, !Task.isCancelled else { return }
        guard control == .authorized else { status = "请在系统设置允许 A7C2 访问并控制相机。"; return }
        status = "正在检测 Sony USB 相机，请保持机身开机并选择遥控拍摄。"
        browser.delegate = self
        browser.start()
    }
    func stop() {
        generation = UUID()
        authorizing = false
        if browser.isBrowsing { browser.stop() }
        browser.delegate = nil
        cameras = []
    }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard browser.isBrowsing, let camera = device as? ICCameraDevice, camera.usbVendorID == 0x054c,
                  !cameras.contains(where: { $0 === camera }) else { return }
            cameras.append(camera)
        }
    }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            cameras.removeAll { $0 === device }
            if cameras.isEmpty { status = "USB 相机已移除。重新接线后可再次连接。" }
        }
    }
}

private struct USBResponseError: LocalizedError {
    let operation: UInt16
    let code: UInt16
    var errorDescription: String? { String(format: "USB 指令 0x%04X 返回 0x%04X，请检查机身遥控模式。", operation, code) }
}

// Keep exactly one pending PTP transaction. Removal or a late system callback
// must never leave the monitor waiting or resume a continuation twice.
@MainActor final class SonyUSBCamera: NSObject, OriginalTransferCamera, ICCameraDeviceDelegate {
    let camera: ICCameraDevice
    let discovery: SonyUSBDiscovery
    private var transaction: UInt32 = 0
    private var active = true
    private var opened = false
    private var waiting: CheckedContinuation<Data, Error>?
    private var pendingID = UUID()
    private var watchdog: Task<Void, Never>?
    private var version3 = false
    private var fields: [SonyMonitorWire.Field] = []
    private var controls = Set<UInt16>()
    private var canQueryPending = true
    private var transferring = false
    private var cancelRequested = false
    private(set) var transferProgress: Int64 = 0
    var pendingImageCount: Int {
        guard let status = fields.first(where: { $0.property.code == 0xd215 })?.property.current else { return -1 }
        return status & 0x8000 == 0 ? 0 : max(1, Int(status & 0x7fff))
    }
    private var shutterAvailable: Bool { controls.contains(0xd2c2) && pendingImageCount >= 0 }
    private var firstFrame: UIImage?
    private(set) var information: CameraSessionInfo?
    private(set) var liveViewError: String?
    var properties: [RemoteProperty] { fields.map(\.property).filter { $0.code != 0xd215 } }
    var capabilities: CameraCapabilities {
        .init(exposure: properties.contains { $0.writable }, capture: shutterAvailable, liveView: information?.liveView == true || firstFrame != nil)
    }
    init(_ camera: ICCameraDevice, discovery: SonyUSBDiscovery) {
        self.camera = camera
        self.discovery = discovery
    }
    func connect() async throws {
        camera.delegate = self
        _ = try await request { done in
            self.camera.requestOpenSession(options: nil) { error in
                done(error.map(Result.failure) ?? .success(Data()))
            }
        }
        opened = true
        guard camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else {
            throw CameraError.unsupported("机身未开放 PTP 指令。请将 USB 模式切换到遥控拍摄。")
        }
        for phase: UInt32 in [1, 2] { _ = try await command(0x9201, [phase, 0, 0]) }
        var ext = Data()
        for _ in 0..<10 {
            ext = try await command(0x9202, [300, 1])
            if ext.count > 2 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        var version = PTPBytes(ext)
        version3 = (try? version.integer(2)) == 300
        controls = (try? SonyMonitorWire.extendedCodes(ext)) ?? []
        _ = try await command(0x9201, [3, 0, 0])
        // Property availability and live view vary independently by body.
        do { _ = try await readProperties() }
        catch { ConnectionDiagnostics.log("USB properties: " + error.localizedDescription) }
        do { try await restartLiveView() } catch { liveViewError = error.localizedDescription }
        try Task.checkCancellation()
        if firstFrame == nil && properties.isEmpty {
            throw CameraError.unsupported(liveViewError ?? "未收到机身参数或画面。")
        }
        updateInformation()
    }
    func disconnect() {
        active = false
        finish(.failure(CameraError.disconnected), id: pendingID)
        camera.delegate = nil
        if opened || camera.hasOpenSession { camera.requestCloseSession(options: nil) { _ in } }
        discovery.stop()
    }
    // ImageCaptureCore delivers catalog callbacks even in a PTP remote session.
    // This client retrieves the live view and pending originals using PTP handles.
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) { sessionEnded() }
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {}
    nonisolated func didRemove(_ device: ICDevice) { sessionEnded() }
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) { sessionEnded() }
    private nonisolated func sessionEnded() {
        Task { @MainActor in
            active = false
            opened = false
            finish(.failure(CameraError.disconnected), id: pendingID)
        }
    }
    private func finish(_ result: Result<Data, Error>, id: UUID) {
        guard id == pendingID, let continuation = waiting else { return }
        waiting = nil
        watchdog?.cancel(); watchdog = nil
        continuation.resume(with: result)
    }
    private func request(timeout: UInt64 = 8, _ send: (@escaping (Result<Data, Error>) -> Void) -> Void) async throws -> Data {
        while waiting != nil { try await Task.sleep(nanoseconds: 10_000_000) }
        try Task.checkCancellation()
        guard active, discovery.cameras.contains(where: { $0 === camera }) else { throw CameraError.disconnected }
        let id = UUID()
        pendingID = id
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            watchdog = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: timeout * 1_000_000_000) } catch { return }
                self?.active = false
                self?.finish(.failure(CameraError.unsupported("USB 请求超时，请重新连接相机。")), id: id)
            }
            send { [weak self] result in Task { @MainActor in self?.finish(result, id: id) } }
        }
    }
    private func command(_ op: UInt16, _ params: [UInt32] = [], out: Data? = nil, timeout: UInt64 = 8) async throws -> Data {
        try await request(timeout: timeout) { done in
            self.transaction &+= 1
            let packet = SonyMonitorWire.command(op, transaction: self.transaction, params: params)
            self.camera.requestSendPTPCommand(packet, outData: out) { data, response, error in
                if let error { done(.failure(error)); return }
                var reader = PTPBytes(response)
                do {
                    guard response.count >= 12, try reader.integer(4) == response.count, try reader.integer(2) == 3 else { throw MonitorWireError.malformed }
                    let code = UInt16(try reader.integer(2))
                    guard code == 0x2001 else { throw USBResponseError(operation: op, code: code) }
                    done(.success(data))
                } catch { done(.failure(error)) }
            }
        }
    }
    func readProperties() async throws -> [RemoteProperty] {
        do {
            let data = try await command(0x9209, version3 ? [0] : [])
            fields = try SonyMonitorWire.properties(data, directWrites: version3)
        } catch is MonitorWireError {
            fields = []
        } catch let error as USBResponseError where error.code == 0x2005 {
            fields = []
        }
        if version3, canQueryPending, !fields.contains(where: { $0.property.code == 0xd215 }) {
            do {
                let descriptor = try await command(0x9251, [0xd215])
                let single = SonyMonitorWire.littleEndian(1, bytes: 8) + descriptor
                if let field = try SonyMonitorWire.properties(single, directWrites: false).first,
                   field.property.code == 0xd215 { fields.append(field) }
            } catch let error as USBResponseError {
                if [0x2005, 0x200a, 0x201d].contains(error.code) { canQueryPending = false }
            } catch is MonitorWireError { canQueryPending = false }
        }
        return properties
    }
    func setProperty(_ code: Int, value: Int64) async throws {
        _ = try await readProperties()
        guard let field = fields.first(where: { $0.property.code == code }), field.property.writable,
              field.property.values.contains(value) else { throw CameraError.unsupported("当前模式无法写入该参数。") }
        _ = try await command(0x9205, [UInt32(code)], out: SonyMonitorWire.littleEndian(UInt64(bitPattern: value), bytes: field.width))
        for _ in 0..<4 {
            if try await readProperties().contains(where: { $0.code == code && $0.current == value }) { return }
            try await Task.sleep(nanoseconds: 120_000_000)
        }
        throw CameraError.unsupported("相机回读的参数与请求值不同。")
    }
    private func readFrame() async throws -> UIImage {
        do {
            _ = try await command(0x1008, [0xffffc002])
            let object = try await command(0x1009, [0xffffc002])
            guard let image = UIImage(data: try SonyMonitorWire.previewJPEG(object)) else { throw CameraError.invalidImage }
            return image
        } catch let error as USBResponseError where [0x2009, 0x200f, 0x2019].contains(error.code) {
            throw CameraError.frameUnavailable
        }
    }
    func restartLiveView() async throws {
        for _ in 0..<15 {
            do { firstFrame = try await readFrame(); liveViewError = nil; updateInformation(); return }
            catch CameraError.frameUnavailable { try await Task.sleep(nanoseconds: 120_000_000) }
        }
        throw CameraError.unsupported("未收到 USB 预览帧。初代 A6000 请使用 Wi-Fi 智能遥控。")
    }
    private func updateInformation() {
        information = .init(model: camera.name ?? "Sony USB 相机", firmware: "", capture: shutterAvailable, movie: false, touch: false, liveView: firstFrame != nil)
    }
    func liveFrame() async throws -> UIImage {
        if transferring { throw CameraError.frameUnavailable }
        if let image = firstFrame { firstFrame = nil; return image }
        return try await readFrame()
    }
    func cancelTransfer() { cancelRequested = true }
    private func checkTransfer() throws {
        try Task.checkCancellation()
        guard !cancelRequested else { throw CancellationError() }
    }

    private func shutterButton(_ code: UInt32, pressed: Bool) async throws {
        _ = try await command(0x9207, [code], out: Data([pressed ? 2 : 1, 0]))
    }

    private func triggerShutter() async throws {
        var held: [UInt32] = []
        do {
            if controls.contains(0xd2c1) {
                held.append(0xd2c1)
                try await shutterButton(0xd2c1, pressed: true)
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            try checkTransfer()
            held.append(0xd2c2)
            try await shutterButton(0xd2c2, pressed: true)
            try await Task.sleep(nanoseconds: 35_000_000)
            while let code = held.last {
                try await shutterButton(code, pressed: false)
                held.removeLast()
            }
        } catch {
            // A failed acknowledgment can still leave a button pressed.
            // Release it without replaying the shutter, even if this task was cancelled.
            let remaining = Array(held.reversed())
            await Task { for code in remaining { try? await self.shutterButton(code, pressed: false) } }.value
            throw error
        }
    }

    func captureOriginal(to destination: URL) async throws -> CameraOriginalMetadata {
        guard !transferring, shutterAvailable else { throw CameraError.unsupported("机身当前未开放遥控快门或原片队列。") }
        transferring = true; cancelRequested = false; transferProgress = 0
        defer { transferring = false }
        _ = try await readProperties()
        guard pendingImageCount == 0 else { throw CameraError.unsupported("请先同步机身待传照片。") }
        guard properties.first(where: { $0.code == 0xd222 }).map({ $0.current & 1 == 1 }) == true else {
            throw CameraError.unsupported("请先开启机身照片传输，或在机身选择「相机与手机」。")
        }
        try await triggerShutter()
        let deadline = Date().addingTimeInterval(90)
        repeat {
            try checkTransfer()
            _ = try await readProperties()
            if pendingImageCount > 0 { return try await receiveOriginal(to: destination) }
            try await Task.sleep(nanoseconds: 250_000_000)
        } while Date() < deadline
        throw CameraError.unsupported("快门已发送，等待原片超时，请在机身查看照片。")
    }

    func downloadPendingOriginal(to destination: URL) async throws -> CameraOriginalMetadata {
        guard !transferring else { throw CameraError.unsupported("正在传输另一张原片。") }
        transferring = true; cancelRequested = false; transferProgress = 0
        defer { transferring = false }
        _ = try await readProperties()
        guard pendingImageCount > 0 else { throw CameraError.unsupported("当前没有待传照片。") }
        return try await receiveOriginal(to: destination)
    }

    private func receiveOriginal(to destination: URL) async throws -> CameraOriginalMetadata {
        try checkTransfer()
        if let size = properties.first(where: { $0.code == 0xd268 }), size.current != 1 {
            throw CameraError.unsupported("请将机身传输图像尺寸设为原尺寸。")
        }
        let metadata = try SonyMonitorWire.originalInfo(try await command(0x1008, [0xffffc001]))
        guard metadata.size <= 192 * 1024 * 1024 else { throw CameraError.unsupported("原文件超过本 USB 接口的单次接收上限 192 MB。") }
        try checkTransfer()
        let bytes = try await command(0x1009, [0xffffc001], timeout: 90)
        guard bytes.count == metadata.size else { throw CameraError.unsupported("USB 原文件长度与机身报告值不一致。") }
        // Once GetObject succeeds the camera can advance the queue. Finish
        // persisting these bytes even if cancellation arrived during the read.
        try await Task.detached { try bytes.write(to: destination, options: .atomic) }.value
        transferProgress = Int64(bytes.count)
        return metadata
    }
    func capture() async throws -> Data { throw CameraError.unsupported("请使用原文件接收接口拍摄。") }
}
