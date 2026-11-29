import SwiftUI

import UniformTypeIdentifiers



@MainActor final class CameraStore: ObservableObject {

    @Published private(set) var isDemo = false

    @Published private(set) var busy = false

    @Published private(set) var settings = CameraSettings()

    @Published private(set) var frame: UIImage?

    @Published private(set) var renderedFrame: UIImage?

    @Published private(set) var presets: [ShootingPreset] = []

    @Published var selectedPresetID: UUID?

    @Published var message: String?

    @Published var notice = "连接相机，开始创作。"

    @Published var grid = true

    @Published var fullscreen = false

    @Published private(set) var workspace: CameraWorkspace = .photo
    @Published private(set) var switchingWorkspace = false

    /// Complete the current movie before changing controls or opening the editor.
    @discardableResult func selectWorkspace(_ mode: CameraWorkspace) async -> Bool {
        guard !switchingWorkspace, !busy, !finishingPreview else { return false }
        switchingWorkspace = true
        defer { switchingWorkspace = false }
        if startingPreview || recordingPreview { await stopPreviewRecording() }
        workspace = mode
        monitorOptions.locked = false
        fullscreen = mode == .monitor
        return true
    }

    @Published var lutEnabled = false { didSet { UserDefaults.standard.set(lutEnabled, forKey: "lutEnabled"); updatePreview() } }

    @Published var lutIntensity = 1.0 { didSet { UserDefaults.standard.set(lutIntensity, forKey: "lutIntensity"); updatePreview() } }

    @Published var bakeLUTIntoPhotos = true { didSet { UserDefaults.standard.set(bakeLUTIntoPhotos, forKey: "bakeLUTIntoPhotos") } }

    @Published var bakeLUTIntoVideos = true { didSet { UserDefaults.standard.set(bakeLUTIntoVideos, forKey: "bakeLUTIntoVideos") } }

    @Published private(set) var lut: CubeLUT?

    @Published var autoSave: Bool { didSet { UserDefaults.standard.set(autoSave, forKey: "autoSave") } }

    @Published var autoSyncCameraPhotos = true { didSet { UserDefaults.standard.set(autoSyncCameraPhotos, forKey: "autoSyncCameraPhotos"); autoSyncPaused = false } }

    @Published private(set) var cameraSyncStatus = "连接后自动接收机身的待传照片"

    @Published private(set) var pendingCameraPhotos = -1

    private var autoSyncPaused = false

    @Published var host: String { didSet { UserDefaults.standard.set(host, forKey: "cameraHost") } }

    @Published var probeResult = "先在 iPhone 系统设置中加入相机 Wi-Fi，或让两台设备连接同一个 Wi-Fi。"

    @Published private(set) var probing = false

    @Published private(set) var isConnected = false

    @Published private(set) var sessionInfo: CameraSessionInfo?

    @Published private(set) var remoteProperties: [RemoteProperty] = []

    @Published var connectionStatus = "相机未连接"

    @Published private(set) var liveViewStatus = "尚未连接相机"

    @Published var shutterDelay = 0

    @Published private(set) var countdown = 0

    @Published var monitorOptions = MonitorOptions()

    @Published private(set) var analysis = MonitorAnalysis()

    @Published private(set) var cameraFiles: [CameraMediaFile] = []

    @Published private(set) var contentsCursor: Int64 = 0

    @Published var contentsStatus = "点击读取，查看机身存储卡上的照片。"
    @Published private(set) var transferringFileID: String?
    @Published private(set) var transferProgress: Double?
    @Published private(set) var transferredBytes: Int64 = 0
    private var transferProgressTask: Task<Void, Never>?
    private var cameraTransferCancelled = false
    private var cameraMediaNamespace = UUID().uuidString

    @Published private(set) var startingPreview = false

    @Published private(set) var recordingPreview = false

    @Published private(set) var finishingPreview = false

    private let recorder = PreviewRecorder()

    private var recordingIsDemo = false

    private var recordingSessionID: UUID?

    private var recordingLook: (CubeLUT, Double)?

    private var previewStopRequested = false

    private let monitorProcessor = MonitorProcessor()

    private var liveTask: Task<Void, Never>?

    private var refreshTask: Task<Void, Never>?

    private var refreshFailures = 0

    let library: PhotoLibrary

    private var client: CameraClient?

    private var bluetoothLink: SonyBluetoothManager?

    private let renderer = LUTRenderer()

    private var renderTask: Task<Void, Never>?

    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    private var presetURL: URL { documents.appendingPathComponent("presets.json") }

    private var lutURL: URL { documents.appendingPathComponent("preview.cube") }

    private var photoLook: (CubeLUT, Double)? {

        guard bakeLUTIntoPhotos, lutEnabled, let lut else { return nil }

        return (lut, max(0, min(1, lutIntensity)))

    }

    var canShoot: Bool {
        client?.capabilities.capture == true && !busy && !switchingWorkspace &&
            !startingPreview && !recordingPreview && !finishingPreview
    }

    var canEdit: Bool { client?.capabilities.exposure == true && !busy }



    func retainBluetoothLink(_ bluetooth: SonyBluetoothManager) {

        guard isConnected else { return }

        if bluetoothLink !== bluetooth { bluetoothLink?.stop() }

        bluetoothLink = bluetooth; bluetooth.pauseDiscovery()

        ConnectionDiagnostics.log("BLE handoff link retained for camera session")

    }

    func retainsBluetoothLink(_ bluetooth: SonyBluetoothManager) -> Bool { bluetoothLink === bluetooth }



    func connectCamera(user: String, password: String, fingerprint: String) async {

        let camera = SonyCameraClient(host: host.trimmingCharacters(in: .whitespacesAndNewlines), user: user, password: password, fingerprint: fingerprint)

        await connectRemote(camera, via: "PTP/IP")
    }

    func usesUSBDiscovery(_ discovery: SonyUSBDiscovery) -> Bool { (client as? SonyUSBCamera)?.discovery === discovery }

    var supportsOriginalSync: Bool { isConnected && client is OriginalTransferCamera }

    var supportsCameraFiles: Bool { isConnected && client is SonyCameraClient }

    func connectRemote(_ camera: RemoteCameraClient, via transport: String) async {
        guard !busy, !startingPreview, !finishingPreview, !Task.isCancelled else { return }

        busy = true

        defer { busy = false }

        if recordingPreview { await stopPreviewRecording() }

        guard !Task.isCancelled else { connectionStatus = "连接已取消"; return }

        let requestedWorkspace = workspace
        disconnect(force: true)
        workspace = requestedWorkspace
        fullscreen = requestedWorkspace == .monitor

        connectionStatus = "正在建立 \(transport) 会话…"
        liveViewStatus = "正在等待相机"
        ConnectionDiagnostics.log("Connecting over \(transport)")
        client = camera

        do {

            try await camera.connect()

            try Task.checkCancellation()

            sessionInfo = camera.information; remoteProperties = camera.properties

            settings = camera.currentSettings(); isConnected = true; isDemo = false
            if autoSyncCameraPhotos, let camera = camera as? OriginalTransferCamera {
                do { try await prepareOriginalSync(camera) }
                catch { message = "原尺寸传输未就绪：\(error.localizedDescription)" }
            }

            connectionStatus = "已连接 \(sessionInfo?.model ?? "Sony 相机") · \(transport)"

            notice = camera.liveViewError.map { "已连接；监看启动失败：\($0)" } ?? "相机会话已建立"

            ConnectionDiagnostics.log("Session established; capture=\(camera.capabilities.capture); liveView=\(camera.capabilities.liveView)")

            if camera.capabilities.liveView {

                liveViewStatus = "相机会话已连接，正在等待首帧"

                startFrameLoop()

            } else {

                liveViewStatus = camera.liveViewError.map { "监看启动失败：\($0)" } ?? "机身未提供当前模式可用的实时画面接口"

                notice = liveViewStatus

            }

            startPropertyRefresh()

        } catch {

            camera.disconnect(); client = nil

            if Task.isCancelled { connectionStatus = "连接已取消"; return }

            connectionStatus = "连接失败：\(error.localizedDescription)"

            liveViewStatus = "相机会话未建立，无法接收画面"

            let ns = error as NSError

            ConnectionDiagnostics.log("Session failed; domain=\(ns.domain); code=\(ns.code)")

            message = connectionStatus

        }

    }

    private func startFrameLoop() {

        liveTask?.cancel()

        liveTask = Task { [weak self] in

            var lastFrameAt = Date()

            var stalled = false

            var receivedFrame = false

            while !Task.isCancelled {

                guard let self, let client = self.client else { return }

                do {

                    let image = try await client.liveFrame(); guard !Task.isCancelled else { return }

                    if !receivedFrame || stalled { ConnectionDiagnostics.log("Live view received valid frame") }

                    receivedFrame = true; stalled = false; lastFrameAt = Date()

                    self.liveViewStatus = self.isDemo ? "演示画面" : "实时画面已连接"

                    self.frame = image; self.updatePreview()

                    if self.recordingPreview, let session = self.recordingSessionID {
                        do { try await self.recorder.append(image, sessionID: session) }
                        catch {
                            // A late callback from a closed session must not stop a newer recording.
                            if self.recordingSessionID == session {
                                self.message = "监看录制中断：\(error.localizedDescription)"
                                await self.stopPreviewRecording()
                            }
                        }
                    }

                }

                catch CameraError.frameUnavailable {

                    guard !Task.isCancelled else { return }

                    if !stalled, Date().timeIntervalSince(lastFrameAt) >= 10 {

                        stalled = true

                        self.renderTask?.cancel(); self.frame = nil; self.renderedFrame = nil

                        self.liveViewStatus = receivedFrame ? "已超过 10 秒未收到新画面，请检查相机网络" : "已等待 10 秒，尚未收到有效画面。请检查机身遥控模式"

                        self.notice = self.liveViewStatus

                        ConnectionDiagnostics.log("Live view stalled; received prior frame=\(receivedFrame)")
                        if self.recordingPreview || self.startingPreview {
                            await self.stopPreviewRecording()
                        }

                    }

                }

                catch {

                    guard !Task.isCancelled else { return }

                    self.renderTask?.cancel(); self.frame = nil; self.renderedFrame = nil

                    self.liveViewStatus = "实时画面中断：\(error.localizedDescription)"

                    self.notice = self.liveViewStatus

                    let nsError = error as NSError
                    ConnectionDiagnostics.log("Live view stream failed: domain=\(nsError.domain); code=\(nsError.code); reason=\(error.localizedDescription)")
                    if self.recordingPreview || self.startingPreview {
                        await self.stopPreviewRecording()
                    }

                    return

                }

                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }

            }

        }

    }

    private func startPropertyRefresh() {

        refreshTask?.cancel()

        refreshFailures = 0

        refreshTask = Task { [weak self] in

            while !Task.isCancelled {

                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }

                guard let self, !self.busy, let camera = self.client as? RemoteCameraClient else { continue }

                do {

                    let values = try await camera.readProperties()

                    guard !Task.isCancelled, self.client === camera else { return }

                    guard !self.busy else { continue }

                    self.remoteProperties = values; self.settings = camera.currentSettings(); self.refreshFailures = 0

                    guard let camera = camera as? OriginalTransferCamera else { continue }
                    self.pendingCameraPhotos = camera.pendingImageCount

                    if self.autoSyncCameraPhotos, !self.autoSyncPaused, camera.pendingImageCount > 0 {

                        await self.syncPending(automatically: true)

                    } else if !self.autoSyncPaused {

                        let destination = values.first { $0.code == 0xD222 }?.current

                        if !self.autoSyncCameraPhotos { self.cameraSyncStatus = "机身照片自动接收已关闭" }

                        else if destination.map({ $0 & 1 == 0 }) == true { self.cameraSyncStatus = "机身仅保存到存储卡；可开启传输或查看存储卡" }

                        else if camera.pendingImageCount < 0 { self.cameraSyncStatus = "机身未返回待传队列，可通过存储卡查看照片" }

                        else { self.cameraSyncStatus = "正在等候机身新照片" }

                    }

                }

                catch {

                    guard !Task.isCancelled else { return }

                    guard !self.busy, self.client === camera else { continue }

                    self.refreshFailures += 1

                    if self.refreshFailures < 3 { self.notice = "暂时无法读取机身状态，正在重试"; continue }

                    ConnectionDiagnostics.log("Session lost after three property read failures")

                    self.disconnect(force: true); self.connectionStatus = "相机连接中断"; self.message = error.localizedDescription; return

                }

            }

        }

    }

    func setRemoteProperty(_ property: RemoteProperty, value: Int64) async {

        guard !busy, let camera = client as? RemoteCameraClient else { return }

        busy = true; defer { busy = false }

        do {

            try await camera.setProperty(property.code, value: value)

            remoteProperties = camera.properties; settings = camera.currentSettings(); selectedPresetID = nil

            ConnectionDiagnostics.log("Property verified; code=\(property.code); requested=\(value)")

        } catch {

            remoteProperties = camera.properties; settings = camera.currentSettings()

            let actual = camera.properties.first { $0.code == property.code }

            let actualLabel = actual.map { $0.label($0.current) } ?? "未取得"

            message = "\(property.localizedName)：请求 \(property.label(value))，机身当前 \(actualLabel)。\n\(error.localizedDescription)"

            ConnectionDiagnostics.log("Property verification failed; code=\(property.code); requested=\(value); actual=\(actual.map { String($0.current) } ?? "unknown"); \(error.localizedDescription)")

        }

    }

    func restartLiveView() async {

        guard !busy, isConnected, let camera = client as? RemoteCameraClient else { return }

        busy = true; defer { busy = false }

        liveTask?.cancel(); renderTask?.cancel(); frame = nil; renderedFrame = nil

        liveViewStatus = "正在重新连接实时画面…"

        do {
            try await camera.restartLiveView()
            sessionInfo = camera.information
            startFrameLoop()
        }

        catch { liveViewStatus = "画面恢复失败：\(error.localizedDescription)"; message = liveViewStatus }

    }

    func resumeMonitoring() async {

        // iOS can suspend the network receiver in the background. A camera

        // control session may remain alive even though its HTTP stream ended.

        guard isConnected, !isDemo, !busy, sessionInfo?.liveView == true else { return }

        await restartLiveView()

    }

    // For capture(), force=true even if the last preview frame is still cached.
    private func recoverPreviewAfterTransfer(force: Bool = false) async {
        guard !Task.isCancelled,
              isConnected,
              sessionInfo?.liveView == true,
              let camera = client as? SonyCameraClient else { return }
        guard force || frame == nil else { return }

        let oldTask = liveTask
        liveTask = nil
        oldTask?.cancel()
        if let oldTask { await oldTask.value }

        liveViewStatus = "正在恢复实时画面…"
        var lastError: Error?

        // Give the camera time to return from still capture / media transfer mode.
        for delay in [UInt64(400_000_000), 900_000_000, 1_500_000_000] {
            do {
                try await Task.sleep(nanoseconds: delay)
                try Task.checkCancellation()
                guard client === camera, isConnected else { return }
                try await camera.restartLiveView()
                guard !Task.isCancelled else { return }
                startFrameLoop()
                ConnectionDiagnostics.log("Live view restarted after capture / transfer")
                return
            } catch {
                guard !Task.isCancelled else { return }
                lastError = error
                ConnectionDiagnostics.log("Live view restart failed: \(error.localizedDescription)")
            }
        }

        liveViewStatus = "照片操作结束，但画面恢复失败：\(lastError?.localizedDescription ?? "未知错误")"
        notice = liveViewStatus
    }

    func enableCameraPhotoTransfer() async {
        guard !busy, let camera = client as? OriginalTransferCamera else { return }
        busy = true
        defer { busy = false }
        do {
            try await prepareOriginalSync(camera)
            remoteProperties = camera.properties
            autoSyncCameraPhotos = true
            cameraSyncStatus = "已开启原文件接收"
        } catch { message = error.localizedDescription }
    }

    private func prepareOriginalSync(_ camera: OriginalTransferCamera) async throws {
        if camera.properties.first(where: { $0.code == 0xD222 }) == nil && camera.pendingImageCount < 0 {
            throw CameraError.unsupported("机身尚未报告原片传输状态，请在机身确认遥控保存设置。")
        }
        try await ensureOriginalPhotoSize(camera)
        if let position = camera.properties.first(where: { $0.code == 0xD222 }), position.current & 1 == 0 {
            guard position.writable, position.values.contains(17) else {
                throw CameraError.unsupported("请在机身将保存位置设为「相机与手机」。")
            }
            try await camera.setProperty(position.code, value: 17)
        }
        remoteProperties = camera.properties
    }

    private func ensureOriginalPhotoSize(_ camera: OriginalTransferCamera) async throws {
        guard let size = camera.properties.first(where: { $0.code == 0xD268 }) else { return }
        if size.current != 1 {
            guard size.writable, size.values.contains(1) else {
                throw CameraError.unsupported("机身当前发送小尺寸照片。请在机身将传输图像尺寸设为“原尺寸”后拍摄。")
            }
            try await camera.setProperty(size.code, value: 1)
            remoteProperties = camera.properties
            guard camera.properties.first(where: { $0.code == size.code })?.current == 1 else {
                throw CameraError.unsupported("机身尚未确认原尺寸传输，请检查机身设置。")
            }
        }
    }

    func toggleMovie() async {

        guard !busy, sessionInfo?.movie == true, let camera = client as? SonyCameraClient else { return }

        busy = true; defer { busy = false }

        do { try await camera.toggleMovie(); notice = "录像切换命令已发送，请以机身录制状态为准" }

        catch { message = error.localizedDescription }

    }

    func focus(x: Double, y: Double) async {

        guard !busy, sessionInfo?.touch == true, let camera = client as? SonyCameraClient else { return }

        do { try await camera.focus(x: Int(max(0, min(1, x)) * 640), y: Int(max(0, min(1, y)) * 480)) }

        catch { message = error.localizedDescription }

    }

    func syncPending(automatically: Bool = false) async {

        guard !busy, let camera = client as? OriginalTransferCamera else { return }

        if automatically && (autoSyncPaused || !autoSyncCameraPhotos) { return }

        if !automatically { autoSyncPaused = false }

        busy = true; defer { busy = false }

        let look = photoLook

        notice = "正在接收待传照片，不会再次触发快门…"

        cameraSyncStatus = "正在接收机身照片…"

        ConnectionDiagnostics.log("Pending image download started")

        do {

            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Pending-\(UUID().uuidString).download")
            beginCameraTransfer(camera, id: "pending")
            defer { endCameraTransfer() }
            let metadata = try await camera.downloadPendingOriginal(to: temporary)
            endCameraTransfer()
            ConnectionDiagnostics.log("Pending original received; bytes=\(metadata.size)")
            let saved = await saveCameraOriginal(temporary, metadata: metadata, look: look)

            guard client === camera, !Task.isCancelled else { return }

            autoSyncPaused = !saved

            cameraSyncStatus = saved ? "机身照片已接收并显示在 A7C2 相册" : "接收已暂停，请查看照片处理提示"

            await recoverPreviewAfterTransfer()

        } catch {

            guard client === camera, !Task.isCancelled else { return }

            autoSyncPaused = true

            cameraSyncStatus = "自动接收已暂停：\(error.localizedDescription)"

            notice = "照片同步未完成"

            message = error.localizedDescription

            ConnectionDiagnostics.log("Pending image download failed: \(error.localizedDescription)")

        }

    }

    @discardableResult func loadContents(next: Bool = false) async -> Bool {

        guard !busy, let camera = client as? SonyCameraClient else { return false }

        busy = true; defer { busy = false }

        do {

            let page = try await camera.contents(after: next ? contentsCursor : 0)

            guard !Task.isCancelled, client === camera else { return false }

            var all = next ? cameraFiles : []

            for file in page.files where !all.contains(where: { $0.id == file.id }) { all.append(file) }

            cameraFiles = all.sorted { $0.created > $1.created }; contentsCursor = page.next

            contentsStatus = "已读取 \(all.count) 个文件。\(page.next == 0 ? "已到末页。" : "还有较新文件，可继续读取。")"

            return true

        } catch { contentsStatus = "读取失败：\(error.localizedDescription)"; return false }

    }

    func cameraThumbnail(for file: CameraMediaFile) async throws -> UIImage {

        guard !busy, let camera = client as? SonyCameraClient else { throw CameraError.disconnected }

        busy = true; defer { busy = false }

        return try await camera.thumbnail(key: file.key)

    }

    func startPreviewRecording() async {
        guard !busy, !switchingWorkspace, !startingPreview, !recordingPreview, !finishingPreview, !Task.isCancelled, let frame else { return }
        workspace = .video
        startingPreview = true
        previewStopRequested = false
        defer { startingPreview = false }
        let look: (CubeLUT, Double)? = bakeLUTIntoVideos && lutEnabled
            ? lut.map { ($0, lutIntensity.isFinite ? max(0, min(1, lutIntensity)) : 1) } : nil
        let demo = isDemo
        var openedSession: UUID?
        notice = "正在准备监看录制…"
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Monitor-\(UUID().uuidString).mov")
            let pixelSize = CGSize(width: frame.size.width * frame.scale, height: frame.size.height * frame.scale)
            let session = try await recorder.begin(url: url, size: pixelSize, cube: look?.0, intensity: look?.1 ?? 1)
            openedSession = session
            guard !previewStopRequested, !Task.isCancelled else {
                await recorder.cancel(sessionID: session)
                notice = "监看录制已取消"
                return
            }
            try await recorder.append(frame, sessionID: session)
            guard !previewStopRequested, !Task.isCancelled else {
                await recorder.cancel(sessionID: session)
                notice = "监看录制已取消"
                return
            }
            recordingSessionID = session
            recordingIsDemo = demo
            recordingLook = look
            recordingPreview = true
            notice = look.map { "正在录制监看视频 · \($0.0.title) · \(Int($0.1 * 100))%（无声）" }
                ?? "正在录制监看视频（无声、原始色彩）"
        } catch {
            if let openedSession { await recorder.cancel(sessionID: openedSession) }
            notice = "监看录制未开始"
            message = "无法开始录制：\(error.localizedDescription)"
        }
    }

    func stopPreviewRecording() async {
        if startingPreview {
            previewStopRequested = true
            return
        }
        guard recordingPreview, !finishingPreview, let session = recordingSessionID else { return }
        recordingPreview = false
        recordingSessionID = nil
        finishingPreview = true
        let look = recordingLook
        let demo = recordingIsDemo
        let saveAutomatically = autoSave
        recordingLook = nil
        defer { finishingPreview = false }
        // Give the writer and local index time to finish when the app backgrounds.
        // The App copy is committed before any potentially deferred Photos prompt.
        var backgroundTask: UIBackgroundTaskIdentifier = .invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CompleteMonitorVideo") {
            Task { @MainActor in
                if backgroundTask != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                    backgroundTask = .invalid
                }
            }
        }
        defer {
            if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) }
        }
        notice = "正在完成监看视频…"
        do {
            let file = try await recorder.finish(sessionID: session)
            let video = try library.addVideo(file, isDemo: demo, lutName: look?.0.title, lutIntensity: look?.1)
            let title = look == nil ? "监看视频" : "LUT 监看视频"
            notice = "\(title)已保存至 App"
            if saveAutomatically {
                notice = "\(title)已保留，正在保存到手机相册…"
                do {
                    try await library.saveToSystem(video)
                    notice = "\(title)已保存到手机相册"
                } catch {
                    notice = "\(title)已保留在 App，待补存"
                    message = "视频写入手机相册失败：\(error.localizedDescription)。可在相册页重试保存。"
                }
            } else {
                notice = "\(title)已保存至 App；自动保存已关闭，可在相册页保存到手机相册"
            }
        } catch {
            notice = "监看视频未保存"
            message = "监看视频保存失败：\(error.localizedDescription)"
        }
    }

    func localCameraFile(for file: CameraMediaFile) -> CapturedPhoto? {
        library.importedPhoto(sourceCameraKey: cameraFileKey(file))
    }

    private func cameraFileKey(_ file: CameraMediaFile) -> String {
        // Content IDs may be reused after changing cameras/cards. Cache only within
        // this connection, and include the name/size/date of the listed original.
        "\(cameraMediaNamespace)|\(file.key)|\(file.name)|\(file.size)|\(file.created)"
    }

    @discardableResult func downloadCameraFile(_ file: CameraMediaFile) async -> CapturedPhoto? {
        if let existing = localCameraFile(for: file) { return existing }
        guard !busy, file.downloadable, let camera = client as? SonyCameraClient else { return nil }
        busy = true
        let sourceKey = cameraFileKey(file)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Camera-\(UUID().uuidString).download")
        beginCameraTransfer(camera, id: file.id, total: file.size)
        defer {
            busy = false
            endCameraTransfer()
        }
        contentsStatus = "正在下载原文件：\(file.filename)"
        do {
            try await camera.downloadContent(file: file, to: temporary)
            endCameraTransfer()
            let photo = try library.addOriginalFile(temporary, filename: file.filename, isDemo: false,
                sourceCameraKey: sourceKey, createdAt: ISO8601DateFormatter().date(from: file.created))
            contentsStatus = "原文件已保存在 App：\(file.filename)"
            notice = contentsStatus
            if autoSave {
                do { try await library.saveToSystem(photo) }
                catch { message = "原文件已保留，可导出；系统相册保存未完成：\(error.localizedDescription)" }
            }
            await recoverPreviewAfterTransfer()
            return photo
        } catch {
            contentsStatus = cameraTransferCancelled ? "下载已取消，机身原文件保留" : "原文件下载失败"
            message = cameraTransferCancelled ? "传输已取消。若画面未恢复，请重新连接相机。" : error.localizedDescription
            await recoverPreviewAfterTransfer()
            return nil
        }
    }

    func cancelCameraTransfer() {
        guard transferringFileID != nil else { return }
        cameraTransferCancelled = true
        (client as? OriginalTransferCamera)?.cancelTransfer()
    }

    private func beginCameraTransfer(_ camera: OriginalTransferCamera, id: String, total: UInt64? = nil) {
        cameraTransferCancelled = false
        transferringFileID = id
        transferredBytes = 0
        transferProgress = total == nil ? nil : 0
        transferProgressTask?.cancel()
        transferProgressTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let bytes = camera.transferProgress
                self.transferredBytes = max(0, bytes)
                if let total, total > 0 { self.transferProgress = min(1, Double(max(0, bytes)) / Double(total)) }
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            }
        }
    }

    private func endCameraTransfer() {
        transferProgressTask?.cancel(); transferProgressTask = nil
        transferringFileID = nil; transferProgress = nil
    }



    init(library: PhotoLibrary? = nil) {
        self.library = library ?? PhotoLibrary()

        autoSave = UserDefaults.standard.object(forKey: "autoSave") as? Bool ?? true

        autoSyncCameraPhotos = UserDefaults.standard.object(forKey: "autoSyncCameraPhotos") as? Bool ?? true

        host = UserDefaults.standard.string(forKey: "cameraHost") ?? ""

        bakeLUTIntoPhotos = UserDefaults.standard.object(forKey: "bakeLUTIntoPhotos") as? Bool ?? true

        bakeLUTIntoVideos = UserDefaults.standard.object(forKey: "bakeLUTIntoVideos") as? Bool ?? true

        let storedIntensity = UserDefaults.standard.object(forKey: "lutIntensity") as? Double ?? 1

        lutIntensity = storedIntensity.isFinite ? max(0, min(1, storedIntensity)) : 1

        lutEnabled = UserDefaults.standard.bool(forKey: "lutEnabled")

        presets = ShootingPreset.defaults

        do {

            if FileManager.default.fileExists(atPath: presetURL.path) {

                let data = try Data(contentsOf: presetURL)

                let saved = try JSONDecoder().decode([ShootingPreset].self, from: data)

                for preset in saved { _ = try ShootingPreset.decode(JSONEncoder().encode(preset)) }

                guard Set(saved.map(\.id)).count == saved.count else { throw PresetError.invalidDocument }

                presets = saved

            }

            if FileManager.default.fileExists(atPath: lutURL.path) {

                lut = try CubeLUT(text: String(contentsOf: lutURL, encoding: .utf8))

            }

            if let issue = self.library.loadError { message = "照片索引读取失败：\(issue)" }

        } catch { message = "本地资料读取失败：\(error.localizedDescription)" }

    }



    func startDemo() async {

        guard !busy, !startingPreview, !finishingPreview else { return }

        busy = true; defer { busy = false }

        if recordingPreview { await stopPreviewRecording() }

        let demo = DemoCameraClient()

        do {

            try await demo.connect()

            frame = try await demo.liveFrame()

            liveTask?.cancel(); refreshTask?.cancel()

            client?.disconnect(); client = demo; isDemo = true; isConnected = false; sessionInfo = nil; remoteProperties = []

            bluetoothLink?.stop(); bluetoothLink = nil

            settings = CameraSettings(); selectedPresetID = nil

            notice = "演示模式 · 画面和参数来自模拟器"

            updatePreview()

            startFrameLoop()

        } catch { message = error.localizedDescription }

    }



    func disconnect(force: Bool = false) {

        guard !busy || force else { return }
        cancelCameraTransfer()
        cameraMediaNamespace = UUID().uuidString

        if startingPreview { previewStopRequested = true }

        if recordingPreview { Task { await stopPreviewRecording() } }

        liveTask?.cancel(); refreshTask?.cancel()

        bluetoothLink?.stop(); bluetoothLink = nil

        client?.disconnect(); client = nil; isDemo = false; isConnected = false; sessionInfo = nil; remoteProperties = []; frame = nil; renderedFrame = nil

        renderTask?.cancel(); analysis = MonitorAnalysis(); cameraFiles = []; contentsCursor = 0; notice = "相机未连接"; connectionStatus = "相机未连接"
        monitorOptions.locked = false; fullscreen = false; workspace = .photo

        liveViewStatus = "尚未连接相机"

        pendingCameraPhotos = -1; autoSyncPaused = false; cameraSyncStatus = "连接后自动接收机身的待传照片"

    }



    func apply(_ value: CameraSettings, presetID: UUID? = nil) async {

        guard !busy else { return }

        guard let client else { message = CameraError.disconnected.localizedDescription; return }

        busy = true; defer { busy = false }

        do {

            settings = try await client.apply(value)

            selectedPresetID = presetID

            notice = isDemo ? "演示参数已更新" : "相机参数已更新"

        } catch {

            if let camera = client as? RemoteCameraClient { remoteProperties = camera.properties; settings = camera.currentSettings(); selectedPresetID = nil }

            message = error.localizedDescription

        }

    }

    func applyPreset(_ preset: ShootingPreset) async {

        guard let remote = preset.remoteValues, preset.version == 2 else { await apply(preset.settings, presetID: preset.id); return }

        guard !busy, let camera = client as? RemoteCameraClient else { message = "此预设需要连接真实相机。"; return }

        if let model = preset.cameraModel, model != sessionInfo?.model { message = "此预设来自 \(model)，与当前机型不一致。"; return }

        busy = true; defer { busy = false }

        do {

            let properties = try await camera.readProperties()

            let changes = try remote.compactMap { entry -> (RemoteProperty, Int64)? in

                guard let p = properties.first(where: { $0.code == entry.code }) else { throw CameraError.unsupported("相机不支持预设中的参数") }

                if p.current == entry.value { return nil }

                guard p.writable, p.values.contains(entry.value) else { throw CameraError.unsupported("当前模式不允许预设中的 \(p.localizedName)") }

                return (p, entry.value)

            }

            for (property, value) in changes { try await camera.setProperty(property.code, value: value) }

            remoteProperties = camera.properties; settings = camera.currentSettings(); selectedPresetID = preset.id

            notice = "机身预设已应用并回读核对"

        } catch {

            _ = try? await camera.readProperties(); remoteProperties = camera.properties; settings = camera.currentSettings(); selectedPresetID = nil

            message = "预设未完整应用；请核对机身当前参数。\(error.localizedDescription)"

        }

    }



    func capture() async {
        guard canShoot, let client else { return }
        busy = true
        defer { busy = false }

        let look = photoLook
        let shouldPauseLiveView = !isDemo &&
            client is SonyCameraClient &&
            sessionInfo?.liveView == true
        var monitorPaused = false

        notice = "正在拍摄并等待相机传送照片…"
        let destination = remoteProperties.first { $0.code == 0xD222 }?.current
        ConnectionDiagnostics.log("Capture requested; demo=\(isDemo); destination=\(destination.map(String.init) ?? "unknown"); saveToPhotos=\(autoSave)")

        do {
            if shutterDelay > 0 {
                for remaining in stride(from: shutterDelay, through: 1, by: -1) {
                    countdown = remaining
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                countdown = 0
            }

            // Sony may close or interrupt the live view stream while capturing.
            // Cancel and finish the receiver BEFORE issuing the still capture command.
            if shouldPauseLiveView {
                monitorPaused = true
                liveViewStatus = "拍摄中，实时画面暂时暂停…"
                let oldTask = liveTask
                liveTask = nil
                oldTask?.cancel()
                if let oldTask { await oldTask.value }
                ConnectionDiagnostics.log("Live view receiver stopped for still capture")
            }

            // Send the shutter command only once; never retry it after a download error.
            if let camera = client as? CameraFileCapture {
                if let queued = camera as? OriginalTransferCamera { try await prepareOriginalSync(queued) }
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Capture-\(UUID().uuidString).download")
                if let queued = camera as? OriginalTransferCamera { beginCameraTransfer(queued, id: "capture") }
                defer { endCameraTransfer() }
                let metadata = try await camera.captureOriginal(to: temporary)
                endCameraTransfer()
                ConnectionDiagnostics.log("Captured original received; bytes=\(metadata.size)")
                if monitorPaused {
                    await recoverPreviewAfterTransfer(force: true)
                    monitorPaused = false
                }
                _ = await saveCameraOriginal(temporary, metadata: metadata, look: look)
            } else {
                let data = try await client.capture()
                _ = await saveCapture(data, demo: isDemo, look: look)
            }
        } catch {
            countdown = 0
            notice = "拍摄或传输未完成，请查看提示"
            message = "拍摄未完成：\(error.localizedDescription)"
            ConnectionDiagnostics.log("Capture or transfer failed: \(error.localizedDescription)")

            // A still photo can already exist on the camera even when downloading fails.
            // Recover monitoring; do not send another capture command.
            if monitorPaused {
                await recoverPreviewAfterTransfer(force: true)
            }
        }
    }

    /// The transferred original always gets its own record and Photos receipt.
    /// LUT output is an additional JPEG, never a replacement for the camera file.
    @discardableResult func saveCameraOriginal(_ file: URL, metadata: CameraOriginalMetadata, look: (CubeLUT, Double)?) async -> Bool {
        do {
            let original = try library.addOriginalFile(file, filename: metadata.filename, isDemo: false, createdAt: metadata.creationDate, rendition: metadata.rendition)
            var saveIDs: Set<UUID> = [original.id]
            var renderingError: String?
            if let (cube, intensity) = look, !original.isRAW, !original.isVideo {
                do {
                    try library.beginProcessing(original.id)
                    defer { library.endProcessing(original.id) }
                    notice = "原文件已保留，正在生成独立 LUT 照片…"
                    let url = library.url(for: original)
                    let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url, options: .mappedIfSafe) }.value
                    let processed = try await renderer.renderPhoto(data, cube: cube, intensity: intensity)
                    let derivative = try library.addLUTDerivative(processed, original: original, name: cube.title, intensity: intensity)
                    saveIDs.insert(derivative.id)
                } catch { renderingError = "原文件已保留，LUT 成片未生成：\(error.localizedDescription)" }
            }
            notice = "\(metadata.rendition ?? "相机原文件")已保存至 App：\(metadata.filename)"
            if autoSave {
                do {
                    _ = try await library.saveToSystem(ids: saveIDs)
                    notice = saveIDs.count > 1 ? "\(metadata.rendition ?? "原文件")与 LUT 成片已分别存入系统相册" : "\(metadata.rendition ?? "相机原文件")已存入系统相册"
                } catch {
                    notice = "原文件已保留在 App，可导出或补存"
                    message = "系统相册未完成保存：\(error.localizedDescription)"
                }
            }
            if let renderingError { message = [message, renderingError].compactMap { $0 }.joined(separator: "\n") }
            // A LUT / Photos failure must not stop receipt of the next RAW+JPEG companion.
            return true
        } catch {
            notice = "相机原文件未完成本地保存"
            message = error.localizedDescription
            return false
        }
    }

    @discardableResult private func saveCapture(_ data: Data, demo: Bool, look: (CubeLUT, Double)?) async -> Bool {

        do {

            var photo = try library.add(data, isDemo: demo)

            ConnectionDiagnostics.log("Captured image saved to app; demo=\(demo)")

            if let (cube, intensity) = look {

                notice = "正在生成全尺寸 LUT 照片…"

                do {

                    try library.beginProcessing(photo.id)
                    defer { library.endProcessing(photo.id) }
                    let processed = try await renderer.renderPhoto(data, cube: cube, intensity: intensity)

                    photo = try library.applyLUTResult(processed, to: photo, name: cube.title, intensity: intensity)

                    ConnectionDiagnostics.log("Full-resolution LUT photo saved; source preserved")

                } catch {

                    notice = "原片已保留，LUT 直出未完成"

                    message = "LUT 照片生成失败：\(error.localizedDescription)。原片可在 A7C2 相册查看。"

                    return false

                }

            }

            notice = "\(demo ? "演示照片" : "相机照片")已保存至 App"

            if autoSave {

                notice = "照片已接收，正在保存到手机相册…"

                do {

                    try await library.saveToSystem(photo); notice = "\(photo.lutName != nil ? "LUT 照片" : demo ? "演示照片" : "相机照片")已保存到手机相册"

                    ConnectionDiagnostics.log("Captured image saved to Photos")

                } catch {

                    notice = "照片已保留在 App，相册保存未完成"

                    message = error.localizedDescription

                    let ns = error as NSError

                    ConnectionDiagnostics.log("Photos save failed; domain=\(ns.domain); code=\(ns.code)")

                }

            } else {

                notice = "照片已保存至 A7C2；自动存入系统相册已关闭"

            }

            return true

        } catch {

            notice = "照片已接收，但 App 保存失败"

            message = "照片保存失败：\(error.localizedDescription)"

            let ns = error as NSError

            ConnectionDiagnostics.log("App image save failed; domain=\(ns.domain); code=\(ns.code)")

            return false

        }

    }



    func checkNetwork(authenticated: Bool = true) async {

        guard !probing else { return }

        probing = true; defer { probing = false }

        do { probeResult = try await NetworkProbe().check(host: host, port: authenticated ? 22 : 15740) }

        catch { probeResult = error.localizedDescription }

    }



    func addPreset(name: String) {

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty, trimmed.count <= 40 else { message = "预设名称需为 1–40 个字。"; return }

        var preset = ShootingPreset(name: trimmed, category: "CUSTOM", settings: settings)

        if isConnected {

            let values = remoteProperties.filter { $0.writable && $0.values.contains($0.current) }

            guard !values.isEmpty else { message = "相机没有可保存的可写参数。"; return }

            preset.version = 2; preset.cameraModel = sessionInfo?.model

            preset.remoteValues = values.map { .init(code: $0.code, value: $0.current) }

        }

        persistPresets(presets + [preset])

    }

    func removePreset(_ preset: ShootingPreset) {

        persistPresets(presets.filter { $0.id != preset.id })

        if selectedPresetID == preset.id { selectedPresetID = nil }

    }

    private func persistPresets(_ updated: [ShootingPreset]) {

        do { try JSONEncoder().encode(updated).write(to: presetURL, options: .atomic); presets = updated }

        catch { message = "预设保存失败：\(error.localizedDescription)" }

    }

    func importPreset(_ url: URL) {

        do {

            let data = try readExternal(url, limit: 1_048_576)

            var preset = try ShootingPreset.decode(data)

            preset.id = UUID()

            persistPresets(presets + [preset])

        } catch { message = error.localizedDescription }

    }

    func exportPreset(_ preset: ShootingPreset) throws -> URL {

        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("A7C2-\(preset.id.uuidString).json")

        try encoder.encode(preset).write(to: url, options: .atomic)

        return url

    }

    func clearLUT() throws {
        if FileManager.default.fileExists(atPath: lutURL.path) {
            try FileManager.default.removeItem(at: lutURL)
        }
        lut = nil
        lutEnabled = false
        updatePreview()
    }

    func importLUT(_ url: URL) {

        do {

            guard url.pathExtension.lowercased() == "cube" else { throw CubeError.invalid("请选择 .cube 格式的 3D LUT 文件。") }

            let data = try readExternal(url, limit: 16_777_216)

            guard let text = String(data: data, encoding: .utf8) else { throw CubeError.invalid("LUT 需要 UTF-8 文本格式。") }

            let cube = try CubeLUT(text: text, fallbackName: url.deletingPathExtension().lastPathComponent)

            try data.write(to: lutURL, options: .atomic)

            lut = cube; lutEnabled = true; updatePreview()

        } catch { message = error.localizedDescription }

    }

    private func readExternal(_ url: URL, limit: Int) throws -> Data {

        let access = url.startAccessingSecurityScopedResource()

        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let handle = try FileHandle(forReadingFrom: url)

        defer { try? handle.close() }

        let data = try handle.read(upToCount: limit + 1) ?? Data()

        guard data.count <= limit else { throw CubeError.invalid("导入文件过大。") }

        return data

    }

    func updatePreview() {

        renderTask?.cancel()

        guard let frame else { renderedFrame = nil; analysis = MonitorAnalysis(); return }

        let activeLUT = lutEnabled ? lut : nil

        let options = monitorOptions

        let intensity = lutIntensity

        renderTask = Task {

            var image: UIImage?

            if let activeLUT { image = await renderer.render(frame, cube: activeLUT, intensity: intensity) }

            guard !Task.isCancelled else { return }

            let processed = await monitorProcessor.process(image ?? frame, options: options)

            guard !Task.isCancelled else { return }

            renderedFrame = image

            analysis = processed

            if activeLUT != nil && image == nil { message = "LUT 预览生成失败。" }

        }

    }

}
