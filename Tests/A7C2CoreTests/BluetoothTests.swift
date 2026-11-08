import XCTest
@testable import A7C2Core

final class BluetoothTests: XCTestCase {
    func testCustomNamedU1CameraIsIdentifiedByManufacturerData() {
        // No name enters the parser: "lido" must work just like a default name.
        let data = Data([0x2d, 0x01, 0x03, 0x00, 0x64, 0x00, 0x55, 0x31, 0x22, 0xef, 0])
        let result = SonyBLEAdvertisement.parse(manufacturerData: data, serviceUUIDs: [])
        XCTAssertEqual(result?.modelCode, "U1")
        XCTAssertEqual(result?.pairingEnabled, true)
    }
    func testClosedPairingIsDistinguishedFromUnknownState() {
        let bytes = Data([0x2d, 0x01, 0x03, 0, 0x64, 0, 0x45, 0x31, 0x22, 0xaf, 0])
        XCTAssertEqual(SonyBLEAdvertisement.parse(manufacturerData: bytes, serviceUUIDs: [])?.pairingEnabled, false)
        let minimal = Data(bytes.prefix(8))
        XCTAssertNil(SonyBLEAdvertisement.parse(manufacturerData: minimal, serviceUUIDs: [])?.pairingEnabled)
    }
    func testSonyAudioAndTruncatedAdvertisementsAreNotCameras() {
        XCTAssertNil(SonyBLEAdvertisement.parse(manufacturerData: Data([0x2d, 0x01, 1, 0, 0, 0, 0, 0]), serviceUUIDs: []))
        XCTAssertNil(SonyBLEAdvertisement.parse(manufacturerData: Data([0x2d, 0x01, 3]), serviceUUIDs: []))
        XCTAssertNil(SonyBLEAdvertisement.parse(manufacturerData: nil, serviceUUIDs: ["180F"]))
        XCTAssertNotNil(SonyBLEAdvertisement.parse(manufacturerData: nil, serviceUUIDs: [SonyBLEProtocol.controlService.lowercased()]))
    }
    func testNetworkTextDoesNotSilentlyGuessBinaryLayouts() {
        XCTAssertEqual(SonyBLEProtocol.decodeNetworkText(Data("DIRECT-lido\0".utf8), maximumBytes: 32), "DIRECT-lido")
        XCTAssertEqual(SonyBLEProtocol.decodeNetworkText(Data(), maximumBytes: 64, allowEmpty: true), "")
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0x03, 0x41, 0x42, 0x43]), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data("bad\nname".utf8), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data(repeating: 65, count: 33), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0xff]), maximumBytes: 32))
    }
    func testNetworkShapeNeverExportsPasswordCharacters() {
        let shape = SonyBLEProtocol.networkFieldShape(Data("SECRET123".utf8))
        XCTAssertEqual(shape, "bytes=9; prefix=[redacted,redacted,redacted]; trailingZeros=0")
        XCTAssertEqual(SonyBLEProtocol.networkFieldShape(Data([1, 0, 8]) + Data("SECRET12".utf8)), "bytes=11; prefix=[01,00,08]; trailingZeros=0")
    }
    func testA7CIINetworkEnvelopeMatchesObservedLengths() {
        // The envelopes and lengths are from the live device; payloads are
        // synthetic so the regression fixture contains no user credentials.
        let ssid = Data([0x12, 0, 0]) + Data("DIRECT-test:lido".utf8)
        let password = Data([0x0a, 0, 0]) + Data("TEST1234".utf8)
        XCTAssertEqual(ssid.count, 19); XCTAssertEqual(password.count, 11)
        XCTAssertEqual(SonyBLEProtocol.decodeNetworkText(ssid, maximumBytes: 32), "DIRECT-test:lido")
        XCTAssertEqual(SonyBLEProtocol.decodeNetworkText(password, maximumBytes: 64), "TEST1234")
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0x11, 0, 0]) + ssid.dropFirst(3), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0x12, 1, 0]) + ssid.dropFirst(3), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0x12, 0, 1]) + ssid.dropFirst(3), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0x12, 0]), maximumBytes: 32))
        XCTAssertNil(SonyBLEProtocol.decodeNetworkText(Data([0x23, 0, 0]) + Data(repeating: 65, count: 33), maximumBytes: 32))
        XCTAssertEqual(SonyBLEProtocol.decodeNetworkText(Data([0x22, 0, 0]) + Data(repeating: 65, count: 32), maximumBytes: 32)?.count, 32)
        XCTAssertEqual(SonyBLEProtocol.decodeNetworkText(Data([2, 0, 0]), maximumBytes: 64, allowEmpty: true), "")
    }
}
