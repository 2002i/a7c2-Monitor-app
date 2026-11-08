@preconcurrency import CoreBluetooth
import SwiftUI

struct BluetoothCamera: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var modelCode: String?
    var pairingEnabled: Bool?
    var connectable: Bool
    var lastSeen: Date
}

@MainActor final class SonyBluetoothManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var cameras: [BluetoothCamera] = []
    @Published private(set) var scanning = false
    @Published private(set) var stage = BLEConnectionStage.idle
    @Published private(set) var selectedID: UUID?
    @Published private(set) var status = "正在准备蓝牙搜索…"
    @Published private(set) var networkSSID: String?
    @Published private(set) var networkPassword: String?
    @Published private(set) var diagnostics: [String] = []
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var selected: CBPeripheral?
    private var characteristics: [String: CBCharacteristic] = [:]
    private var pendingServices = Set<String>()
    private var handshake: SonyBLEHandshake?
    private var issuedWrites = Set<String>()
    private var serviceRefreshCount = 0
    private var pendingReads = Set<String>()
    private var values: [String: Data] = [:]
    private var started = false
    private var deadline: Task<Void, Never>?
    private var readRetry: Task<Void, Never>?
    private var readAttempts = 0
    private var scanTimer: Task<Void, Never>?

    override init() {
        super.init()
        diagnostics = Array((UserDefaults.standard.stringArray(forKey: "bluetoothDiagnostics") ?? []).suffix(120))
    }

    func start() {
        started = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else { startScanIfReady() }
    }
    func stop() {
        pauseDiscovery()
        cancelConnection(clearNetwork: true)
    }
    /// Network handoff can keep this GATT link while stopping advertisements.
    func pauseDiscovery() {
        started = false; central?.stopScan(); scanning = false; scanTimer?.cancel()
    }
    func restartScan() { if !stage.inProgress { cameras.removeAll { $0.id != selectedID } }; start() }
    private func startScanIfReady() {
        guard started, let central else { return }
        log("Central state=\(central.state.rawValue); authorization=\(CBManager.authorization.rawValue)")
        guard central.state == .poweredOn else {
            scanning = false
            switch central.state {
            case .unauthorized: status = "请在 iPhone 设置中允许 A7C2 使用蓝牙。"
            case .poweredOff: status = "请打开 iPhone 蓝牙，并在机身进入“智能手机连接”。"
            case .unsupported: status = "当前设备不支持蓝牙；模拟器无法验证真实配对。"
            default: status = "正在准备蓝牙…"
            }
            return
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        scanning = true
        if !stage.inProgress, selected == nil { status = "正在搜索附近相机…请在机身进入“智能手机连接”。" }
        scanTimer?.cancel()
        scanTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                guard let self else { return }
                self.cameras.removeAll { $0.id != self.selectedID && Date().timeIntervalSince($0.lastSeen) > 30 }
                let currentIDs = Set(self.cameras.map(\.id))
                self.peripherals = self.peripherals.filter { currentIDs.contains($0.key) || $0.key == self.selectedID }
            }
        }
    }
    private func log(_ text: String) {
        // Deliberately no raw characteristic payloads, passwords or SSIDs.
        let line = ISO8601DateFormatter().string(from: Date()) + " " + text
        diagnostics.append(line); if diagnostics.count > 120 { diagnostics.removeFirst() }
        UserDefaults.standard.set(diagnostics, forKey: "bluetoothDiagnostics")
        #if DEBUG
        NSLog("[A7C2.BLE] %@", text)
        #endif
    }
    private func armTimeout(seconds: UInt64, message: String) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, self.stage.inProgress else { return }
            self.fail(message)
        }
    }
    func connect(_ camera: BluetoothCamera) {
        guard !stage.inProgress, let central, central.state == .poweredOn,
              let peripheral = peripherals[camera.id] else { return }
        guard peripheral.state != .disconnecting else { status = "正在结束上次连接，请稍后重试。"; return }
        if selected === peripheral, peripheral.state == .connected { retryNetworkRead(); return }
        cancelConnection(clearNetwork: true)
        selected = peripheral; selectedID = camera.id; stage = .connecting
        readAttempts = 0
        log("BEGIN \(UUID().uuidString.prefix(8)); app=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")")
        log("BLE connect requested; Sony manufacturer/service match")
        peripheral.delegate = self
        status = "正在连接 \(camera.name)…请留意 iPhone 和机身的配对提示。"
        armTimeout(seconds: 20, message: "蓝牙连接超时。请将机身置于“智能手机连接”页面后重试。")
        central.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }
    func cancelConnection(clearNetwork: Bool = false) {
        deadline?.cancel(); readRetry?.cancel(); handshake = nil; pendingReads = []; pendingServices = []
        issuedWrites = []; serviceRefreshCount = 0
        if let selected { selected.delegate = nil; central?.cancelPeripheralConnection(selected) }
        selected = nil; selectedID = nil; characteristics = [:]; values = [:]
        if clearNetwork { networkSSID = nil; networkPassword = nil }
        stage = .idle
        status = "已停止蓝牙连接，可重新选择相机。"
    }
    private func fail(_ message: String) {
        log("FAILED: " + message)
        cancelConnection(clearNetwork: true); stage = .failed; status = message
    }
    private func failure(_ operation: String, error: Error) -> String {
        let ns = error as NSError
        return BLEFailureDescription.describe(operation: operation, domain: ns.domain, code: ns.code, detail: ns.localizedDescription)
    }
    private func finishWithoutNetwork(_ message: String) {
        deadline?.cancel(); readRetry?.cancel(); handshake = nil; pendingReads = []; values = [:]
        networkSSID = nil; networkPassword = nil
        stage = .bluetoothReady; status = message
        log("NETWORK INCOMPLETE; BLE link retained: " + message)
    }
    private func connected(_ peripheral: CBPeripheral) {
        guard selected === peripheral, stage == .connecting else { return }
        stage = .discovering; status = "读取 Sony 配对与网络服务…"; log("BLE link established; discovering Sony services")
        armTimeout(seconds: 20, message: "没有及时取得 Sony 蓝牙服务。请检查机身是否处于智能手机连接模式。")
        peripheral.discoverServices(nil)
    }
    private func servicesDiscovered(_ peripheral: CBPeripheral, error: Error?) {
        guard selected === peripheral, stage == .discovering else { return }
        if let error { fail(failure("读取蓝牙服务失败", error: error)); return }
        for service in peripheral.services ?? [] { log("Service \(service.uuid.uuidString)") }
        let services = (peripheral.services ?? []).filter { [SonyBLEProtocol.controlService, SonyBLEProtocol.pairingService].contains($0.uuid.uuidString.uppercased()) }
        guard !services.isEmpty else { fail("没有找到 Sony 智能手机配对服务。请进入机身“智能手机连接”，不要只打开“蓝牙遥控器”。"); return }
        pendingServices = Set(services.map { $0.uuid.uuidString.uppercased() })
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }
    private func characteristicsDiscovered(_ peripheral: CBPeripheral, service: CBService, error: Error?) {
        guard selected === peripheral, stage == .discovering else { return }
        guard peripheral.services?.contains(where: { $0 === service }) == true,
              pendingServices.contains(service.uuid.uuidString.uppercased()) else { return }
        if let error { fail(failure("读取蓝牙特征失败", error: error)); return }
        let used = [SonyBLEProtocol.registration, SonyBLEProtocol.secureAccess, SonyBLEProtocol.controlNotify,
                    SonyBLEProtocol.wifiStatus, SonyBLEProtocol.wifiSSID, SonyBLEProtocol.wifiPassword]
        log("Discovered \(service.characteristics?.count ?? 0) characteristics in \(service.uuid.uuidString)")
        for characteristic in service.characteristics ?? [] {
            let key = SonyBLEProtocol.canonicalUUID(characteristic.uuid.uuidString)
            characteristics[key] = characteristic
            // Keep connection requests and responses in the 120-line export;
            // large camera services used to evict them with unrelated UUIDs.
            if used.contains(key) { log("Characteristic \(key); properties=\(characteristic.properties.rawValue)") }
        }
        pendingServices.remove(service.uuid.uuidString.uppercased())
        guard pendingServices.isEmpty else { return }
        let descriptors = characteristics.values.map {
            SonyBLECharacteristic(uuid: $0.uuid.uuidString, writable: $0.properties.contains(.write),
                notifiable: $0.properties.contains(.notify) || $0.properties.contains(.indicate), notifying: $0.isNotifying)
        }
        handshake = SonyBLEHandshake(characteristics: descriptors, completedWrites: issuedWrites)
        let writes = handshake?.operations.filter { if case .write = $0 { return true }; return false }.count ?? 0
        log("Matched pairing writes=\(writes); previously issued=\(issuedWrites.count); readable network=\(hasNetworkCharacteristics)")
        guard writes > 0 || !issuedWrites.isEmpty || hasNetworkCharacteristics else {
            fail("未匹配到可用的配对或网络接口，没有发送配对请求。请导出诊断；蓝牙链路建立不代表配对完成。")
            return
        }
        performHandshakeOperation(peripheral)
    }
    private func performHandshakeOperation(_ peripheral: CBPeripheral) {
        guard selected === peripheral else { return }
        guard let operation = handshake?.pending else {
            log("GATT request sequence finished; pairing writes issued=\(issuedWrites.count); no bond-state claim")
            if hasNetworkCharacteristics { readNetwork(peripheral) }
            else { finishWithoutNetwork("蓝牙链路已建立，但机身尚未提供可读取的 Wi-Fi 信息。可以重新读取服务，或使用手动 Wi-Fi 连接。") }
            return
        }
        guard let characteristic = characteristics[operation.uuid] else { fail("配对服务已变化，请重新连接。"); return }
        switch operation {
        case .subscribe(let uuid):
            stage = .subscribing; status = "正在启用机身配对通知，请确认系统或机身提示。"
            log("Subscribe \(uuid); wait for acknowledgement")
            armTimeout(seconds: 120, message: "配对通知订阅超时，请检查两端的确认提示。")
            peripheral.setNotifyValue(true, for: characteristic)
        case .write(let uuid, let data):
            stage = uuid == SonyBLEProtocol.registration ? .registering : .requestingSecurity
            status = "正在请求机身配对与受保护访问，请确认 iPhone 和机身提示。"
            log("Write \(uuid); withResponse; wait for acknowledgement")
            armTimeout(seconds: 120, message: "蓝牙安全访问等待超时，请确认两端提示后重试。")
            issuedWrites.insert(uuid)
            peripheral.writeValue(data, for: characteristic, type: .withResponse)
        }
    }
    private var hasNetworkCharacteristics: Bool {
        guard let ssid = characteristics[SonyBLEProtocol.wifiSSID], ssid.properties.contains(.read),
              let password = characteristics[SonyBLEProtocol.wifiPassword], password.properties.contains(.read) else { return false }
        return true
    }
    private func writeFinished(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?) {
        let key = SonyBLEProtocol.canonicalUUID(characteristic.uuid.uuidString)
        guard selected === peripheral, characteristics[key] === characteristic, stage.inProgress else { return }
        handshakeResponse(peripheral, characteristic: characteristic, notification: false, error: error)
    }
    private func handshakeResponse(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, notification: Bool, error: Error?) {
        let key = SonyBLEProtocol.canonicalUUID(characteristic.uuid.uuidString), ns = error as NSError?
        guard var flow = handshake else { return }
        let response = flow.acknowledge(uuid: key, isNotification: notification, errorDomain: ns?.domain, errorCode: ns?.code)
        guard response != .ignored else { return }
        log("\(notification ? "Notify" : "Write") ACK \(key); error=\(ns.map { "\($0.domain):\($0.code)" } ?? "none")")
        if response == .rejected {
            if let error { fail(failure(notification ? "配对通知被拒绝" : "配对写入被拒绝", error: error)) }
            else { fail("机身返回了无效的配对应答，请导出诊断。") }
            return
        }
        handshake = flow
        performHandshakeOperation(peripheral)
    }
    private func notificationFinished(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?) {
        let key = SonyBLEProtocol.canonicalUUID(characteristic.uuid.uuidString)
        guard selected === peripheral, characteristics[key] === characteristic else { return }
        if handshake?.pending == .subscribe(key), error == nil, !characteristic.isNotifying {
            fail("机身没有启用配对通知，请重新连接并导出诊断。"); return
        }
        handshakeResponse(peripheral, characteristic: characteristic, notification: true, error: error)
    }
    private func rediscoverServices(_ peripheral: CBPeripheral) {
        guard selected === peripheral else { return }
        guard serviceRefreshCount < 2 else { fail("机身服务连续变化，已结束本次蓝牙链路。请重新连接并导出诊断。"); return }
        serviceRefreshCount += 1; handshake = nil; pendingReads = []; values = [:]
        readAttempts = 0
        deadline?.cancel(); readRetry?.cancel(); characteristics = [:]; pendingServices = []
        stage = .discovering; status = "机身服务已更新，正在重新读取配对和网络接口。"
        log("Rediscover services \(serviceRefreshCount); do not repeat issued pairing writes")
        armTimeout(seconds: 30, message: "机身服务重新读取超时。")
        peripheral.discoverServices(nil)
    }
    func retryNetworkRead() {
        guard let selected, stage == .networkReady || stage == .bluetoothReady else { return }
        readAttempts = 0
        if hasNetworkCharacteristics { readNetwork(selected) }
        else { serviceRefreshCount = 0; rediscoverServices(selected) }
    }
    private func readNetwork(_ peripheral: CBPeripheral) {
        guard selected === peripheral, peripheral.state == .connected else { return }
        guard hasNetworkCharacteristics else { finishWithoutNetwork("蓝牙链路已建立，当前没有可读取的网络信息。"); return }
        stage = .readingNetwork; pendingReads = [SonyBLEProtocol.wifiSSID]; values = [:]
        status = "正在读取相机网络信息；请确认机身已允许连接。"
        // CoreBluetooth cannot cancel one stalled ATT read independently. A
        // timeout closes the link before another read can be queued over it.
        if readAttempts == 0 { armTimeout(seconds: 120, message: "网络读取超时，已结束此蓝牙链路以清理未完成请求；这不代表系统配对记录失效。请重新连接。") }
        readAttempts += 1
        for key in pendingReads { if let characteristic = characteristics[key] { peripheral.readValue(for: characteristic) } }
    }
    private func valueUpdated(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, stage.inProgress || stage == .networkReady else { return }
        let key = SonyBLEProtocol.canonicalUUID(characteristic.uuid.uuidString)
        guard characteristics[key] === characteristic else { return }
        guard pendingReads.contains(key) else { return }
        if let ns = error as NSError? {
            log("Read \(key) error domain=\(ns.domain) code=\(ns.code)")
            // 0x9D is only treated as a possible camera-side approval gate.
            // Retry reads, not registration/writes, and stop after a bound.
            if ns.domain == CBATTErrorDomain, ns.code == 0x9d, readAttempts < 12 {
                pendingReads = []; status = "请在相机屏幕允许连接，正在等待机身确认…"
                readRetry?.cancel()
                readRetry = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                    guard let self, let selected = self.selected else { return }; self.readNetwork(selected)
                }
                return
            }
            if ns.domain == CBATTErrorDomain, ns.code == 0x9d {
                finishWithoutNetwork("机身尚未授权读取网络信息 [\(ns.domain), \(ns.code)]。请确认机身提示后重新读取。")
            } else if ns.domain == CBErrorDomain || (ns.domain == CBATTErrorDomain && [5, 8, 12, 15].contains(ns.code)) {
                fail(failure("网络信息读取未完成", error: ns))
            } else { finishWithoutNetwork(failure("网络信息读取未完成，保留蓝牙链路", error: ns)) }
            return
        }
        guard let value = characteristic.value else { finishWithoutNetwork("机身没有返回网络信息，蓝牙链路仍保留。"); return }
        log("Read \(key) completed; \(SonyBLEProtocol.networkFieldShape(value))")
        values[key] = value; pendingReads.remove(key)
        if key == SonyBLEProtocol.wifiSSID, let password = characteristics[SonyBLEProtocol.wifiPassword] {
            pendingReads = [SonyBLEProtocol.wifiPassword]
            peripheral.readValue(for: password)
            return
        }
        guard pendingReads.isEmpty else { return }
        guard let ssidData = values[SonyBLEProtocol.wifiSSID], let passwordData = values[SonyBLEProtocol.wifiPassword],
              let ssid = SonyBLEProtocol.decodeNetworkText(ssidData, maximumBytes: 32),
              let password = SonyBLEProtocol.decodeNetworkText(passwordData, maximumBytes: 64, allowEmpty: true) else {
            finishWithoutNetwork("蓝牙数据已返回，但网络字段格式尚不支持；请导出诊断。保留蓝牙链路，不将它误报为配对失败。"); return
        }
        networkSSID = ssid; networkPassword = password; stage = .networkReady
        deadline?.cancel(); readRetry?.cancel()
        status = "已读取网络信息，尚未建立相机会话。请在 iPhone 设置中加入相机 Wi-Fi，再返回继续。"
        log("Protected network reads completed; Wi-Fi and PTP session still separate")
    }

    // CoreBluetooth callbacks use the main queue. Forward onto the UI actor
    // explicitly; no fabricated pairing popup or private bonding API is used.
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let central = self.central, central.state != .poweredOn, self.stage.inProgress {
                self.fail("蓝牙当前不可用。请检查系统蓝牙开关和 A7C2 的蓝牙权限。")
            }
            self.startScanIfReady()
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])).map(\.uuidString)
        guard let advertisement = SonyBLEAdvertisement.parse(manufacturerData: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, serviceUUIDs: services) else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Sony 相机"
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? true
        let rssi = RSSI.intValue
        DispatchQueue.main.async { [weak self] in
            guard let self, self.started else { return }
            guard self.peripherals[peripheral.identifier] != nil || self.peripherals.count < 32 else { return }
            self.peripherals[peripheral.identifier] = peripheral
            let camera = BluetoothCamera(id: peripheral.identifier, name: String(name.prefix(80)), rssi: rssi, modelCode: advertisement.modelCode, pairingEnabled: advertisement.pairingEnabled, connectable: connectable, lastSeen: Date())
            if let index = self.cameras.firstIndex(where: { $0.id == camera.id }) { self.cameras[index] = camera }
            else { self.cameras.append(camera) }
            self.cameras.sort { $0.rssi > $1.rssi }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) { DispatchQueue.main.async { [weak self] in self?.connected(peripheral) } }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async { [weak self] in guard let self, self.selected === peripheral else { return }; self.fail(error.map { self.failure("蓝牙连接失败", error: $0) } ?? "蓝牙连接失败：设备不可达") }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async { [weak self] in guard let self, self.selected === peripheral else { return }; self.fail(error.map { self.failure("蓝牙连接已断开", error: $0) } ?? "机身结束了蓝牙连接，未返回错误码。") }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) { DispatchQueue.main.async { [weak self] in self?.servicesDiscovered(peripheral, error: error) } }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) { DispatchQueue.main.async { [weak self] in self?.characteristicsDiscovered(peripheral, service: service, error: error) } }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) { DispatchQueue.main.async { [weak self] in self?.writeFinished(peripheral, characteristic: characteristic, error: error) } }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) { DispatchQueue.main.async { [weak self] in self?.valueUpdated(peripheral, characteristic: characteristic, error: error) } }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        DispatchQueue.main.async { [weak self] in self?.notificationFinished(peripheral, characteristic: characteristic, error: error) }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        let affected = invalidatedServices.contains { [SonyBLEProtocol.controlService, SonyBLEProtocol.pairingService].contains($0.uuid.uuidString.uppercased()) }
        guard affected else { return }
        DispatchQueue.main.async { [weak self] in self?.rediscoverServices(peripheral) }
    }
}
