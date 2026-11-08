import SwiftUI
import UniformTypeIdentifiers

struct PresetsView: View {
    @EnvironmentObject private var store: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var name = ""
    @State private var sharing: ShareItem?
    @State private var deleting: ShootingPreset?
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "我的拍摄预设")
            HStack {
                TextField("为当前参数命名", text: $name).textFieldStyle(.roundedBorder)
                Button("保存当前参数") { store.addPreset(name: name); name = "" }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button { importing = true } label: { Label("导入 JSON", systemImage: "square.and.arrow.down") }
            }.font(.subheadline).tint(Studio.accent).padding(.horizontal, 24).padding(.vertical, 12)
            List {
                ForEach(store.presets) { preset in
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(preset.name).font(.headline)
                            Text("\(preset.settings.shutter)  ·  \(preset.settings.aperture)  ·  ISO \(preset.settings.iso)  ·  \(preset.settings.whiteBalance)")
                                .font(.system(size: 11, design: .monospaced)).foregroundColor(Studio.muted)
                        }
                        Spacer()
                        Button("应用") {
                            Task { await store.applyPreset(preset); if store.selectedPresetID == preset.id { dismiss() } }
                        }.buttonStyle(.bordered).tint(Studio.accent).disabled(!store.canEdit)
                        Button {
                            do { sharing = ShareItem(url: try store.exportPreset(preset)) }
                            catch { store.message = error.localizedDescription }
                        } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }.buttonStyle(.borderless).accessibilityLabel("导出\(preset.name)")
                        Button(role: .destructive) { deleting = preset } label: { Image(systemName: "trash").frame(width: 44, height: 44) }.buttonStyle(.borderless).accessibilityLabel("删除\(preset.name)")
                    }.padding(.vertical, 4)
                }
                if store.presets.isEmpty { Text("暂无预设。保存当前参数或导入 JSON。").foregroundColor(Studio.muted) }
            }.listStyle(.plain)
        }.background(Studio.background)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result { case .success(let url): store.importPreset(url); case .failure(let error): store.message = error.localizedDescription }
        }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .alert("删除这个预设？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("删除", role: .destructive) { if let preset = deleting { store.removePreset(preset) }; deleting = nil }
            Button("取消", role: .cancel) { deleting = nil }
        } message: { Text(deleting?.name ?? "") }
    }
}
