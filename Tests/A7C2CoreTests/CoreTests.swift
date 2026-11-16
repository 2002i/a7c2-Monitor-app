import XCTest
@testable import A7C2Core

final class CoreTests: XCTestCase {
    func testOriginalCaptureDateAcceptsPTPAndISOTimeWithoutLosingZone() throws {
        func metadata(_ date: String) throws -> CameraOriginalMetadata {
            let object: [String: Any] = ["name": "DSC00001.ARW", "format": 0, "size": 120, "created": date]
            return try JSONDecoder().decode(CameraOriginalMetadata.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let expected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-09T13:30:45Z"))
        for text in ["20261109T133045Z", "20261109T213045+0800", "2026-11-09T13:30:45Z"] {
            XCTAssertEqual(try XCTUnwrap(metadata(text).creationDate), expected)
        }
        for text in ["20261109T213045.125+0800", "2026-11-09T13:30:45.125Z"] {
            XCTAssertEqual(try XCTUnwrap(metadata(text).creationDate).timeIntervalSince(expected), 0.125, accuracy: 0.001)
        }
        let local = try XCTUnwrap(metadata("20261109T213045").creationDate)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        XCTAssertEqual(calendar.component(.hour, from: local), 21)
        XCTAssertEqual(calendar.component(.day, from: local), 9)
        XCTAssertNil(try metadata("invalid").creationDate)
        XCTAssertNil(try metadata("").creationDate)
    }

    func testCameraOriginalClassificationSupportsLargeVideoAndRAW() throws {
        func file(_ name: String, size: UInt64) throws -> CameraMediaFile {
            let object: [String: Any] = ["key": "1-1", "name": name, "size": size, "format": 0, "created": ""]
            return try JSONDecoder().decode(CameraMediaFile.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let movie = try file("A:/PRIVATE/CLIP/C0001.MP4", size: 5 * 1024 * 1024 * 1024)
        XCTAssertTrue(movie.isVideo); XCTAssertTrue(movie.downloadable)
        XCTAssertEqual(movie.filename, "C0001.MP4")
        let raw = try file("A:\\DCIM\\100MSDCF\\DSC00001.ARW", size: 120 * 1024 * 1024)
        XCTAssertTrue(raw.isRAW); XCTAssertTrue(raw.isPhoto); XCTAssertTrue(raw.downloadable)
        XCTAssertEqual(raw.filename, "DSC00001.ARW")
        XCTAssertFalse(try file("EMPTY.MP4", size: 0).downloadable)
        XCTAssertFalse(try file("META.XML", size: 100).downloadable)
    }

    func testMachinePresetRoundTripAndDuplicatePropertyRejection() throws {
        var preset = ShootingPreset.defaults[0]
        preset.version = 2; preset.cameraModel = "ILCE-7CM2"
        preset.remoteValues = [.init(code: 0x5007, value: 560), .init(code: 0xD21E, value: 400)]
        XCTAssertEqual(try ShootingPreset.decode(JSONEncoder().encode(preset)), preset)
        preset.remoteValues?.append(.init(code: 0x5007, value: 800))
        XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(preset)))
    }
    func testRemotePropertyLabels() throws {
        let json = "{\"code\":53773,\"name\":\"Shutter\",\"group\":\"Exposure\",\"current\":65786,\"writable\":true,\"values\":[65786]}"
        let property = try JSONDecoder().decode(RemoteProperty.self, from: Data(json.utf8))
        XCTAssertEqual(property.label(property.current), "1/250")
    }
    func testPresetRoundTripAndUnsupportedVersions() throws {
        let original = ShootingPreset.defaults[0]
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try ShootingPreset.decode(data), original)
        var incompatible = original
        incompatible.version = 2
        XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(incompatible)))
        incompatible = original
        incompatible.settings.aperture = "F0.7"
        XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(incompatible)))
    }

    func testPresetRejectsEmptyNameAndOversizedFile() throws {
        let empty = ShootingPreset(name: "  ", category: "CUSTOM", settings: .init())
        XCTAssertThrowsError(try ShootingPreset.decode(JSONEncoder().encode(empty)))
        XCTAssertThrowsError(try ShootingPreset.decode(Data(repeating: 32, count: 1_048_577)))
    }

    private let identity = """
    # Identity, red changes fastest
    TITLE "Identity"
    LUT_3D_SIZE 2
    DOMAIN_MIN 0 0 0
    DOMAIN_MAX 1 1 1
    0 0 0
    1 0 0
    0 1 0
    1 1 0
    0 0 1
    1 0 1
    0 1 1
    1 1 1
    """
    func testCubeOrderingAndAlpha() throws {
        let lut = try CubeLUT(text: identity)
        XCTAssertEqual(lut.title, "Identity")
        XCTAssertEqual(lut.dimension, 2)
        XCTAssertEqual(lut.rgba.count, 32)
        XCTAssertEqual(Array(lut.rgba[4..<8]), [1, 0, 0, 1])
        XCTAssertEqual(Array(lut.rgba[16..<20]), [0, 0, 1, 1])
        XCTAssertEqual(lut.data.count, 128)
    }
    func testCubeRejectsCorruptionAndUnsupportedDomains() {
        XCTAssertThrowsError(try CubeLUT(text: identity + "\n0 0 0"))
        XCTAssertThrowsError(try CubeLUT(text: identity.replacingOccurrences(of: "1 1 1\n", with: "nan 1 1\n")))
        XCTAssertThrowsError(try CubeLUT(text: identity.replacingOccurrences(of: "DOMAIN_MIN 0 0 0", with: "DOMAIN_MIN -1 0 0")))
        XCTAssertThrowsError(try CubeLUT(text: "LUT_3D_SIZE 65"))
        XCTAssertThrowsError(try CubeLUT(text: "LUT_3D_SIZE 2\n0 0 0"))
        XCTAssertThrowsError(try CubeLUT(text: "LUT_1D_SIZE 2\n0 0 0"))
        XCTAssertThrowsError(try CubeLUT(text: identity + "\nLUT_3D_SIZE 2"))
    }
}
