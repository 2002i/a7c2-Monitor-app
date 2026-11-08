import XCTest
@testable import A7C2Core

final class LensParameterTests: XCTestCase {
    func testVariableApertureUsesCurrentCameraChoicesAfterZoom() {
        let wide = RemoteProperty(code: 0x5007, name: "Aperture", group: "Exposure", current: 280, writable: true, values: [280, 400, 560, 800, 1600])
        var tele = wide
        tele.current = 560
        tele.values = [560, 800, 1100, 1600, 2200, 3200]
        XCTAssertEqual(LensParameters(properties: [wide]).apertureRange, "F2.8 – F16")
        let updated = LensParameters(properties: [tele])
        XCTAssertFalse(updated.apertureChoices.contains(280))
        XCTAssertEqual(updated.apertureRange, "F5.6 – F32")
    }
    func testReadOnlyAndMissingDescriptorsDoNotInventControls() {
        let locked = RemoteProperty(code: 0x5007, name: "Aperture", group: "Exposure", current: 560, writable: false, values: [280, 560])
        XCTAssertTrue(LensParameters(properties: [locked]).apertureChoices.isEmpty)
        XCTAssertNil(LensParameters(properties: []).apertureRange)
        XCTAssertNil(LensParameters(properties: []).focalLength)
    }
    func testLensTelemetryAndInvalidApertureLabels() {
        let focal = RemoteProperty(code: 0x5008, name: "Focal length", group: "Exposure", current: 20000, writable: false, values: [])
        XCTAssertEqual(focal.label(focal.current), "200 mm")
        XCTAssertEqual(focal.label(0), "未报告")
        let aperture = RemoteProperty(code: 0x5007, name: "Aperture", group: "Exposure", current: 0, writable: true, values: [0, 560, 560, 800])
        XCTAssertEqual(aperture.label(0), "—")
        XCTAssertEqual(LensParameters(properties: [aperture]).apertureChoices, [560, 800])
    }
}
