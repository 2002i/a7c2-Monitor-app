import XCTest
@testable import A7C2

@MainActor final class AutoConnectionTests: XCTestCase {
    private let camera = DiscoveredCamera(host: "192.0.2.1", name: "lido")
    private let credentials = CameraCredentials(user: "camera", password: "test-only", fingerprint: "SHA256:test-only")
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("State did not settle", file: file, line: line)
    }
    func testOnlyUniqueSelectedNameCanContinueAutomatically() {
        let flow = CameraAutoConnector(probe: { _, _ in false })
        XCTAssertNil(flow.matchingCamera(in: [camera]))
        flow.beginBluetooth(name: "lido")
        XCTAssertEqual(flow.matchingCamera(in: [camera]), camera)
        XCTAssertNil(flow.matchingCamera(in: [DiscoveredCamera(host: "192.0.2.2", name: "other")]))
        XCTAssertNil(flow.matchingCamera(in: [camera, DiscoveredCamera(host: "192.0.2.2", name: "lido")]))
        flow.cancel()
        XCTAssertNil(flow.matchingCamera(in: [camera]))
    }
    func testRememberedCameraReconnectsWithoutSSDPButNotArbitrarySSHHost() {
        let direct = DiscoveredCamera(host: "192.0.2.1", name: "待确认设备", identifiedAsSony: false, openPorts: [15740])
        XCTAssertEqual(CameraAutoConnector.reconnectCandidate(in: [direct], lastConnectedHost: direct.host), direct)
        XCTAssertNil(CameraAutoConnector.reconnectCandidate(in: [direct], lastConnectedHost: ""))
        XCTAssertNil(CameraAutoConnector.reconnectCandidate(in: [direct], lastConnectedHost: "192.0.2.2"))
        let ssh = DiscoveredCamera(host: direct.host, name: "server", identifiedAsSony: false, openPorts: [22])
        XCTAssertNil(CameraAutoConnector.reconnectCandidate(in: [ssh], lastConnectedHost: direct.host))
        XCTAssertNil(CameraAutoConnector.reconnectCandidate(in: [direct, direct], lastConnectedHost: direct.host))
    }
    func testSSHWaitsForCredentialsThenConnectsOnce() async {
        var ports: [UInt16] = []; var connections = 0
        let flow = CameraAutoConnector(probe: { _, port in ports.append(port); return true })
        flow.select(camera, credentials: nil) { _, _ in XCTFail("Must await authentication"); return nil }
        await waitUntil { flow.phase == .needsAuthentication }
        XCTAssertEqual(ports, [22])
        flow.authenticate(credentials) { host, auth in
            connections += 1; XCTAssertEqual(host, self.camera.host); XCTAssertEqual(auth, self.credentials); return nil
        }
        flow.authenticate(credentials) { _, _ in XCTFail("Duplicate authentication"); return nil }
        await waitUntil { flow.phase == .connected }
        XCTAssertEqual(connections, 1)
    }
    func testDirectConnectionOnlyAfterSSHUnavailable() async {
        var ports: [UInt16] = []; var connections = 0
        let flow = CameraAutoConnector(probe: { _, port in ports.append(port); return port == 15740 })
        flow.select(camera, credentials: nil) { _, auth in connections += 1; XCTAssertNil(auth); return nil }
        await waitUntil { flow.phase == .connected }
        XCTAssertEqual(ports, [22, 15740]); XCTAssertEqual(connections, 1)
    }
    func testSavedFingerprintNeverDowngradesAfterProbeOrAuthenticationFailure() async {
        var ports: [UInt16] = []; var connections = 0
        let flow = CameraAutoConnector(probe: { _, port in ports.append(port); return false })
        flow.select(camera, credentials: credentials) { _, auth in
            connections += 1; XCTAssertNotNil(auth); return "fingerprint mismatch"
        }
        await waitUntil { flow.phase == .failed }
        XCTAssertEqual(ports, [22]); XCTAssertEqual(connections, 1)
        XCTAssertEqual(flow.status, "fingerprint mismatch")
    }
    func testCancelIgnoresLateProbeResult() async {
        var pending: CheckedContinuation<Bool, Never>?
        let flow = CameraAutoConnector(probe: { _, _ in await withCheckedContinuation { pending = $0 } })
        flow.select(camera, credentials: credentials) { _, _ in XCTFail("Cancelled probe must not connect"); return nil }
        await waitUntil { pending != nil }
        flow.cancel(); pending?.resume(returning: true)
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(flow.phase, .idle); XCTAssertNil(flow.selectedHost)
    }
    func testCancelIgnoresLateSessionResult() async {
        var pending: CheckedContinuation<String?, Never>?
        let flow = CameraAutoConnector(probe: { _, _ in true })
        flow.select(camera, credentials: credentials) { _, _ in await withCheckedContinuation { pending = $0 } }
        await waitUntil { pending != nil }
        flow.cancel(); pending?.resume(returning: nil)
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(flow.phase, .idle)
    }
    func testNoReachableServiceDoesNotAttemptSession() async {
        let flow = CameraAutoConnector(probe: { _, _ in false })
        flow.select(camera, credentials: nil) { _, _ in XCTFail("No service"); return nil }
        await waitUntil { flow.phase == .failed }
    }
    func testSavedCredentialsCanBeUpdatedAndRemovedWithoutAffectingOtherCameras() throws {
        let first = "test-" + UUID().uuidString
        let second = "test-" + UUID().uuidString
        defer { try? CameraCredentialStore.remove(host: first); try? CameraCredentialStore.remove(host: second) }
        try CameraCredentialStore.save(credentials, host: first)
        try CameraCredentialStore.save(credentials, host: second)
        let updated = CameraCredentials(user: "updated", password: "test-replacement", fingerprint: "SHA256:replacement")
        try CameraCredentialStore.save(updated, host: first)
        XCTAssertEqual(CameraCredentialStore.load(host: first), updated)
        XCTAssertEqual(CameraCredentialStore.load(host: second), credentials)
        try CameraCredentialStore.remove(host: first)
        XCTAssertNil(CameraCredentialStore.load(host: first))
        XCTAssertEqual(CameraCredentialStore.load(host: second), credentials)
    }
}
