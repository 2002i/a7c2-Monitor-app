import SwiftUI

private enum CameraRoute: String, CaseIterable {
    case usb = "USB 遥控"
    case smart = "智能遥控"
    case network = "Wi-Fi 遥控"
}

struct ConnectionView: View {
    @AppStorage("connectionRoute") private var route: CameraRoute = .usb
    @AppStorage("smartRemoteAddress") private var smartAddress = ""
    @StateObject private var usb = SonyUSBDiscovery()
    @State private var monitorConnection: Task<Void, Never>?

    @EnvironmentObject private var store: CameraStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var discovery = CameraDiscovery()
    @StateObject private var bluetooth = SonyBluetoothManager()
    @StateObject private var automatic = CameraAutoConnector()
    @AppStorage("autoEnterCamera") private var autoEnterCamera = true
    @AppStorage("lastConnectedCameraHost") private var lastConnectedHost = ""
    @State private var automaticAttempts = Set<String>()
    @State private var automaticStopped = false
    @State private var useAuthentication = true
    @State private var user = ""
    @State private var password = ""
    @State private var fingerprint = ""
    @State private var showManual = false
    @State private var showWiFiPassword = false
    @State private var rememberAuthentication = false
    @State private var share: ShareItem?
    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "连接相机", subtitle: store.isConnected ? "会话已连接" : (store.isDemo ? "演示模式" : "发现设备，开启实时监看与遥控拍摄"), icon: "camera.aperture", onDone: closeConnection)
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 12) {
                    if geometry.size.width > 650 && route == .network {
                        ScrollView { connectionSteps.padding(14) }
                            .frame(width: 176).background(Studio.panel).cornerRadius(12)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if !store.isConnected {
                                Picker("连接方式", selection: $route) {
                                    ForEach(CameraRoute.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }.pickerStyle(.segmented).disabled(store.busy)
                            }
                            if route == .network && geometry.size.width <= 650 { connectionSteps }
                            if route == .network || store.isConnected || store.isDemo {
                                statusCard
                            }
                            if route == .network {
                                if automatic.phase == .needsAuthentication {
                                    connectionCard("相机访问认证", icon: "lock.shield") { authenticationFields }
                                }
                                if let ssid = bluetooth.networkSSID, automatic.selectedHost == nil, !store.isConnected {
                                    networkCard(ssid)
                                }
                                camerasCard
                                manualCard
                            } else if !store.isConnected {
                                monitorCard
                                Button("体验演示画面") {
                                    Task { await store.startDemo(); if store.isDemo { dismiss() } }
                                }.font(.footnote).disabled(store.busy)
                            }
                            diagnosticsCard
                        }.padding(.bottom, 16)
                    }
                }.padding(.horizontal, 16).padding(.top, 8)
            }
        }.background(Studio.background).tint(Studio.accent)
            .task(id: route.rawValue + (store.isConnected ? ".connected" : ".idle")) {
                guard !store.isConnected else { return }
                automatic.cancel(); bluetooth.stop(); discovery.stopAutoDiscovery(); usb.stop()
                switch route {
                case .usb: if usb.authorized { await usb.start() }
                case .smart: discovery.startAutoDiscovery(rememberedHost: "", identifyDevices: false)
                case .network: bluetooth.start(); discovery.startAutoDiscovery(rememberedHost: store.host)
                }
            }
            .onDisappear {
                monitorConnection?.cancel()
                if !store.usesUSBDiscovery(usb) { usb.stop() }
                automatic.cancel()
                if store.retainsBluetoothLink(bluetooth) { bluetooth.pauseDiscovery() } else { bluetooth.stop() }
                discovery.stopAutoDiscovery(); password = ""
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active, route != .usb, !automaticStopped, !store.isConnected {
                    discovery.startAutoDiscovery(rememberedHost: store.host, identifyDevices: route == .network)
                }
            }
            .onChange(of: discovery.wifiDevices) { _ in continueAutomatically() }
            .onChange(of: discovery.networkRevision) { _ in
                automatic.networkChanged()
                if automatic.phase == .failed { password = "" }
            }
            .onChange(of: bluetooth.stage) { stage in
                if stage == .networkReady || stage == .bluetoothReady || stage == .failed { continueAutomatically() }
            }
            .onChange(of: autoEnterCamera) { enabled in if enabled { automaticStopped = false; continueAutomatically() } }
            .onChange(of: automatic.phase) { phase in
                if phase == .needsAuthentication { useAuthentication = true; showManual = true }
                if phase == .failed { showManual = true }
                if phase == .connected { dismiss() }
            }
            .task(id: automatic.phase) {
                guard automatic.phase == .waitingForNetwork else { return }
                // Bound polling; network changes and returning to the app also
                // trigger discovery, even after this foreground polling window.
                for _ in 0..<24 {
                    guard !Task.isCancelled, automatic.phase == .waitingForNetwork else { return }
                    if scenePhase == .active, !bluetooth.stage.inProgress {
                        await discovery.searchAutomatically()
                        continueAutomatically()
                    }
                    do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                }
            }
            .sheet(item: $share) { ShareSheet(items: [$0.url]) }
    }
    private func openMonitor(_ camera: RemoteCameraClient) {
        guard !store.busy else { return }
        let name = route.rawValue
        monitorConnection?.cancel()
        monitorConnection = Task {
            await store.connectRemote(camera, via: name)
            if !Task.isCancelled, store.isConnected { dismiss() }
        }
    }

    @ViewBuilder private var monitorCard: some View {
        if route == .usb {
            connectionCard("USB 遥控拍摄", icon: "cable.connector") {
                Text(usb.status).font(.footnote)
                ForEach(usb.cameras, id: \.self) { camera in
                    Button("连接 " + (camera.name ?? "Sony 相机")) {
                        openMonitor(SonyUSBCamera(camera, discovery: usb))
                    }.buttonStyle(StudioCompactButtonStyle(prominent: true)).disabled(store.busy)
                }
                Button("检测 USB 相机") { Task { usb.stop(); await usb.start() } }
                    .buttonStyle(StudioCompactButtonStyle()).disabled(store.busy)
                Text(store.connectionStatus).font(.caption).textSelection(.enabled)
            }
        } else {
            connectionCard("A6000 · Wi-Fi 智能遥控", icon: "wifi") {
                Text("在机身打开「应用程序列表 → 智能遥控嵌入式」，再到 iPhone 的 Wi-Fi 设置加入机身显示的网络。").font(.footnote)
                TextField("自动使用相机 Wi-Fi 网关，也可填写 IP 或服务 URL", text: $smartAddress)
                    .keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
                Button("连接智能遥控") {
                    let address = smartAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                    openMonitor(SmartRemoteCamera(address: address.isEmpty ? discovery.wifiGateway ?? "" : address))
                }.buttonStyle(StudioCompactButtonStyle(prominent: true)).disabled(store.busy)
                Text(store.connectionStatus).font(.caption).textSelection(.enabled)
            }
        }
    }

    private var currentStep: Int {
        if store.isConnected { return 3 }
        if automatic.phase == .needsAuthentication || automatic.phase == .connecting { return 2 }
        if automatic.phase == .failed, automatic.selectedHost != nil { return 2 }
        if bluetooth.networkSSID != nil || automatic.phase == .checking { return 1 }
        return 0
    }
    private var connectionSteps: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("A7C2").font(.system(size: 20, weight: .semibold, design: .rounded))
            Text("连接后即可监看、调参和拍摄").font(.caption).foregroundColor(Studio.muted)
            stepRow(0, title: "选择相机", subtitle: "发现附近机身")
            stepRow(1, title: "连接 Wi-Fi", subtitle: "手机加入相机网络")
            stepRow(2, title: "进入拍摄", subtitle: "完成访问认证")
            Text("首次连接时，请留意手机与机身的确认提示。").font(.caption).foregroundColor(Studio.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func stepRow(_ number: Int, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if currentStep > number { Image(systemName: "checkmark") }
                else { Text("\(number + 1)").fontWeight(.semibold) }
            }.font(.caption).frame(width: 28, height: 28)
                .foregroundColor(currentStep >= number ? Studio.background : Studio.muted)
                .background(currentStep >= number ? Studio.accent : Studio.raised).clipShape(Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(currentStep == number ? .white : Studio.muted)
                Text(subtitle).font(.caption2).foregroundColor(Studio.muted)
            }
        }.accessibilityElement(children: .combine)
    }
    private var headline: String {
        if store.isConnected { return "相机已连接" }
        switch automatic.phase {
        case .checking: return "正在检查相机连接"
        case .needsAuthentication: return "还差一步：访问认证"
        case .connecting: return "正在建立控制会话"
        case .failed: return "连接未完成"
        default:
            if bluetooth.stage.inProgress { return "正在与相机通信" }
            if bluetooth.stage == .failed { return "蓝牙步骤未完成" }
            if bluetooth.networkSSID != nil { return "下一步：加入相机 Wi-Fi" }
            return discovery.wifiDevices.isEmpty ? "选择你的相机" : "发现可连接的相机"
        }
    }
    private var detail: String {
        if store.isConnected { return store.connectionStatus }
        if bluetooth.stage.inProgress || bluetooth.stage == .failed { return bluetooth.status }
        if [.checking, .needsAuthentication, .connecting, .failed].contains(automatic.phase) { return automatic.status }
        if bluetooth.networkSSID != nil { return "网络信息已读取。请在系统设置中加入下方网络；返回后继续连接。" }
        return "在机身打开“网络 → 连接/PC 遥控 → 智能手机连接”，然后选择下方设备。"
    }
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if bluetooth.stage.inProgress || automatic.phase == .checking || automatic.phase == .connecting { ProgressView().tint(Studio.accent) }
                else { Image(systemName: store.isConnected ? "checkmark.circle.fill" : "camera").foregroundColor(Studio.accent) }
                Text(headline).font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
            }
            Text(detail).font(.system(size: 13)).foregroundColor(Studio.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text(discovery.networkStatus).font(.caption).foregroundColor(Studio.muted)
            Toggle("发现上次相机后自动进入画面", isOn: $autoEnterCamera).font(.footnote)
            if store.isConnected {
                HStack {
                    Button("返回相机") { closeConnection() }.buttonStyle(StudioCompactButtonStyle(prominent: true))
                    Button("断开") { stopConnection(); store.disconnect() }.buttonStyle(StudioCompactButtonStyle()).disabled(store.busy)
                }
            } else if store.isDemo {
                HStack(spacing: 8) {
                    Button("返回演示") { closeConnection() }.buttonStyle(StudioCompactButtonStyle(prominent: true))
                    Button("退出演示") { stopConnection(); store.disconnect(); closeConnection() }
                        .buttonStyle(StudioCompactButtonStyle()).disabled(store.busy || store.finishingPreview)
                }
            } else if automatic.running || bluetooth.stage.inProgress {
                Button("停止本次连接") { stopConnection() }.font(.footnote).buttonStyle(StudioCompactButtonStyle())
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Studio.raised).cornerRadius(16)
    }
    private func connectionCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Studio.panel).cornerRadius(16)
    }
    private func networkCard(_ ssid: String) -> some View {
        connectionCard("相机 Wi-Fi", icon: "wifi") {
            HStack {
                Text(ssid).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Spacer(); Button("复制名称") { UIPasteboard.general.string = ssid }.font(.caption).buttonStyle(StudioCompactButtonStyle())
            }
            if let secret = bluetooth.networkPassword {
                HStack {
                    Text(secret.isEmpty ? "请在机身查看密码" : (showWiFiPassword ? secret : "••••••••"))
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Button { showWiFiPassword.toggle() } label: { Image(systemName: showWiFiPassword ? "eye.slash" : "eye").frame(width: 44, height: 44) }.accessibilityLabel(showWiFiPassword ? "隐藏密码" : "显示密码")
                    Button("复制密码") { UIPasteboard.general.string = secret }.font(.caption).buttonStyle(StudioCompactButtonStyle()).disabled(secret.isEmpty)
                }
            }
            Text("在系统设置加入相机 Wi-Fi 后返回，App 会继续连接。已保存的网络可由 iOS 自动重连。").font(.footnote).foregroundColor(Studio.muted)
            Button("我已加入 Wi-Fi，继续连接") { refreshNetwork() }
                .buttonStyle(StudioCompactButtonStyle(prominent: true)).disabled(discovery.searching || store.busy)
            DisclosureGroup("找不到相机 Wi-Fi？") {
                Text("在机身“智能手机连接”菜单页按删除键，切换到 SSID/密码画面。保持这个画面，再刷新 iPhone 的 Wi-Fi 列表。读取网络信息本身不会开启机身热点。")
                    .font(.footnote).foregroundColor(Studio.muted).padding(.top, 8)
            }.font(.footnote)
        }
    }
    private var camerasCard: some View {
        connectionCard("可连接相机", icon: "camera.on.rectangle") {
            HStack {
                Text(discovery.searching ? "正在检查当前网络…" : "附近蓝牙与当前 Wi-Fi").font(.caption).foregroundColor(Studio.muted)
                Spacer()
                Button("刷新") { bluetooth.restartScan(); refreshNetwork() }.font(.caption).buttonStyle(StudioCompactButtonStyle())
                    .disabled(bluetooth.stage.inProgress || discovery.searching || store.busy)
            }
            ForEach(discovery.wifiDevices) { device in
                HStack(spacing: 12) {
                    Image(systemName: "wifi").foregroundColor(Studio.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.name).font(.subheadline.bold())
                        Text(device.identifiedAsSony ? "Wi-Fi · " + device.host : "服务可达，尚未确认是相机 · " + device.openPorts.map(String.init).joined(separator: ", "))
                            .font(.caption).foregroundColor(Studio.muted)
                    }
                    Spacer()
                    Button("进入") { selectWiFi(device) }.buttonStyle(StudioCompactButtonStyle(prominent: true))
                        .disabled(store.busy || automatic.phase == .checking)
                }.padding(.vertical, 6)
            }
            ForEach(bluetooth.cameras.filter { camera in !discovery.wifiDevices.contains(where: { $0.name == camera.name }) }) { camera in bluetoothRow(camera) }
            if bluetooth.cameras.isEmpty && discovery.wifiDevices.isEmpty {
                Text("尚未发现相机。请让机身停在连接等待页，并保持手机蓝牙开启。").font(.footnote).foregroundColor(Studio.muted)
            }
            if bluetooth.networkSSID != nil || automatic.phase == .failed {
                Text(discovery.status).font(.caption).foregroundColor(Studio.muted).textSelection(.enabled)
            }
        }
    }
    private func bluetoothRow(_ camera: BluetoothCamera) -> some View {
        let active = bluetooth.selectedID == camera.id
        return HStack(spacing: 12) {
            Image(systemName: "camera").foregroundColor(Studio.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(camera.name).font(.subheadline.bold())
                Text(active && bluetooth.stage == .networkReady ? "蓝牙 · 网络信息已读取" : "蓝牙 · 附近设备").font(.caption).foregroundColor(Studio.muted)
            }
            Spacer()
            if active && bluetooth.stage.inProgress { ProgressView() }
            else if active && (bluetooth.stage == .bluetoothReady || bluetooth.stage == .networkReady) {
                Button("重读") { bluetooth.retryNetworkRead() }.buttonStyle(StudioCompactButtonStyle()).disabled(store.busy)
            } else {
                Button("连接") {
                    automaticStopped = false
                    automatic.beginBluetooth(name: camera.name)
                    if let device = automatic.matchingCamera(in: discovery.wifiDevices) { selectWiFi(device) }
                    else { bluetooth.connect(camera) }
                }.buttonStyle(StudioCompactButtonStyle()).disabled(bluetooth.stage.inProgress || !camera.connectable || store.busy || automatic.phase == .checking)
            }
        }.padding(.vertical, 6)
    }
    private var authenticationFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在机身“网络 → 网络选项 → 访问身份验证信息”查看以下内容。访问密码与 Wi-Fi 密码不同。").font(.footnote).foregroundColor(Studio.muted)
            TextField("机身用户名", text: $user).autocapitalization(.none).disableAutocorrection(true)
            SecureField("机身访问密码", text: $password)
            TextField("机身 SHA256 指纹", text: $fingerprint).autocapitalization(.none).disableAutocorrection(true)
            Toggle("成功后记住认证信息", isOn: $rememberAuthentication).font(.footnote)
            Button(store.busy ? "正在连接…" : "认证并进入拍摄") { connectManually() }
                .buttonStyle(StudioCompactButtonStyle(prominent: true))
                .disabled(store.busy || store.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !enteredCredentials.complete || (automatic.running && automatic.phase != .needsAuthentication))
            Text("保存到本机钥匙串；连接时核对机身指纹。").font(.caption).foregroundColor(Studio.muted)
        }.textFieldStyle(.roundedBorder).disabled(store.busy)
    }
    private var manualCard: some View {
        connectionCard("其他连接方式", icon: "slider.horizontal.3") {
            DisclosureGroup("手动填写相机地址", isExpanded: $showManual) {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("相机 IP / 主机名", text: $store.host).keyboardType(.numbersAndPunctuation).autocapitalization(.none).disableAutocorrection(true).textFieldStyle(.roundedBorder).disabled(automatic.running || store.busy)
                    Text("地址填写相机 IP，不是手机 IP。Wi-Fi Direct 可查看该网络详情中的路由器地址。").font(.caption).foregroundColor(Studio.muted)
                    Button("自动检查并连接") { selectWiFi(DiscoveredCamera(host: store.host.trimmingCharacters(in: .whitespacesAndNewlines), name: "指定相机")) }
                        .buttonStyle(StudioCompactButtonStyle()).disabled(store.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || automatic.running || store.busy)
                    if automatic.phase != .needsAuthentication {
                        Toggle("使用相机访问认证", isOn: $useAuthentication).font(.footnote).disabled(automatic.running || store.busy)
                        if useAuthentication { authenticationFields }
                        else {
                            Button("直接建立相机会话") { connectManually() }.buttonStyle(StudioCompactButtonStyle())
                                .disabled(store.host.isEmpty || automatic.running || store.busy)
                        }
                    }
                    Button("清除此地址保存的认证信息") {
                        do { try CameraCredentialStore.remove(host: store.host); password = ""; rememberAuthentication = false; store.notice = "已清除保存的认证信息" }
                        catch { store.message = "无法清除认证信息：\(error.localizedDescription)" }
                    }.font(.caption).disabled(store.host.isEmpty || store.busy || automatic.phase == .checking)
                }.padding(.top, 12)
            }.font(.subheadline)
        }
    }
    private var diagnosticsCard: some View {
        connectionCard("帮助", icon: "questionmark.circle") {
            DisclosureGroup("连接诊断") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(bluetooth.status).font(.caption).foregroundColor(Studio.muted)
                    Text(store.connectionStatus).font(.caption).foregroundColor(Studio.muted)
                    Button("导出连接诊断（不含密码）") { exportDiagnostics() }
                    Button("检测相机连接端口") { Task { await store.checkNetwork(authenticated: useAuthentication) } }.disabled(store.probing || store.host.isEmpty)
                    Text(store.probeResult).font(.caption).foregroundColor(Studio.muted)
                    Link("Sony 相机连接说明 ↗", destination: URL(string: "https://helpguide.sony.net/ilc/2360/v1/en/contents/202h_register_smartphone.html")!)
                }.font(.footnote).padding(.top, 8)
            }.font(.subheadline)
            Button("体验演示画面") { stopConnection(); Task { await store.startDemo(); if store.isDemo { dismiss() } } }.font(.footnote).disabled(store.busy)
        }
    }
    private func stopConnection() { automaticStopped = true; automatic.cancel(); bluetooth.cancelConnection(clearNetwork: true) }
    private func closeConnection() {
        // Stop pending discovery/handshakes before the dismissal animation starts.
        automaticStopped = true
        automatic.cancel()
        discovery.stopAutoDiscovery()
        if store.retainsBluetoothLink(bluetooth) { bluetooth.pauseDiscovery() }
        else { bluetooth.stop() }
        password = ""
        dismiss()
    }
    private func refreshNetwork() {
        automaticStopped = false
        automaticAttempts.removeAll()
        Task { await discovery.searchAutomatically(rememberedHost: store.host); continueAutomatically() }
    }
    private var enteredCredentials: CameraCredentials { CameraCredentials(user: user.trimmingCharacters(in: .whitespacesAndNewlines), password: password, fingerprint: fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private func continueAutomatically() {
        guard route == .network, !store.busy, !store.isConnected, !bluetooth.stage.inProgress, !automaticStopped,
              [.idle, .waitingForNetwork, .failed].contains(automatic.phase) else { return }
        let matched = automatic.matchingCamera(in: discovery.wifiDevices)
        let remembered = autoEnterCamera ? CameraAutoConnector.reconnectCandidate(in: discovery.wifiDevices, lastConnectedHost: lastConnectedHost) : nil
        guard let device = matched ?? remembered else { return }
        let attempt = "\(discovery.networkRevision):\(device.host)"
        guard automaticAttempts.insert(attempt).inserted else { return }
        selectWiFi(device)
    }
    private func selectWiFi(_ device: DiscoveredCamera) {
        guard !store.busy else { return }
        bluetooth.pauseDiscovery()
        store.host = device.host
        let saved = CameraCredentialStore.load(host: device.host)
        user = saved?.user ?? ""; fingerprint = saved?.fingerprint ?? ""; password = ""
        rememberAuthentication = saved != nil
        if saved != nil { useAuthentication = true }
        automatic.select(device, credentials: saved, connect: establishSession)
    }
    private func establishSession(host: String, credentials: CameraCredentials?) async -> String? {
        guard !store.busy else { return "已有相机操作正在进行，请完成后重试。" }
        guard discovery.wifiAvailable else { return "手机尚无可用 Wi-Fi 路径，请先加入相机网络。" }
        guard !Task.isCancelled else { return "连接已取消" }
        store.host = host
        let shouldRemember = rememberAuthentication
        await store.connectCamera(user: credentials?.user ?? "", password: credentials?.password ?? "", fingerprint: credentials?.fingerprint ?? "")
        password = ""
        guard store.isConnected, !Task.isCancelled else { return store.connectionStatus }
        lastConnectedHost = host
        store.retainBluetoothLink(bluetooth)
        if shouldRemember, let credentials {
            do { try CameraCredentialStore.save(credentials, host: host) }
            catch { store.message = "相机已连接，但认证信息未能保存：\(error.localizedDescription)" }
        }
        return nil
    }
    private func connectManually() {
        if automatic.phase == .needsAuthentication {
            automatic.authenticate(enteredCredentials, connect: establishSession)
        } else {
            automatic.cancel(); bluetooth.pauseDiscovery()
            let credentials = useAuthentication ? enteredCredentials : nil
            let host = store.host
            automatic.connectExplicitly(host: host, credentials: credentials, connect: establishSession)
        }
    }
    private func exportDiagnostics() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("A7C2-Connection-diagnostics.txt")
        do {
            let text = "A7C2 connection diagnostics — no credentials or payloads\n" +
                discovery.networkStatus + "\nBLE\n" + bluetooth.diagnostics.joined(separator: "\n") +
                "\nNetwork / Session\n" + ConnectionDiagnostics.lines.joined(separator: "\n")
            try text.write(to: file, atomically: true, encoding: .utf8)
            share = ShareItem(url: file)
        } catch { store.message = error.localizedDescription }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: CameraStore
    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "拍摄设置", subtitle: "原片、色彩与监看偏好", icon: "gearshape")
            Form {
                Section(header: Text("照片与视频保存")) {
                    Toggle("自动保存到系统相册", isOn: $store.autoSave).tint(Studio.accent)
                    Text("照片与录制完成的视频先存入 App，再自动存入系统相册。关闭后仍可在图库手动保存或分享。删除系统相册文件时会另行申请访问权限。").font(.footnote).foregroundColor(Studio.muted)
                }
                Section(header: Text("监看")) {
                    Toggle("三分构图网格", isOn: $store.grid).tint(Studio.accent)
                    Toggle("照片使用 LUT 直出", isOn: $store.bakeLUTIntoPhotos).tint(Studio.accent)
                    Text("机身照片原文件独立保存；启用 LUT 时另生成 JPEG 成片，自动保存会分别写入系统相册。RAW 可在“图片调色”工作台中手动处理，兼容性取决于设备解码支持。机身存储卡文件不变。").font(.footnote).foregroundColor(Studio.muted)
                    Toggle("监看视频使用 LUT 直出", isOn: $store.bakeLUTIntoVideos).tint(Studio.accent)
                        .disabled(store.startingPreview || store.recordingPreview || store.finishingPreview)
                    Text("开录时固定 LUT 与强度。录制手机收到的监看画面，无声、最长边不超过 1280，不包含网格等辅助叠加。视频直接保存所选色彩版本，不另存原色视频。").font(.footnote).foregroundColor(Studio.muted)
                }
                Section(header: Text("A7C2 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.0")")) {
                    Text("最低系统 iOS 15 · iPhone 横屏")
                    Text("目标机身：Sony ILCE-7CM2 / 固件 2.01")
                    Text("各项调节以机身与镜头当前返回的能力为准；照片传输结果可在相册页和连接诊断中查看。").font(.footnote).foregroundColor(Studio.muted)
                }
            }.studioForm().font(.system(size: 13))
        }.background(Studio.background)
    }
}
