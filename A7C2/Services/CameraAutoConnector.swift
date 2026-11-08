import SwiftUI

struct CameraCredentials: Codable, Equatable {
    let user: String
    let password: String
    let fingerprint: String
    var complete: Bool { !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty && !fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Only connects a camera selected by the user. A matching display name is a
/// discovery hint, not an authenticated identity; SSH still verifies its key.
@MainActor final class CameraAutoConnector: ObservableObject {
    enum Phase: Equatable { case idle, waitingForNetwork, checking, needsAuthentication, connecting, connected, failed }
    typealias Connect = (String, CameraCredentials?) async -> String?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = "点击相机，自动衔接配对、网络识别与控制连接。"
    @Published private(set) var selectedHost: String?
    private var selectedName: String?
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private let probe: (String, UInt16) async -> Bool
    var running: Bool { [.waitingForNetwork, .checking, .needsAuthentication, .connecting].contains(phase) }

    init(probe: @escaping (String, UInt16) async -> Bool = { host, port in
        do { _ = try await NetworkProbe().check(host: host, port: port); return true }
        catch { return false }
    }) { self.probe = probe }

    func beginBluetooth(name: String) {
        cancel()
        selectedName = name; phase = .waitingForNetwork
        status = "正在衔接 \(name)。请完成蓝牙确认；加入机身 Wi-Fi 后返回，App 会继续连接。"
    }

    func matchingCamera(in devices: [DiscoveredCamera]) -> DiscoveredCamera? {
        guard phase == .waitingForNetwork, let selectedName else { return nil }
        let name = selectedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let matches = devices.filter { $0.identifiedAsSony && $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == name }
        if matches.count > 1 { status = "发现多台同名相机，请在 Wi-Fi 列表选择要连接的设备。" }
        else if matches.isEmpty, !devices.isEmpty { status = "Wi-Fi 设备名称与所选蓝牙相机不同，请在 Wi-Fi 列表选择对应机身。" }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The previous host is a routing hint, never proof of identity. The PTP
    /// handshake still checks Sony and saved SSH fingerprints remain mandatory.
    static func reconnectCandidate(in devices: [DiscoveredCamera], lastConnectedHost: String) -> DiscoveredCamera? {
        guard !lastConnectedHost.isEmpty else { return nil }
        let matches = devices.filter {
            $0.host == lastConnectedHost && ($0.identifiedAsSony || $0.openPorts.contains(15740))
        }
        return matches.count == 1 ? matches[0] : nil
    }

    func select(_ device: DiscoveredCamera, credentials: CameraCredentials?, connect: @escaping Connect) {
        cancel()
        selectedHost = device.host; phase = .checking
        ConnectionDiagnostics.log("Selected network candidate; Sony identity=\(device.identifiedAsSony)")
        status = "正在检查 \(device.name) 的连接服务…"
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            let sshAvailable = await self.probe(device.host, 22)
            guard self.generation == token, !Task.isCancelled else { return }
            // A saved pin is an explicit authentication choice. Never downgrade
            // a previously authenticated camera because its SSH probe timed out.
            if sshAvailable || credentials != nil {
                guard let credentials, credentials.complete else {
                    self.phase = .needsAuthentication
                    self.status = "请填写机身访问认证信息，完成后继续连接。"
                    ConnectionDiagnostics.log("SSH reachable; waiting for camera credentials")
                    return
                }
                await self.establish(host: device.host, credentials: credentials, token: token, connect: connect)
            } else {
                let directAvailable = await self.probe(device.host, 15740)
                guard self.generation == token, !Task.isCancelled else { return }
                guard directAvailable else {
                    self.phase = .failed
                    self.status = "未能访问相机连接服务。请检查当前 Wi-Fi、机身 PC 遥控与访问认证设置后重试。"
                    return
                }
                await self.establish(host: device.host, credentials: nil, token: token, connect: connect)
            }
        }
    }

    func authenticate(_ credentials: CameraCredentials, connect: @escaping Connect) {
        guard phase == .needsAuthentication, let host = selectedHost, credentials.complete else { return }
        let token = generation
        phase = .connecting
        task = Task { [weak self] in await self?.establish(host: host, credentials: credentials, token: token, connect: connect) }
    }

    func connectExplicitly(host: String, credentials: CameraCredentials?, connect: @escaping Connect) {
        cancel()
        selectedHost = host; phase = .connecting
        let token = generation
        task = Task { [weak self] in await self?.establish(host: host, credentials: credentials, token: token, connect: connect) }
    }

    private func establish(host: String, credentials: CameraCredentials?, token: UUID, connect: Connect) async {
        guard generation == token, !Task.isCancelled else { return }
        phase = .connecting; status = "正在建立相机控制会话…"
        let error = await connect(host, credentials)
        guard generation == token, !Task.isCancelled else { return }
        phase = error == nil ? .connected : .failed
        status = error ?? "相机已连接"
    }

    func cancel() {
        generation = UUID(); task?.cancel(); task = nil
        selectedName = nil; selectedHost = nil; phase = .idle
        status = "自动衔接已停止，可重新选择相机。"
    }

    func networkChanged() {
        guard [.checking, .needsAuthentication, .connecting].contains(phase) else { return }
        cancel(); phase = .failed
        status = "手机网络已变化，已停止旧连接。请在新网络中重新选择相机。"
        ConnectionDiagnostics.log("Pending connection cancelled after network path change")
    }
}
