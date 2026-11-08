import SwiftUI

/// Draft exposure controls for the demo / generic camera client.
/// Connected Sony cameras use the live constraints in RemoteParametersView.
struct ExposureView: View {
    @EnvironmentObject private var store: CameraStore
    @Environment(\.dismiss) private var dismiss
    var onDone: (() -> Void)? = nil

    @State private var draft = CameraSettings()
    @State private var presetName = ""
    @State private var presetToDelete: ShootingPreset?
    @State private var isWorking = false
    @State private var statusText: String?
    @FocusState private var nameIsFocused: Bool

    private var canApply: Bool { store.canEdit && !store.busy && !isWorking }
    private var hasUnsavedChanges: Bool { draft != store.settings }
    private var canSave: Bool {
        canApply && !hasUnsavedChanges && !presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var orderedPresets: [ShootingPreset] {
        store.presets.filter { $0.category == "CUSTOM" }.reversed() + store.presets.filter { $0.category != "CUSTOM" }
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "相机参数", subtitle: "曝光、白平衡与拍摄预设", icon: "slider.horizontal.3", onDone: close)
            GeometryReader { geometry in
                ScrollView {
                    if geometry.size.width >= 650 {
                        HStack(alignment: .top, spacing: 16) {
                            exposurePanel.frame(maxWidth: .infinity)
                            presetsPanel.frame(width: geometry.size.width * 0.43)
                        }.padding(16)
                    } else {
                        VStack(spacing: 16) { exposurePanel; presetsPanel }.padding(16)
                    }
                }
            }
        }.background(Studio.background).tint(Studio.accent)
            .onAppear { draft = store.settings }
            .alert("删除这个拍摄预设？", isPresented: Binding(
                get: { presetToDelete != nil }, set: { if !$0 { presetToDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let presetToDelete { store.removePreset(presetToDelete) }
                    presetToDelete = nil
                    statusText = "预设已删除。"
                }
                Button("取消", role: .cancel) { presetToDelete = nil }
            } message: { Text("删除“\(presetToDelete?.name ?? "")”？相机当前参数保持不变。") }
    }

    private var exposurePanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                StudioSectionTitle(title: "曝光与白平衡", icon: "camera.aperture")
                Spacer()
                Text(hasUnsavedChanges ? "待应用" : "已同步")
                    .font(.caption.weight(.medium)).foregroundColor(Studio.accent)
            }
            picker("快门速度", "timer", $draft.shutter, CameraSettings.shutters)
            picker("光圈", "camera.aperture", $draft.aperture, CameraSettings.apertures)
            picker("ISO", "circle.lefthalf.filled", $draft.iso, CameraSettings.isos)
            picker("曝光补偿", "plusminus", $draft.compensation, CameraSettings.compensations)
            picker("白平衡", "sun.max", $draft.whiteBalance, CameraSettings.whiteBalances)
            Button { Task { @MainActor in await applyDraft() } } label: {
                HStack(spacing: 8) {
                    if isWorking { ProgressView().tint(Studio.background) }
                    Text(isWorking ? "正在应用…" : "应用当前参数").font(.system(size: 14, weight: .semibold))
                }.foregroundColor(Studio.background).frame(maxWidth: .infinity, minHeight: 46)
                    .background(Studio.accent.opacity(canApply ? 1 : 0.4)).clipShape(RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).disabled(!canApply)
            Text("真实相机的可调范围由当前模式与镜头决定；连接后显示机身允许的选项。")
                .font(.system(size: 12)).foregroundColor(Studio.muted).fixedSize(horizontal: false, vertical: true)
            if let statusText {
                Label(statusText, systemImage: "info.circle").font(.footnote).foregroundColor(Studio.accent)
            }
        }.padding(16).studioCard()
    }

    private var presetsPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            StudioSectionTitle(title: "我的拍摄预设", icon: "square.stack")
            HStack(spacing: 8) {
                TextField("预设名称", text: $presetName)
                    .font(.subheadline).textInputAutocapitalization(.never)
                    .focused($nameIsFocused).submitLabel(.done).onSubmit { nameIsFocused = false }
                    .padding(.horizontal, 12).frame(minHeight: 44).background(Studio.raised)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Button { saveCurrentPreset() } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                        .background(Studio.accent.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).disabled(!canSave).accessibilityLabel("保存当前已应用参数为预设")
            }
            Text(hasUnsavedChanges ? "先应用修改后的参数，再保存为预设。" : "保存当前已应用的参数，方便下次快速切换。")
                .font(.system(size: 12)).foregroundColor(Studio.muted)
            ForEach(orderedPresets) { preset in presetRow(preset) }
            if orderedPresets.isEmpty {
                Text("还没有预设，在上方命名并保存。").font(.subheadline).foregroundColor(Studio.muted).padding(.vertical, 12)
            }
        }.padding(16).studioCard()
    }

    private func presetRow(_ preset: ShootingPreset) -> some View {
        let selected = store.selectedPresetID == preset.id
        return HStack(spacing: 8) {
            Button { Task { @MainActor in await applySavedPreset(preset) } } label: {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "camera")
                        .foregroundColor(selected ? Studio.accent : Studio.muted)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(preset.name).font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                        Text("\(preset.settings.shutter) · \(preset.settings.aperture) · ISO \(preset.settings.iso)")
                            .font(.system(size: 12)).foregroundColor(Studio.muted)
                        Text("\(preset.settings.whiteBalance) · \(preset.category == "CUSTOM" ? "我的预设" : "内置预设")")
                            .font(.system(size: 12)).foregroundColor(Studio.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).frame(minHeight: 64).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!canApply).accessibilityAddTraits(selected ? [.isSelected] : [])
            if preset.category == "CUSTOM" {
                Button(role: .destructive) { presetToDelete = preset } label: {
                    Image(systemName: "trash").frame(width: 44, height: 44)
                }.buttonStyle(.plain).disabled(isWorking || store.busy).accessibilityLabel("删除预设\(preset.name)")
            }
        }.modifier(StudioSelectionSurface(selected: selected))
            .contextMenu {
                if preset.category == "CUSTOM" {
                    Button(role: .destructive) { presetToDelete = preset } label: { Label("删除预设", systemImage: "trash") }
                        .disabled(isWorking || store.busy)
                }
            }
    }

    private func picker(_ title: String, _ icon: String, _ binding: Binding<String>, _ values: [String]) -> some View {
        HStack {
            Label(title, systemImage: icon).font(.system(size: 14)).foregroundColor(.white)
            Spacer()
            Picker(title, selection: binding) {
                ForEach(values, id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.menu).labelsHidden().disabled(!canApply)
                .accessibilityLabel(title)
        }.padding(.horizontal, 12).frame(minHeight: 48).modifier(StudioSelectionSurface(selected: false))
    }

    @MainActor private func applyDraft() async {
        guard canApply else { return }
        isWorking = true
        defer { isWorking = false }
        statusText = nil
        store.message = nil
        await store.apply(draft)
        if store.message == nil {
            draft = store.settings
            statusText = "参数已应用，可以保存为预设。"
        } else { statusText = store.message }
    }

    @MainActor private func applySavedPreset(_ preset: ShootingPreset) async {
        guard canApply else { return }
        isWorking = true
        defer { isWorking = false }
        statusText = nil
        store.message = nil
        await store.applyPreset(preset)
        if store.message == nil && store.selectedPresetID == preset.id {
            draft = store.settings
            statusText = "已应用“\(preset.name)”。"
        } else { statusText = store.message }
    }

    private func saveCurrentPreset() {
        guard canSave else { return }
        nameIsFocused = false
        let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousCount = store.presets.count
        store.addPreset(name: name)
        if store.presets.count > previousCount {
            presetName = ""
            statusText = "预设“\(name)”已保存。"
        } else { statusText = store.message }
    }

    private func close() {
        nameIsFocused = false
        if let onDone { onDone() } else { dismiss() }
    }
}
