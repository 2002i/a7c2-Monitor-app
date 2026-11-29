import Network
import SonyCameraBridge
import SwiftUI

struct DiscoveredCamera: Decodable, Identifiable, Equatable {
    let host: String
    let name: String
    let identifiedAsSony: Bool
    let openPorts: [UInt16]
    var id: String { host }
    init(host: String, name: String, identifiedAsSony: Bool = true, openPorts: [UInt16] = []) {
        self.host = host; self.name = name; self.identifiedAsSony = identifiedAsSony; self.openPorts = openPorts
    }
    private enum CodingKeys: String, CodingKey { case host, name }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        host = try values.decode(String.self, forKey: .host); name = try values.decode(String.self, forKey: .name)
        identifiedAsSony = true; openPorts = []
    }
}

@MainActor final class CameraDiscovery: ObservableObject {
    @Published private(set) var wifiDevices: [DiscoveredCamera] = []
    @Published private(set) var status = "正在准备 Wi-Fi 设备识别…"
    @Published private(set) var searching = false
    @Published private(set) var wifiAvailable = false
    @Published private(set) var networkRevision = 0
    @Published private(set) var networkStatus = "正在检查手机 Wi-Fi…"
    private let discover: (String) async throws -> [DiscoveredCamera]
    private let probe: @Sendable (String, UInt16) async -> Bool
    private var generation = UUID()
    private var monitorID = UUID()
    private var pathMonitor: NWPathMonitor?
    private var gateways: [String] = []
    var wifiGateway: String? { gateways.first }
    private var rememberedHost = ""
    private var scanTask: Task<Void, Never>?

    init(discover: @escaping (String) async throws -> [DiscoveredCamera] = { host in
        let text = try await Task.detached {
            var error: NSError?
            let text = MobileDiscoverHost(host, &error)
            if let error { throw error }; return text
        }.value
        return try JSONDecoder().decode([DiscoveredCamera].self, from: Data(text.utf8))
    }, probe: @escaping @Sendable (String, UInt16) async -> Bool = { host, port in
        do { _ = try await NetworkProbe().check(host: host, port: port); return true }
        catch { return false }
    }) { self.discover = discover; self.probe = probe }

    func startAutoDiscovery(rememberedHost: String, identifyDevices: Bool = true) {
        self.rememberedHost = rememberedHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pathMonitor == nil else { if identifyDevices { scheduleAutomaticSearch() }; return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        pathMonitor = monitor
        monitorID = UUID(); let identity = monitorID
        monitor.pathUpdateHandler = { [weak self] path in
            let candidates = path.gateways.compactMap { endpoint -> String? in
                guard case .hostPort(let host, _) = endpoint, case .ipv4(let address) = host else { return nil }
                return String(describing: address)
            }
            let ready = path.status == .satisfied
            DispatchQueue.main.async {
                guard let self, self.pathMonitor != nil, self.monitorID == identity else { return }
                self.updateNetwork(available: ready, gateways: candidates)
                if ready && identifyDevices { self.scheduleAutomaticSearch() }

            }
        }
        monitor.start(queue: DispatchQueue(label: "A7C2.WiFiPath"))
    }
    func stopAutoDiscovery() {
        pathMonitor?.cancel(); pathMonitor = nil; monitorID = UUID()
        scanTask?.cancel(); scanTask = nil; generation = UUID(); wifiDevices = []
    }
    // Every path callback invalidates old responses, including a different
    // network that reuses the same router IP. Also independently testable.
    func updateNetwork(available: Bool, gateways: [String]) {
        generation = UUID(); networkRevision += 1; wifiAvailable = available
        self.gateways = gateways; wifiDevices = []; scanTask?.cancel()
        networkStatus = available ? "手机 Wi-Fi 路径可用，仍需确认相机服务" : "手机尚无可用 Wi-Fi 路径"
        status = available ? "正在检查当前网络…" : "请先在系统设置加入相机 Wi-Fi，再返回继续。"
        ConnectionDiagnostics.log("Wi-Fi path available=\(available); candidate gateways=\(gateways.count); revision=\(networkRevision)")
    }
    private func scheduleAutomaticSearch() {
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            guard let self else { return }
            // A network change can happen while an old unicast query is still
            // returning. Wait for it to finish, then query the new path.
            while self.searching {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self.searchAutomatically()
        }
    }
    func searchAutomatically(rememberedHost updatedHost: String? = nil) async {
        if let updatedHost { rememberedHost = updatedHost.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard wifiAvailable else { status = "请先在系统设置加入相机 Wi-Fi，再返回继续。"; return }
        let hosts = ([rememberedHost] + gateways).filter { !$0.isEmpty }
        var seen = Set<String>()
        let candidates = hosts.filter { seen.insert($0).inserted }.prefix(3)
        guard !candidates.isEmpty else { status = "没有可识别的网络地址；可在下方手动填写机身 IP。"; return }
        await search(hosts: Array(candidates))
    }
    func searchWiFi(host: String) async {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { status = "请先填写相机 IP。"; return }
        await search(hosts: [trimmed])
    }
    private func search(hosts: [String]) async {
        guard !searching else { return }; searching = true; defer { searching = false }
        status = "正在识别当前网络中的 Sony 相机…"
        let token = generation
        var found: [DiscoveredCamera] = []
        var lastError: String?
        for host in hosts {
            guard !Task.isCancelled else { return }
            var candidates: [DiscoveredCamera] = []
            do { candidates = try await discover(host) }
            catch { lastError = error.localizedDescription }
            guard !Task.isCancelled, token == generation else { return }
            if candidates.isEmpty {
                // A camera may accept control connections without answering
                // SSDP. Offer the address, but never call an open SSH port Sony.
                async let ssh = probe(host, 22)
                async let ptp = probe(host, 15740)
                let services = await (ssh, ptp)
                guard !Task.isCancelled, token == generation else { return }
                let ports: [UInt16] = (services.0 ? [22] : []) + (services.1 ? [15740] : [])
                ConnectionDiagnostics.log("Service check \(host); ssh=\(services.0); ptp=\(services.1); no SSDP identity")
                if !ports.isEmpty { candidates = [DiscoveredCamera(host: host, name: "待确认设备 · " + host, identifiedAsSony: false, openPorts: ports)] }
            } else { ConnectionDiagnostics.log("Sony discovery response from \(host)") }
            for candidate in candidates where !found.contains(where: { $0.id == candidate.id }) { found.append(candidate) }

        }
        guard !Task.isCancelled, token == generation else { return }
        wifiDevices = found
        if !found.isEmpty { status = "发现 \(found.count) 个 Wi-Fi 候选；请选择机身对应设备继续连接。" }
        else { status = lastError.map { "识别未完成：\($0)。仍可手动填写机身 IP。" } ?? "未收到 Sony 服务响应。可先蓝牙配对，或手动填写机身 IP 连接。" }
    }
}
