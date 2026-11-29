import SwiftUI

struct MonitorView: View {
    @EnvironmentObject private var store: CameraStore
    @State private var showingMore = false
    @State private var sheet: Panel?
    @State private var showExposure = false
    @State private var presentedInitialDiscovery = false
        @State private var developing = false
    enum Panel: String, Identifiable {
        case connection, presets, lut, photos, settings, assist, parameters
        var id: String { rawValue }
    }
    var body: some View {
        Group {
            if store.frame == nil && !store.isConnected && !store.isDemo {
                CameraLandingView(workspace: store.workspace, selectWorkspace: switchWorkspace,
                                  connect: { sheet = .connection }, demo: { Task { await store.startDemo() } },
                                  grading: openDevelop, parameters: { openExposure() }, filters: { sheet = .lut },
                                  gallery: { sheet = .photos }, settings: { sheet = .settings },
                                  record: { connectForWorkspace(.video) }, capture: { connectForWorkspace(.photo) })
            } else { monitorScene }
        }
        .accessibilityHidden(sheet != nil || showExposure || developing)
        .background(Color.black)
        .overlay(alignment: .bottom) {
            if (store.fullscreen || store.monitorOptions.locked),
               store.startingPreview || store.recordingPreview || store.finishingPreview {
                recordingControl.padding(.bottom, 12)
            }
        }
        .overlay {
            if showingMore {
                StudioActionPanel(title: "监看操作", close: { showingMore = false }) { moreActions }
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            guard !presentedInitialDiscovery else { return }
            presentedInitialDiscovery = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--develop-demo") { developing = true; return }
            if ProcessInfo.processInfo.arguments.contains("--reference-home") || ProcessInfo.processInfo.arguments.contains("--demo") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
            #endif
            if !store.isConnected && !store.isDemo { sheet = .connection }
        }
        .onChange(of: store.connectionStatus) { status in
            let enabled = UserDefaults.standard.object(forKey: "autoEnterCamera") as? Bool ?? true
            if status == "相机连接中断", enabled, !store.isDemo, sheet == nil {
                sheet = .connection
            }
        }
        .onChange(of: store.autoSave) { enabled in
            store.notice = enabled ? "照片与录制完成的视频将自动存入系统相册" : "自动保存已关闭，照片与视频仍保留在 A7C2"
        }
        .fullScreenCover(item: $sheet) { panel in
            Group {
                switch panel {
                case .connection: ConnectionView()
                case .presets: PresetsView()
                case .lut: LUTView(onDone: { sheet = nil })
                case .photos: GalleryView(library: store.library)
                case .settings: SettingsView()
                case .assist: AssistToolsView()
                case .parameters: RemoteParametersView(onDone: { sheet = nil })
                }
            }.environmentObject(store).preferredColorScheme(.dark)
                .overlay(alignment: .bottom) { MessageBanner().environmentObject(store) }
        }
        .fullScreenCover(isPresented: $showExposure) {
            ExposureView(onDone: { showExposure = false }).environmentObject(store)
                .overlay(alignment: .bottom) { MessageBanner().environmentObject(store) }
        }
        .fullScreenCover(isPresented: $developing) { PhotoDevelopView(library: store.library) }
        .environment(\.switchCameraWorkspace, switchWorkspace)
        .alert("A7C2", isPresented: Binding(get: { store.message != nil && sheet == nil && !showExposure && !developing }, set: { if !$0 { store.message = nil } })) {
            Button("知道了", role: .cancel) { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private var monitorScene: some View {
        ZStack {
            // The image owns the full window; controls float above it rather
            // than reducing the camera viewport to make room for side rails.
            monitor.ignoresSafeArea()
                .allowsHitTesting(!store.monitorOptions.locked)
            // Optional compact LUT palette stays over the preview without
            // replacing the normal shutter/focus controls.
            if !store.monitorOptions.locked && !store.fullscreen {
                HStack(spacing: 0) {
                    MonitorLUTQuickOverlay(openLibrary: { sheet = .lut })
                        .environmentObject(store)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            if !store.monitorOptions.locked {
                VStack(spacing: 0) {
                    if store.fullscreen {
                        HStack {
                            connectionButton
                            Spacer()
                            workspacePicker
                            Spacer()
                            dockButton("chevron.down", "展开监看工具") {
                                withAnimation(.easeInOut(duration: 0.2)) { store.fullscreen = false }
                            }.modifier(MonitorGlass())
                        }
                    } else {
                        topDock
                    }
                    Spacer(minLength: 0)
                    if !store.fullscreen { bottomReadout }
                }
                .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 8)
            } else {
                VStack {
                    HStack {
                        Spacer()
                        Button { store.monitorOptions.locked = false } label: {
                            Label("解锁", systemImage: "lock.open")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 16).frame(height: 44)
                        }.buttonStyle(.plain).foregroundColor(Studio.accent).modifier(MonitorGlass())
                    }
                    Spacer()
                }.padding(12)
            }
        }
    }

    private var topDock: some View {
        HStack(spacing: 8) {
            connectionButton
            Spacer(minLength: 0)
            workspacePicker
            HStack(spacing: 0) {
                dockButton("slider.horizontal.3", "曝光与镜头参数") { openExposure() }
                dockButton("camera.filters", "LUT 与照片风格", active: store.lutEnabled && store.lut != nil) { sheet = .lut }
                dockButton("photo.on.rectangle", "已保存照片与视频") { sheet = .photos }
                moreMenu
                Rectangle()
                    .fill(.white.opacity(0.14))
                    .frame(width: 0.5, height: 14)
                    .padding(.horizontal, 4)
                if store.workspace == .video { videoButton }
                else { shutterButton }
            }.padding(.horizontal, 4).modifier(MonitorGlass())
        }
    }

    private var workspacePicker: some View {
        CameraWorkspacePicker(selection: store.workspace, select: switchWorkspace, grading: openDevelop)
            .disabled(store.busy || store.switchingWorkspace || store.finishingPreview)
    }

    private func switchWorkspace(_ mode: CameraWorkspace) {
        guard !store.busy, !store.switchingWorkspace, !store.finishingPreview else { return }
        Task {
            guard await store.selectWorkspace(mode) else { return }
            // Dismissing the root presentation also removes any editor opened by
            // the gallery or LUT library, so switching always reaches the camera.
            sheet = nil; showExposure = false; developing = false
        }
    }

    private func openDevelop() {
        showingMore = false
        guard !store.busy, !store.switchingWorkspace, !store.finishingPreview else { return }
        Task {
            guard await store.selectWorkspace(store.workspace) else { return }
            developing = true
        }
    }

    private func connectForWorkspace(_ mode: CameraWorkspace) {
        Task {
            guard await store.selectWorkspace(mode) else { return }
            sheet = .connection
        }
    }

    private var moreMenu: some View {
        Button { showingMore.toggle() } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("更多监看工具")
    }


    @ViewBuilder private var moreActions: some View {

            Group {
            if store.isConnected {
                Button("重新连接画面") { showingMore = false; Task { await store.restartLiveView() } }.disabled(store.busy)
                if store.sessionInfo?.movie == true {
                    Button("切换机身内部录像") { showingMore = false; Task { await store.toggleMovie() } }.disabled(store.busy)
                }
            }
            Button { showingMore = false; sheet = .presets } label: { Label("拍摄预设", systemImage: "square.stack") }
            Button { showingMore = false; sheet = .assist } label: { Label("监看辅助", systemImage: "waveform.path") }
            Button { showingMore = false; sheet = .settings } label: { Label("设置", systemImage: "gearshape") }
            Button(action: openDevelop) { Label("图片调色与原片导出", systemImage: "slider.horizontal.3") }
            Button { showingMore = false;
                Task { if store.recordingPreview { await store.stopPreviewRecording() } else { await store.startPreviewRecording() } }
            } label: {
                Label(store.startingPreview ? "正在开始录制…" : (store.finishingPreview ? "正在保存视频…" : (store.recordingPreview ? "停止并保存监看视频" : "录制监看视频")), systemImage: store.recordingPreview ? "stop.circle.fill" : "record.circle")
            }.disabled(store.startingPreview || store.finishingPreview || (!store.recordingPreview && store.frame == nil))
            }
            Divider()
            Toggle(isOn: $store.grid) { Label("构图网格", systemImage: "grid") }
            Toggle(isOn: $store.autoSave) { Label("自动保存到手机相册", systemImage: "square.and.arrow.down") }
            Button { showingMore = false; switchWorkspace(.monitor) } label: {
                Label("收起工具，纯净监看", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Divider()
            if store.isDemo || store.isConnected {
                Button(store.isDemo ? "退出演示" : "断开相机", role: .destructive) {
                    showingMore = false
                    Task {
                        guard await store.selectWorkspace(.photo) else { return }
                        store.disconnect()
                    }
                }.disabled(store.busy || store.switchingWorkspace || store.finishingPreview)
            }

    }

   
   
    private var connectionButton: some View {

        Button {
            // 直接打开原来的相机连接页面
            sheet = .connection
        } label: {

            HStack(spacing: 6) {

                // 连接状态指示灯
                Circle()
                    .fill(
                        store.isConnected || store.isDemo
                            ? Studio.accent
                            : Color.gray
                    )
                    .frame(width: 6, height: 6)

                // 相机名称
                Text(store.isDemo ? "演示" : store.sessionInfo?.model ?? "相机")
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)

                // 下拉标识
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: 11)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .stroke(
                        .white.opacity(0.17),
                        lineWidth: 0.8
                    )
            }
        }
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        .buttonStyle(.plain)
        .accessibilityLabel(
            store.isConnected
                ? "相机已连接，打开连接管理"
                : "打开相机连接页面"
        )
    }



    private func dockButton(_ icon: String, _ label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .regular))
                .foregroundColor(active ? Studio.accent : .white.opacity(0.9))
                .frame(width: 44, height: 44)
        }.buttonStyle(.plain).accessibilityLabel(label)
            .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    private var videoButton: some View {
        Button {
            Task {
                if store.recordingPreview || store.startingPreview { await store.stopPreviewRecording() }
                else { await store.startPreviewRecording() }
            }
        } label: {
            Group {
                if store.startingPreview || store.finishingPreview { ProgressView().tint(.red) }
                else { Image(systemName: store.recordingPreview ? "stop.circle.fill" : "record.circle")
                    .font(.system(size: 22, weight: .regular)).foregroundColor(.red) }
            }.frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(store.busy || store.switchingWorkspace || store.finishingPreview || (!store.recordingPreview && !store.startingPreview && store.frame == nil))
        .accessibilityIdentifier("camera.record")
        .accessibilityLabel(store.startingPreview ? "取消开始录制" : (store.finishingPreview ? "正在保存视频" : (store.recordingPreview ? "停止并保存监看视频" : "开始录制监看视频")))
    }

    /// Recording controls stay visible when the tool dock is collapsed or touch is locked.
    private var recordingControl: some View {
        HStack(spacing: 10) {
            if store.finishingPreview {
                ProgressView().tint(Studio.accent)
                Text("正在保存视频…").font(.system(size: 13, weight: .semibold))
            } else if store.startingPreview {
                ProgressView().tint(.red)
                Text("准备录制…").font(.system(size: 13, weight: .medium))
                Button("取消") { Task { await store.stopPreviewRecording() } }
                    .font(.system(size: 13, weight: .semibold)).frame(minHeight: 44)
            } else {
                Label("REC", systemImage: "record.circle.fill")
                    .font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundColor(.red)
                Button { Task { await store.stopPreviewRecording() } } label: {
                    Label("停止并保存", systemImage: "stop.fill")
                        .font(.system(size: 13, weight: .semibold)).frame(minHeight: 44)
                }.accessibilityLabel("停止录制并保存监看视频")
            }
        }
        .buttonStyle(.plain)
        .foregroundColor(.white)
        .padding(.horizontal, 14).frame(minHeight: 44)
        .background(Color.black.opacity(0.80), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
    }

    private var shutterButton: some View {
        Button { Task { await store.capture() } } label: {
            ZStack {
                Circle()
                    .stroke(.white.opacity(store.canShoot ? 0.95 : 0.3), lineWidth: 1.4)
                    .frame(width: 28, height: 28)

                Circle()
                    .fill(store.canShoot ? Color.white : Color.white.opacity(0.2))
                    .frame(width: 20, height: 20)

                if store.busy {
                    ProgressView()
                        .tint(Studio.accent)
                        .scaleEffect(0.75)
                }
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!store.canShoot)
        .accessibilityIdentifier("camera.shutter")
        .accessibilityLabel(store.isDemo ? "拍摄演示照片" : "遥控拍照")
    }
    private var bottomReadout: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if store.startingPreview || store.recordingPreview || store.finishingPreview { recordingControl }
            HStack(alignment: .bottom, spacing: 12) {
            if store.frame != nil {
                VStack(alignment: .leading, spacing: 8) {
                    ScopesOverlay(analysis: store.analysis)
                    Button { openExposure() } label: {
                        HStack(spacing: 14) {
                            readout("", store.settings.shutter)
                            readout("", store.settings.aperture)
                            readout("ISO", store.settings.iso)
                            readout("", store.settings.compensation + " EV")
                        }.padding(.horizontal, 14).frame(minHeight: 44)
                    }.buttonStyle(.plain).modifier(MonitorGlass())
                        .accessibilityLabel("曝光参数，点击调整")
                }
            }
            Spacer(minLength: 0)
           
            VStack(alignment: .trailing, spacing: 3) {

                if store.workspace == .video {
                    Text("手机监看录制 · 无声").foregroundColor(.white.opacity(0.85))
                        .font(.system(size: 11, weight: .medium))
                }

                if store.lutEnabled, let lut = store.lut {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Studio.accent)
                            .frame(width: 5, height: 5)

                        Text(store.bakeLUTIntoPhotos ? "LUT 直出" : "LUT 预览")
                            .foregroundColor(Studio.accent)

                        Text(lut.title)
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    .font(.system(size: 9, weight: .medium))
                }

                Text(store.notice)
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: 160, alignment: .trailing)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .modifier(MonitorGlass())
            .allowsHitTesting(false)

            }
        }
    }
    private func readout(_ title: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            if !title.isEmpty { Text(title).font(.system(size: 9, weight: .regular, design: .monospaced)).foregroundColor(.white.opacity(0.5)) }
            Text(value).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundColor(.white.opacity(0.9)).lineLimit(1)
        }
    }
    private func openExposure() {
        if store.isConnected { sheet = .parameters }
        else { showExposure = true }
    }

    private var monitor: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let image = store.renderedFrame ?? store.frame {
                    liveImage(image, in: geometry.size)
                    if store.isDemo { FocusMark().stroke(.white.opacity(0.65), lineWidth: 1).frame(width: 38, height: 38).allowsHitTesting(false) }
                    if store.countdown > 0 { Text("\(store.countdown)").font(.system(size: 80, weight: .light, design: .rounded)).foregroundColor(.white).shadow(radius: 8).allowsHitTesting(false) }
                } else {
                    LinearGradient(colors: [Studio.panel, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    LUTPreviewFrameGuides().stroke(.white.opacity(0.22), lineWidth: 1)
                        .frame(width: geometry.size.width * 0.84, height: geometry.size.height * 0.70)
                        .allowsHitTesting(false)
                    VStack(spacing: 14) {
                        Image(systemName: "viewfinder").font(.system(size: 42, weight: .ultraLight)).foregroundColor(Studio.accent)
                        Text(store.isConnected ? "等待相机画面" : "让画面占据整个视野").font(.system(size: 26, weight: .semibold))
                        Text(store.isConnected ? store.liveViewStatus : "连接 Sony 相机，开启实时监看与遥控拍摄")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.55)).multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            if store.isConnected {
                                Button("恢复实时画面") { Task { await store.restartLiveView() } }.buttonStyle(.bordered).tint(.white).disabled(store.busy)
                            }
                            Button { sheet = .connection } label: {
                                Label(store.isConnected ? "连接诊断" : "连接相机", systemImage: "link")
                                    .padding(.horizontal, 26).frame(height: 46).foregroundColor(.black)
                                    .background(Studio.accent, in: Capsule())
                                    .shadow(color: Studio.accent.opacity(0.20), radius: 16, y: 6)
                            }.buttonStyle(.plain)
                            if !store.isConnected {
                                Button { Task { await store.startDemo() } } label: {
                                    Label("体验演示", systemImage: "play")
                                        .padding(.horizontal, 26).frame(height: 46).foregroundColor(.white)
                                        .modifier(MonitorGlass())
                                }.buttonStyle(.plain).disabled(store.busy)
                            }
                        }.font(.system(size: 12, weight: .semibold)).padding(.top, 6)
                    }.padding(24)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }
    }

    private func liveImage(_ image: UIImage, in size: CGSize) -> some View {
        let options = store.monitorOptions
        let ratio = Double(image.size.width / max(1, image.size.height)) * options.desqueeze
        let width = min(size.width, size.height * ratio), height = min(size.height, size.width / ratio)
        let origin = CGPoint(x: (size.width - width) / 2, y: (size.height - height) / 2)
        return ZStack {
            ZStack {
                Image(uiImage: image).resizable()
                if let overlay = store.analysis.overlay { Image(uiImage: overlay).resizable().interpolation(.none) }
            }.frame(width: width, height: height)
                .scaleEffect(x: options.zoom * (options.mirror ? -1 : 1), y: options.zoom * (options.flip ? -1 : 1))
            if store.grid { GridOverlay().stroke(.white.opacity(0.22), lineWidth: 0.5).frame(width: width, height: height) }
            if options.guide > 0 {
                Rectangle().stroke(Studio.accent.opacity(0.65), lineWidth: 1)
                    .frame(width: min(width, height * options.guide), height: min(height, width / options.guide))
            }
        }.frame(width: size.width, height: size.height).clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { gesture in
                guard gesture.location.x >= origin.x, gesture.location.x <= origin.x + width,
                      gesture.location.y >= origin.y, gesture.location.y <= origin.y + height else { return }
                var x = ((gesture.location.x - origin.x) / width - 0.5) / options.zoom + 0.5
                var y = ((gesture.location.y - origin.y) / height - 0.5) / options.zoom + 0.5
                if options.mirror { x = 1 - x }; if options.flip { y = 1 - y }
                Task { await store.focus(x: x, y: y) }
            })
    }

}

private struct MonitorGlass: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }
}

struct GridOverlay: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        for i in 1...2 {
            let x = rect.width * CGFloat(i) / 3, y = rect.height * CGFloat(i) / 3
            p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: rect.height))
            p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: rect.width, y: y))
        }
        return p
    }
}
struct FocusMark: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (x, y, dx, dy) in [(0.0, 0.0, 1.0, 1.0), (1.0, 0.0, -1.0, 1.0), (0.0, 1.0, 1.0, -1.0), (1.0, 1.0, -1.0, -1.0)] {
            let point = CGPoint(x: r.width * x, y: r.height * y)
            p.move(to: CGPoint(x: point.x + 9 * dx, y: point.y)); p.addLine(to: point); p.addLine(to: CGPoint(x: point.x, y: point.y + 9 * dy))
        }
        return p
    }
}
