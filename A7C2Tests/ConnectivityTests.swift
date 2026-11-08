import XCTest
@testable import A7C2

@MainActor final class ConnectivityTests: XCTestCase {
    func testMissingSSDPStillOffersReachableAddressWithoutClaimingCameraIdentity() async {
        let discovery = CameraDiscovery(discover: { _ in [] }, probe: { _, port in port == 22 })
        discovery.updateNetwork(available: true, gateways: ["192.0.2.1"])
        await discovery.searchAutomatically()
        XCTAssertEqual(discovery.wifiDevices.count, 1)
        XCTAssertEqual(discovery.wifiDevices.first?.host, "192.0.2.1")
        XCTAssertEqual(discovery.wifiDevices.first?.openPorts, [22])
        XCTAssertEqual(discovery.wifiDevices.first?.identifiedAsSony, false)
        let flow = CameraAutoConnector(probe: { _, _ in true })
        flow.beginBluetooth(name: "lido")
        XCTAssertNil(flow.matchingCamera(in: [DiscoveredCamera(host: "192.0.2.1", name: "lido", identifiedAsSony: false)]))
    }
    func testStaleDiscoveryCannotRepopulateAfterNetworkChanges() async {
        var reply: CheckedContinuation<[DiscoveredCamera], Error>?
        let discovery = CameraDiscovery(discover: { _ in try await withCheckedThrowingContinuation { reply = $0 } }, probe: { _, _ in XCTFail("Must discard stale result before probing"); return true })
        discovery.updateNetwork(available: true, gateways: ["192.0.2.1"])
        let search = Task { await discovery.searchAutomatically() }
        for _ in 0..<200 { if reply != nil { break }; try? await Task.sleep(nanoseconds: 1_000_000) }
        guard let pending = reply else { search.cancel(); XCTFail("No discovery request"); return }
        // A new AP can reuse the same gateway address; a string-key comparison
        // alone must not admit the response from the previous network.
        discovery.updateNetwork(available: true, gateways: ["192.0.2.1"])
        pending.resume(returning: [DiscoveredCamera(host: "192.0.2.1", name: "old camera")])
        await search.value
        XCTAssertTrue(discovery.wifiDevices.isEmpty)
    }
    func testNoWiFiDoesNotStartAutomaticNetworkRequests() async {
        let discovery = CameraDiscovery(discover: { _ in XCTFail("No Wi-Fi"); return [] }, probe: { _, _ in XCTFail("No Wi-Fi"); return false })
        discovery.updateNetwork(available: false, gateways: [])
        await discovery.searchAutomatically(rememberedHost: "192.0.2.1")
        XCTAssertFalse(discovery.wifiAvailable)
        XCTAssertTrue(discovery.wifiDevices.isEmpty)
    }
    func testNetworkChangeInvalidatesPendingAuthentication() async {
        let flow = CameraAutoConnector(probe: { _, _ in true })
        flow.select(DiscoveredCamera(host: "192.0.2.1", name: "lido"), credentials: nil) { _, _ in XCTFail("No credentials"); return nil }
        for _ in 0..<200 { if flow.phase == .needsAuthentication { break }; try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(flow.phase, .needsAuthentication)
        flow.networkChanged()
        XCTAssertEqual(flow.phase, .failed)
        XCTAssertNil(flow.selectedHost)
        flow.authenticate(CameraCredentials(user: "test", password: "test", fingerprint: "test")) { _, _ in XCTFail("Old authentication must not continue"); return nil }
        XCTAssertEqual(flow.phase, .failed)
    }
    func testProbeCancellationAndInvalidPortDoNotWaitForTimeout() async {
        do { _ = try await NetworkProbe().check(host: "192.0.2.1", port: 0); XCTFail("Port zero") }
        catch { XCTAssertTrue(error is ProbeError) }
        let task = Task { try await NetworkProbe().check(host: "192.0.2.1") }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled probe") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}
