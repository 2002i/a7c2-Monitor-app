import XCTest
@testable import A7C2Core

final class HandshakeTests: XCTestCase {
    func testActualA7CIIDiscoverySchedulesPairingWritesWithoutCC01() {
        // Literal UUIDs from the user's 2026-11-07 diagnostic, NOT constants
        // from the implementation: catches mismatches in the wire identifiers.
        let actual = [
            SonyBLECharacteristic(uuid: "CC02", writable: true),
            SonyBLECharacteristic(uuid: "CC03", notifiable: true),
            SonyBLECharacteristic(uuid: "CC06"),
            SonyBLECharacteristic(uuid: "CC07"),
            SonyBLECharacteristic(uuid: "CC08", writable: true),
            SonyBLECharacteristic(uuid: "EE01", writable: true),
            SonyBLECharacteristic(uuid: "EE02", writable: true),
            SonyBLECharacteristic(uuid: "EE03", notifiable: true)
        ]
        var flow = SonyBLEHandshake(characteristics: actual)
        XCTAssertEqual(flow.operations, [.write("EE01", Data([6, 8, 1, 0, 0, 0])), .write("CC08", Data([1]))])
        XCTAssertEqual(flow.acknowledge(uuid: "EE01", isNotification: false), .advanced)
        XCTAssertEqual(flow.pending, .write("CC08", Data([1])))
        XCTAssertEqual(flow.acknowledge(uuid: "CC08", isNotification: false), .advanced)
        XCTAssertTrue(flow.complete)
        XCTAssertEqual(SonyBLEProtocol.wifiSSID, "CC06")
        XCTAssertEqual(SonyBLEProtocol.wifiPassword, "CC07")
    }
    func testShortAndBluetoothBaseUUIDsReferToSameCharacteristic() {
        var flow = SonyBLEHandshake(characteristics: [
            SonyBLECharacteristic(uuid: "0000ee01-0000-1000-8000-00805f9b34fb", writable: true),
            SonyBLECharacteristic(uuid: "0000cc08-0000-1000-8000-00805f9b34fb", writable: true)
        ])
        XCTAssertEqual(flow.pending?.uuid, "EE01")
        XCTAssertEqual(flow.acknowledge(uuid: "0000ee01-0000-1000-8000-00805f9b34fb", isNotification: false), .advanced)
        XCTAssertEqual(flow.pending?.uuid, "CC08")
        let vendorService = "8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF"
        XCTAssertEqual(SonyBLEProtocol.canonicalUUID(vendorService), vendorService)
        let wrongCharacteristic = "8008CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF"
        XCTAssertEqual(SonyBLEProtocol.canonicalUUID(wrongCharacteristic), wrongCharacteristic)
        XCTAssertTrue(SonyBLEHandshake(characteristics: [SonyBLECharacteristic(uuid: wrongCharacteristic, writable: true)]).operations.isEmpty)
    }
    private let profile = [
        SonyBLECharacteristic(uuid: SonyBLEProtocol.controlNotify, notifiable: true),
        SonyBLECharacteristic(uuid: SonyBLEProtocol.registration, writable: true),
        SonyBLECharacteristic(uuid: SonyBLEProtocol.secureAccess, writable: true)
    ]
    func testPairingDoesNotRequireWiFiFieldsAndWaitsForEachResponse() {
        var flow = SonyBLEHandshake(characteristics: profile)
        XCTAssertEqual(flow.pending, .subscribe(SonyBLEProtocol.controlNotify))
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.registration, isNotification: false), .ignored)
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.controlNotify, isNotification: true), .advanced)
        XCTAssertEqual(flow.pending, .write(SonyBLEProtocol.registration, SonyBLEProtocol.registrationRequest))
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.registration, isNotification: false), .advanced)
        XCTAssertEqual(flow.pending, .write(SonyBLEProtocol.secureAccess, SonyBLEProtocol.secureAccessRequest))
        XCTAssertFalse(flow.complete)
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.secureAccess, isNotification: false), .advanced)
        XCTAssertTrue(flow.complete)
    }
    func testAuthenticationFailureDoesNotAdvanceOrSendFurtherCommands() {
        var flow = SonyBLEHandshake(characteristics: profile)
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.controlNotify, isNotification: true, errorDomain: "CBATTErrorDomain", errorCode: 5), .rejected)
        XCTAssertEqual(flow.pending, .subscribe(SonyBLEProtocol.controlNotify))
        XCTAssertFalse(flow.complete)
    }
    func testRegistrationPendingOnlyAppliesToExpectedVendorWrite() {
        var flow = SonyBLEHandshake(characteristics: profile)
        _ = flow.acknowledge(uuid: SonyBLEProtocol.controlNotify, isNotification: true)
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.registration, isNotification: false, errorDomain: "CBATTErrorDomain", errorCode: 0x90), .advanced)
        XCTAssertEqual(flow.acknowledge(uuid: SonyBLEProtocol.secureAccess, isNotification: false, errorDomain: "CBATTErrorDomain", errorCode: 0x90), .rejected)
    }
    func testServiceRediscoveryDoesNotRepeatCompletedRegistration() {
        let flow = SonyBLEHandshake(characteristics: profile, completedWrites: [SonyBLEProtocol.registration, SonyBLEProtocol.secureAccess])
        XCTAssertEqual(flow.operations, [.subscribe(SonyBLEProtocol.controlNotify)])
    }
    func testOnlyActualRemovedPairingErrorSuggestsRemovingBond() {
        let reset = BLEFailureDescription.describe(operation: "连接", domain: "CBErrorDomain", code: 14, detail: "removed")
        XCTAssertTrue(reset.contains("配对信息不一致"))
        let generic = BLEFailureDescription.describe(operation: "读取", domain: "CBATTErrorDomain", code: 14, detail: "other failure")
        XCTAssertFalse(generic.contains("忽略该相机"))
        XCTAssertTrue(generic.contains("CBATTErrorDomain, 14"))
    }
}
