import XCTest
@testable import A7C2

/// App-side parameter behavior with the explicit demo adapter. This suite does
/// not send commands to a physical camera or establish lens compatibility.
final class ParameterCoverageTests: XCTestCase {
    private let fields: [(String, WritableKeyPath<CameraSettings, String>, [String], [String])] = [
        ("shutter", \.shutter, CameraSettings.shutters, ["1/0", "1/8000", "-1s", ""]),
        ("aperture", \.aperture, CameraSettings.apertures, ["F0", "F0.7", "F64", ""]),
        ("iso", \.iso, CameraSettings.isos, ["0", "-100", "999999", ""]),
        ("compensation", \.compensation, CameraSettings.compensations, ["-3.1", "+3.1", "NaN", ""]),
        ("whiteBalance", \.whiteBalance, CameraSettings.whiteBalances, ["0K", "99999K", "unknown", ""])
    ]

    @MainActor func testEveryExposedDemoParameterChoiceAppliesWithoutChangingOtherFields() async throws {
        let camera = DemoCameraClient()
        try await camera.connect()
        defer { camera.disconnect() }
        let baseline = CameraSettings()
        for (name, key, choices, _) in fields {
            for value in choices {
                var candidate = baseline
                candidate[keyPath: key] = value
                let result = try await camera.apply(candidate)
                XCTAssertEqual(result, candidate, "\(name)=\(value) must preserve all other exposure fields")
            }
        }
    }

    @MainActor func testInvalidFieldPreflightPreservesStoreSettingsAndSelectedPreset() async {
        let store = CameraStore()
        await store.startDemo()
        defer { store.disconnect(force: true) }
        let baseline = ShootingPreset.defaults[0]
        await store.applyPreset(baseline)
        XCTAssertEqual(store.settings, baseline.settings)
        XCTAssertEqual(store.selectedPresetID, baseline.id)
        for (name, key, _, invalid) in fields {
            for value in invalid {
                var candidate = baseline.settings
                // Also change valid fields to catch partial updates before a
                // later invalid field (e.g. white balance) is validated.
                candidate.shutter = "1/30"
                candidate.iso = "1600"
                candidate[keyPath: key] = value
                store.message = nil
                await store.apply(candidate, presetID: UUID())
                XCTAssertEqual(store.settings, baseline.settings, "Rejected \(name)=\(value) must not partly update state")
                XCTAssertEqual(store.selectedPresetID, baseline.id)
                XCTAssertNotNil(store.message)
                XCTAssertFalse(store.busy)
            }
        }
    }

    @MainActor func testBuiltInPresetsApplyAllFieldsAndDisconnectedAdapterRejectsChanges() async throws {
        let camera = DemoCameraClient()
        try await camera.connect()
        for preset in ShootingPreset.defaults {
            let result = try await camera.apply(preset.settings)
            XCTAssertEqual(result, preset.settings, preset.name)
        }
        camera.disconnect()
        do {
            _ = try await camera.apply(CameraSettings())
            XCTFail("Disconnected adapter must reject parameter changes")
        } catch CameraError.disconnected { }
        catch { XCTFail("Unexpected error: \(error)") }
    }
}
