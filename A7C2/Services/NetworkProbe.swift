import Foundation
import Network

/// Diagnostic only. Does not imply pairing, authentication or camera support.
final class NetworkProbe {
    private let queue = DispatchQueue(label: "A7C2.NetworkProbe")
    func check(host: String, port: UInt16 = 15740) async throws -> String {
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard port > 0, !address.isEmpty, address.count <= 253,
              !address.contains(where: { $0.isWhitespace }), !address.contains("/"), !address.contains(":") else {
            throw ProbeError.invalidHost
        }
        let attempt = ProbeAttempt(address: address, port: port, queue: queue)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { attempt.start($0) }
        }, onCancel: { attempt.cancel() })
    }
}

/// All mutable state is confined to `queue`; callbacks and timeout share that queue.
private final class ProbeAttempt: @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue
    let port: UInt16
    private var continuation: CheckedContinuation<String, Error>?
    private var cancelled = false
    init(address: String, port: UInt16, queue: DispatchQueue) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        self.queue = queue; self.port = port
    }
    func start(_ pending: CheckedContinuation<String, Error>) {
        queue.async { [self] in
            continuation = pending
            guard !cancelled else { finish(.failure(CancellationError())); return }
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready: finish(.success("端口 \(port) 可达。仅完成网络检测，请使用“认证并连接相机”建立会话。"))
                case .failed(let error): finish(.failure(error))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { [self] in finish(.failure(ProbeError.timeout)) }
        }
    }
    func cancel() {
        queue.async { [self] in cancelled = true; finish(.failure(CancellationError())) }
    }
    private func finish(_ result: Result<String, Error>) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let pending = continuation else { return }
        continuation = nil; connection.stateUpdateHandler = nil; connection.cancel()
        pending.resume(with: result)
    }
}

enum ProbeError: LocalizedError {
    case invalidHost, timeout
    var errorDescription: String? {
        switch self {
        case .invalidHost: return "请输入相机的 IPv4 地址或主机名，不含协议与端口。"
        case .timeout: return "网络检测超时。请检查 Wi-Fi、相机 IP、本地网络权限以及 PC 遥控设置。"
        }
    }
}
