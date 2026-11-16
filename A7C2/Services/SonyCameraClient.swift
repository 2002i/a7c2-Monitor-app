import UIKit
import SonyCameraBridge

/// Go owns blocking IO and validates SSH keys before authentication. Calls are
/// run off the UI actor; the underlying transport serializes PTP transactions.
private final class CameraBridgeHandle: @unchecked Sendable {
    let value = MobileNewClient()!
}

@MainActor final class SonyCameraClient: CameraClient {
    private let handle = CameraBridgeHandle()
    private let host: String
    private let user: String
    private var password: String
    private let fingerprint: String
    private(set) var information: CameraSessionInfo?
    private(set) var properties: [RemoteProperty] = []
    private(set) var liveViewError: String?
    private(set) var pendingImageCount = -1
    private(set) var capabilities = CameraCapabilities(exposure: false, capture: false, liveView: false)

    // A still capture may interrupt the camera's live-view transport temporarily.
    // These flags are confined to @MainActor, even though bridge I/O is detached.
    private var streamPaused = false
    private var frameReadInProgress = false
    private var lastLiveImage: UIImage?
    private var lastLiveImageAt = Date.distantPast
    private var consecutiveLiveErrors = 0
    private var previewCooldownUntil = Date.distantPast
    private var recoveryTask: Task<Void, Never>?
    private var lastRecoveryAt = Date.distantPast
    private var originalTransferID: UUID?
    private var originalTransferCancelled = false
    init(host: String, user: String, password: String, fingerprint: String) {
        self.host = host; self.user = user; self.password = password; self.fingerprint = fingerprint
    }
    func connect() async throws {
        let bridge = handle, host = host, user = user, password = password, fingerprint = fingerprint
        let guid = UserDefaults.standard.string(forKey: "initiatorGUID") ?? UUID().uuidString
        UserDefaults.standard.set(guid, forKey: "initiatorGUID")
        let text = try await Task.detached(priority: .userInitiated) {
            var error: NSError?
            let text = bridge.value.connect(host, user: user, password: password, fingerprint: fingerprint, guid: guid, error: &error)
            if let error { throw error }; return text
        }.value
        self.password = ""
        let info = try JSONDecoder().decode(CameraSessionInfo.self, from: Data(text.utf8))
        information = info
        streamPaused = false
        frameReadInProgress = false
        lastLiveImage = nil
        consecutiveLiveErrors = 0
        previewCooldownUntil = .distantPast
        recoveryTask?.cancel()
        recoveryTask = nil
        properties = try await readProperties()
        capabilities = CameraCapabilities(exposure: properties.contains { $0.writable }, capture: info.capture, liveView: info.liveView)
        if info.liveView {
            do { try await Task.detached { try bridge.value.startLiveView() }.value }
            catch { liveViewError = error.localizedDescription; capabilities = .init(exposure: capabilities.exposure, capture: capabilities.capture, liveView: false) }
        }
    }
    func disconnect() {
        recoveryTask?.cancel()
        recoveryTask = nil
        streamPaused = true
        lastLiveImage = nil
        let bridge = handle
        Task.detached { bridge.value.close() }
        capabilities = .init(exposure: false, capture: false, liveView: false)
    }
    func readProperties() async throws -> [RemoteProperty] {
        let bridge = handle
        let text = try await Task.detached {
            var error: NSError?
            let text = bridge.value.properties(&error)
            if let error { throw error }; return text
        }.value
        properties = try JSONDecoder().decode([RemoteProperty].self, from: Data(text.utf8))
        pendingImageCount = bridge.value.pendingImageCount()
        return properties
    }
    func setProperty(_ code: Int, value: Int64) async throws {
        let bridge = handle
        do { try await Task.detached { try bridge.value.setProperty(code, value: value) }.value }
        catch { _ = try? await readProperties(); throw error }
        _ = try await readProperties()
    }
    // Do not start/stop a live stream while latestFrame() is still in flight.
    private func waitForFrameReader() async throws {
        let deadline = Date().addingTimeInterval(3)
        while frameReadInProgress {
            guard Date() < deadline else {
                throw CameraError.unsupported("实时取帧仍在执行，请稍后再试。")
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
    }

    func restartLiveView() async throws {
        guard !streamPaused else { throw CameraError.unsupported("相机正在拍摄或传输中，请稍后恢复监看。") }
        streamPaused = true
        defer {
            streamPaused = false
            previewCooldownUntil = Date().addingTimeInterval(0.8)
        }
        try await waitForFrameReader()
        let bridge = handle
        do {
            try await Task.detached { try bridge.value.startLiveView() }.value
            liveViewError = nil
            consecutiveLiveErrors = 0
            capabilities = .init(exposure: capabilities.exposure, capture: capabilities.capture, liveView: true)
            ConnectionDiagnostics.log("Live view restart requested successfully")
        } catch {
            let ns = error as NSError
            liveViewError = error.localizedDescription
            ConnectionDiagnostics.log("Live view restart failed; domain=\(ns.domain); code=\(ns.code); detail=\(error.localizedDescription)")
            throw error
        }
    }

    func thumbnail(key: String) async throws -> UIImage {
        let bridge = handle
        let data = try await Task.detached { try bridge.value.thumbnail(key) }.value
        guard let image = UIImage(data: data) else { throw CameraError.invalidImage }
        return image
    }

    func liveFrame() async throws -> UIImage {
        // During shutter/stream restart, retain the previous image instead of
        // presenting a fatal bridge error to the monitor view immediately.
        if streamPaused || Date() < previewCooldownUntil || frameReadInProgress {
            if let lastLiveImage { return lastLiveImage }
            throw CameraError.frameUnavailable
        }
        frameReadInProgress = true
        defer { frameReadInProgress = false }
        let bridge = handle
        do {
            let data = try await Task.detached { try bridge.value.latestFrame() }.value
            guard !data.isEmpty, let image = UIImage(data: data) else {
                throw CameraError.frameUnavailable
            }
            lastLiveImage = image
            lastLiveImageAt = Date()
            consecutiveLiveErrors = 0
            liveViewError = nil
            return image
        } catch {
            consecutiveLiveErrors += 1
            if consecutiveLiveErrors == 1 || consecutiveLiveErrors % 6 == 0 {
                let ns = error as NSError
                ConnectionDiagnostics.log("Live frame failed; count=\(consecutiveLiveErrors); domain=\(ns.domain); code=\(ns.code); detail=\(error.localizedDescription)")
            }
            if consecutiveLiveErrors >= 4 { scheduleLiveViewRecovery() }
            // Preserve visual continuity only briefly; don't mask an actual
            // disconnection indefinitely by displaying a frozen old frame.
            if let lastLiveImage, Date().timeIntervalSince(lastLiveImageAt) < 10 {
                return lastLiveImage
            }
            throw error
        }
    }

    private func scheduleLiveViewRecovery() {
        guard capabilities.liveView, recoveryTask == nil,
              Date().timeIntervalSince(lastRecoveryAt) >= 5 else { return }
        lastRecoveryAt = Date()
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            defer { self.recoveryTask = nil }
            for attempt in 1...2 {
                if Task.isCancelled { return }
                if attempt > 1 {
                    do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
                }
                if self.streamPaused { return } // Another capture/restart owns the stream.
                do {
                    try await self.restartLiveView()
                    return
                } catch {
                    let ns = error as NSError
                    ConnectionDiagnostics.log("Automatic live view recovery attempt=\(attempt) failed; domain=\(ns.domain); code=\(ns.code)")
                }
            }
        }
    }

    func capture() async throws -> Data {
        guard !streamPaused else { throw CameraError.unsupported("相机正在拍摄或恢复中，请稍后再按快门。") }
        // Prevent new frame requests and allow the current frame read to finish
        // before the Go/PTP capture command is issued.
        streamPaused = true
        defer {
            streamPaused = false
            previewCooldownUntil = Date().addingTimeInterval(1.2)
            consecutiveLiveErrors = 0
        }
        try await waitForFrameReader()
        let bridge = handle
        ConnectionDiagnostics.log("Still capture started; live frame polling paused")
        do {
            let data = try await Task.detached(priority: .userInitiated, operation: {
                try bridge.value.capture()
            }).value
            guard !data.isEmpty else { throw CameraError.invalidImage }
            ConnectionDiagnostics.log("Still capture finished; bytes=\(data.count)")
            return data
        } catch {
            let ns = error as NSError
            ConnectionDiagnostics.log("Still capture failed; domain=\(ns.domain); code=\(ns.code); detail=\(error.localizedDescription)")
            throw error
        }
    }
    func downloadPending() async throws -> Data {
        let bridge = handle
        let data = try await Task.detached(priority: .userInitiated, operation: { try bridge.value.downloadPending() }).value
        guard !data.isEmpty else { throw CameraError.invalidImage }
        return data
    }
    func toggleMovie() async throws { let bridge = handle; try await Task.detached { try bridge.value.toggleMovie() }.value }
    func contents(after: Int64) async throws -> CameraContentsPage {
        let bridge = handle
        let text = try await Task.detached {
            var error: NSError?
            let text = bridge.value.contents(after, error: &error)
            if let error { throw error }; return text
        }.value
        return try JSONDecoder().decode(CameraContentsPage.self, from: Data(text.utf8))
    }
    func downloadContent(key: String) async throws -> Data {
        let bridge = handle
        return try await Task.detached { try bridge.value.downloadContent(key) }.value
    }

    var transferProgress: Int64 { handle.value.transferProgress() }
    func cancelTransfer() {
        guard originalTransferID != nil else { return }
        originalTransferCancelled = true
        handle.value.cancelTransfer()
    }

    func downloadContent(file: CameraMediaFile, to destination: URL) async throws {
        let bridge = handle
        try await originalTransfer {
            try bridge.value.downloadContent(toFile: file.key, destination: destination.path)
        }
    }

    func captureOriginal(to destination: URL) async throws -> CameraOriginalMetadata {
        let bridge = handle
        let text: String = try await originalTransfer {
            var error: NSError?
            let json = bridge.value.capture(toFile: destination.path, error: &error)
            if let error { throw error }
            return json
        }
        return try JSONDecoder().decode(CameraOriginalMetadata.self, from: Data(text.utf8))
    }

    func downloadPendingOriginal(to destination: URL) async throws -> CameraOriginalMetadata {
        let bridge = handle
        let text: String = try await originalTransfer {
            var error: NSError?
            let json = bridge.value.downloadPending(toFile: destination.path, error: &error)
            if let error { throw error }
            return json
        }
        return try JSONDecoder().decode(CameraOriginalMetadata.self, from: Data(text.utf8))
    }

    private func originalTransfer<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        guard !streamPaused else { throw CameraError.unsupported("相机已有拍摄或传输操作进行中") }
        try Task.checkCancellation()
        let operationID = UUID()
        originalTransferID = operationID
        originalTransferCancelled = false
        streamPaused = true
        defer {
            originalTransferID = nil
            streamPaused = false
            previewCooldownUntil = Date().addingTimeInterval(1.2)
            consecutiveLiveErrors = 0
        }
        try await waitForFrameReader()
        guard !originalTransferCancelled else { throw CancellationError() }
        let bridge = handle
        let task = Task.detached(priority: .userInitiated) { try Task.checkCancellation(); return try operation() }
        // A cancel can arrive just before Go registers its transfer. Keep forwarding
        // that same operation's cancellation until the blocking call has returned.
        let cancellationWatcher = Task {
            while !Task.isCancelled, originalTransferID == operationID {
                if originalTransferCancelled { task.cancel(); bridge.value.cancelTransfer() }
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
        }
        defer { cancellationWatcher.cancel() }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: {
            task.cancel()
            bridge.value.cancelTransfer()
            Task { @MainActor [weak self] in
                if self?.originalTransferID == operationID { self?.originalTransferCancelled = true }
            }
        })
    }
    func focus(x: Int, y: Int) async throws { let bridge = handle; try await Task.detached { try bridge.value.touch(x, y: y) }.value }

    func currentSettings() -> CameraSettings {
        var result = CameraSettings(shutter: "—", aperture: "—", iso: "—", compensation: "—", whiteBalance: "—")
        func property(_ codes: [Int]) -> RemoteProperty? { codes.compactMap { code in properties.first { $0.code == code } }.first }
        if let p = property([0xD20D]) { result.shutter = p.label(p.current) }
        if let p = property([0x5007]) { result.aperture = p.label(p.current) }
        if let p = property([0xD21E, 0x500F]) { result.iso = p.label(p.current) }
        if let p = property([0x5010]) { result.compensation = String(format: "%+.1f", Double(p.current) / 1000); if p.current == 0 { result.compensation = "0.0" } }
        if let p = property([0x5005]) { result.whiteBalance = p.label(p.current); if p.current == 0x8010, let temp = property([0xD20F]) { result.whiteBalance = temp.label(temp.current) } }
        return result
    }
    func apply(_ settings: CameraSettings) async throws -> CameraSettings {
        _ = try await readProperties()
        var changes: [(RemoteProperty, Int64)] = []
        func choose(_ codes: [Int], _ text: String, match: (RemoteProperty, Int64) -> String = { $0.label($1) }) throws {
            guard let p = codes.compactMap({ code in properties.first { $0.code == code } }).first else { throw CameraError.unsupported("相机未报告预设所需参数") }
            if match(p, p.current) == text { return }
            guard p.writable, let value = p.values.first(where: { match(p, $0) == text }) else { throw CameraError.unsupported("当前模式不允许设置 \(p.localizedName) 为 \(text)") }
            changes.append((p, value))
        }
        try choose([0xD20D], settings.shutter)
        try choose([0x5007], settings.aperture)
        try choose([0xD21E, 0x500F], settings.iso)
        try choose([0x5010], settings.compensation) { _, value in value == 0 ? "0.0" : String(format: "%+.1f", Double(value) / 1000) }
        if settings.whiteBalance.hasSuffix("K") {
            try choose([0x5005], "色温"); try choose([0xD20F], settings.whiteBalance)
        } else { try choose([0x5005], settings.whiteBalance) }
        // Preflight all values before the first write. Dependent constraints may
        // still change after a write; each bridge call rechecks and reads back.
        do { for (p, value) in changes { try await setProperty(p.code, value: value) } }
        catch { _ = try? await readProperties(); throw CameraError.unsupported("预设应用未完成，部分参数可能已改变。\(error.localizedDescription)") }
        return currentSettings()
    }
}
