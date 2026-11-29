import XCTest
@testable import A7C2Core

final class ParameterCoverageTests: XCTestCase {
    func testRemoteExposureAndTransferValuesHaveCorrectDisplayUnits() {
        let cases: [(Int, Int64, String)] = [
            (0xD20D, 0, "BULB"),
            (0xD20D, (1 << 16) | 4000, "1/4000"),
            (0xD20D, (5 << 16) | 1, "5s"),
            (0xD20D, (3 << 16) | 2, "1.5s"),
            (0xD21E, 0xFFFFFF, "AUTO"),
            (0xD21E, 0x01000190, "400"),
            (0x500F, 0xFFFF, "AUTO"),
            (0x500F, 12800, "12800"),
            (0x5010, -3000, "-3.0 EV"),
            (0x5010, 0, "+0.0 EV"),
            (0x5010, 700, "+0.7 EV"),
            (0xD20F, 5600, "5600K"),
            (0x5005, 2, "自动"),
            (0x5005, 4, "日光"),
            (0x5005, 6, "钨丝灯"),
            (0x5005, 0x8012, "色温"),
            (0x5005, 0x8010, "阴天"),
            (0x5005, 0x8011, "阴影"),
            (0x5005, 0x9000, "0x9000"),
            (0xD222, 1, "手机"),
            (0xD222, 16, "相机存储卡"),
            (0xD222, 17, "相机与手机"),
            (0xD268, 1, "原尺寸"),
            (0xD268, 2, "小尺寸")
        ]
        for (code, value, expected) in cases {
            let property = RemoteProperty(code: code, name: "Fixture", group: "Exposure", current: value, writable: false, values: [])
            XCTAssertEqual(property.label(value), expected, String(format: "0x%04X, %lld", code, value))
        }
    }

    func testPresetValidationRejectsEachInvalidExposureField() throws {
        let invalid: [(WritableKeyPath<CameraSettings, String>, String)] = [
            (\.shutter, "1/0"), (\.aperture, "F0"), (\.iso, "-1"),
            (\.compensation, "+99.0"), (\.whiteBalance, "99999K")
        ]
        for (key, value) in invalid {
            var preset = ShootingPreset.defaults[0]
            preset.settings[keyPath: key] = value
            XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(preset))) { error in
                guard case PresetError.invalidSettings = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testMachinePresetBoundsRejectUnboundedOrInvalidPropertySets() throws {
        var preset = ShootingPreset.defaults[0]
        preset.version = 2
        preset.cameraModel = "ILCE-7CM2"
        preset.remoteValues = (0..<100).map { .init(code: 0x5000 + $0, value: Int64($0)) }
        let valid = try ShootingPreset.decode(JSONEncoder().encode(preset))
        XCTAssertEqual(valid.remoteValues?.count, 100)
        preset.remoteValues?.append(.init(code: 0x5100, value: 0))
        XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(preset)))
        for code in [-1, 0x4FFF, 0x10000] {
            preset.remoteValues = [.init(code: code, value: 0)]
            XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(preset)))
        }
        preset.remoteValues = [.init(code: 0x5007, value: 560)]
        preset.cameraModel = String(repeating: "x", count: 81)
        XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(preset)))
    }

    func testLUTKeepsFiniteExtendedOutputAndRejectsInfiniteValues() throws {
        // Output values can extend beyond the input domain; preserving them
        // matters for highlight transforms. Infinite values cannot be rendered.
        let colors = ["-0.1 0 0", "1.2 0 0", "0 1 0", "1 1 0", "0 0 1", "1 0 1", "0 1 1", "1 1 1"]
        let text = "LUT_3D_SIZE 2\n" + colors.joined(separator: "\n")
        let lut = try CubeLUT(text: text, fallbackName: "Extended output")
        XCTAssertEqual(lut.title, "Extended output")
        XCTAssertEqual(lut.rgba[0], -0.1, accuracy: 0.0001)
        XCTAssertEqual(lut.rgba[4], 1.2, accuracy: 0.0001)
        XCTAssertThrowsError(try CubeLUT(text: text.replacingOccurrences(of: "1.2", with: "inf")))
        XCTAssertThrowsError(try CubeLUT(text: text.replacingOccurrences(of: "-0.1", with: "-inf")))
    }
}
