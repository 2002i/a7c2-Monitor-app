import SwiftUI

@main struct A7C2App: App {
    @StateObject private var store = CameraStore()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            MonitorView().environmentObject(store).preferredColorScheme(.dark)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
                .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
                .onChange(of: scenePhase) {
                    UIApplication.shared.isIdleTimerDisabled = $0 == .active
                    if $0 != .active, store.recordingPreview || store.startingPreview { Task { await store.stopPreviewRecording() } }
                    if $0 == .active { Task { await store.resumeMonitoring() } }
                }
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--ui-testing") { store.autoSave = false }
                    if ProcessInfo.processInfo.arguments.contains("--demo") { await store.startDemo() }
                    if ProcessInfo.processInfo.arguments.contains("--sample-lut"),
                       let url = Bundle.main.url(forResource: "WarmLight", withExtension: "cube") { store.importLUT(url) }
                    if ProcessInfo.processInfo.arguments.contains("--scopes") {
                        store.monitorOptions.histogram = true; store.monitorOptions.waveform = true
                        store.monitorOptions.zebra = true; store.updatePreview()
                    }
                    #endif
                }
        }
    }
}
