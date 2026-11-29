import XCTest
@testable import A7C2Core

final class SonyMonitorWireTests: XCTestCase {
    func testUSBTransactionAndJPEGOffset() throws {
        XCTAssertEqual(Array(SonyMonitorWire.command(0x1009, transaction: 1, params: [0xffffc002])),
                       [16,0,0,0,1,0,9,16,1,0,0,0,2,192,255,255])
        let jpeg = Data([255,216,255,224,11,255,217])
        XCTAssertEqual(try SonyMonitorWire.previewJPEG(Data([8,0,0,0,255,216,255,0]) + jpeg), jpeg)
        XCTAssertThrowsError(try SonyMonitorWire.previewJPEG(Data([255,216,255])))
    }
    func testDescriptorsIncludingOptionalSecondListAndTruncation() throws {
        var payload = Data([2,0,0,0,0,0,0,0])
        payload.append(contentsOf: [7,80,4,0,1,1, 144,1, 48,2, 2, 2,0, 144,1,48,2, 1,0, 48,2])
        payload.append(contentsOf: [16,80,3,0,0,1, 0,0, 24,252, 0])
        let fields = try SonyMonitorWire.properties(payload, directWrites: true)
        XCTAssertEqual(fields.map(\.property.current), [560, -1000])
        XCTAssertEqual(fields[0].property.values, [560])
        XCTAssertTrue(fields[0].property.writable)
        XCTAssertFalse(try SonyMonitorWire.properties(payload, directWrites: false)[0].property.writable)
        XCTAssertThrowsError(try SonyMonitorWire.properties(Data(payload.dropLast(2)), directWrites: true))
    }
    func testReportedA6700PropertiesAndChoices() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appendingPathComponent("ProtocolBridge/ThirdParty/alpha2go/ptpip/testdata/a6700-9209.bin")
        let fields = try SonyMonitorWire.properties(Data(contentsOf: fixture), directWrites: true).map(\.property)
        let focus = try XCTUnwrap(fields.first { $0.code == 0x500a })
        XCTAssertEqual(focus.label(focus.current), "AF-C 连续")
        XCTAssertTrue(focus.writable)
        XCTAssertTrue(focus.values.contains(0x8004))
        let temperature = try XCTUnwrap(fields.first { $0.code == 0xd20f })
        XCTAssertEqual(temperature.values, Array(stride(from: 2500, through: 9900, by: 100)).map(Int64.init))
    }

    func testOriginalInfoAndAdvertisedShutterControls() throws {
        let ext = Data([44,1, 1,0,0,0, 21,210, 2,0,0,0, 193,210,194,210])
        XCTAssertTrue(try SonyMonitorWire.extendedCodes(ext).contains(0xd2c2))
        XCTAssertThrowsError(try SonyMonitorWire.extendedCodes(ext.dropLast()))
        func string(_ text: String) -> Data {
            Data([UInt8(text.utf16.count + 1)]) + text.data(using: .utf16LittleEndian)! + Data([0,0])
        }
        var fixed = Data(repeating: 0, count: 52)
        fixed[4] = 0x10; fixed[5] = 0xb1
        fixed[8] = 0x34; fixed[9] = 0x12
        let payload = fixed + string("DSC00019.ARW") + string("20261129T140501")
        let info = try SonyMonitorWire.originalInfo(payload)
        XCTAssertEqual(info.filename, "DSC00019.ARW")
        XCTAssertEqual(info.size, 0x1234)
        XCTAssertNotNil(info.creationDate)
        XCTAssertThrowsError(try SonyMonitorWire.originalInfo(payload.dropLast()))
        XCTAssertThrowsError(try SonyMonitorWire.originalInfo(fixed + string("../wrong.ARW")))
    }
    func testSmartRemoteFragmentationPaddingAndMetadata() throws {
        func packet(_ kind: UInt8, _ body: [UInt8]) -> Data {
            var bytes = [UInt8](repeating: 0, count: 136)
            bytes[0] = 255; bytes[1] = kind
            bytes.replaceSubrange(8..<12, with: [0x24,0x35,0x68,0x79])
            bytes[14] = UInt8(body.count); bytes[15] = 2
            return Data(bytes + body + [0,0])
        }
        let bytes = packet(2, [7]) + packet(1, [0xff,0xd8,0xff,0xd9])
        for boundary in 0..<bytes.count {
            var reader = SmartRemotePackets()
            XCTAssertNil(try reader.append(bytes.prefix(boundary)))
            XCTAssertEqual(try reader.append(bytes.suffix(from: boundary)), Data([0xff,0xd8,0xff,0xd9]))
        }
        var bad = SmartRemotePackets()
        XCTAssertThrowsError(try bad.append(Data(repeating: 9, count: 136)))
    }
}
