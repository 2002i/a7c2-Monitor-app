import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LUTView: View {
    @EnvironmentObject private var store: CameraStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var library = LUTLibrary()
    @AppStorage("A7C2.selectedLUTFilename") private var selectedFilename = ""
    var onDone: (() -> Void)? = nil

    @State private var importing = false
    @State private var searchText = ""
    @State private var compareOriginal = false
    @State private var errorText: String?
    @State private var deleting: StoredLUT?
    @State private var statusText = ""
    @State private var developing = false

    private var selectedLUT: StoredLUT? {
        library.files.first { $0.filename == selectedFilename }
    }
    private var filteredFiles: [StoredLUT] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? library.files : library.files.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
        }
    }
    private var currentTitle: String {
        store.lutEnabled ? (selectedLUT?.displayName ?? store.lut?.title ?? "当前 LUT") : "原始色彩"
    }
    private var previewImage: UIImage? {
        compareOriginal || !store.lutEnabled ? store.frame : (store.renderedFrame ?? store.frame)
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "LUT 滤镜", subtitle: "选择色彩风格，实时查看效果", icon: "camera.filters", onDone: close)
            GeometryReader { geometry in
                if geometry.size.width >= 620 {
                    HStack(alignment: .top, spacing: 12) {
                        previewPanel.frame(maxWidth: .infinity, maxHeight: .infinity)
                        ScrollView {
                            libraryPanel
                        }
                        .frame(width: min(360, geometry.size.width * 0.40))
                    }
                    .padding(16)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            previewPanel.frame(height: 280)
                            libraryPanel
                        }.padding(16)
                    }
                }
            }
        }
        .background(Studio.background)
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .tint(Studio.accent)
        .onAppear { reloadAndRestore() }
        .fullScreenCover(isPresented: $developing) { PhotoDevelopView(library: store.library) }
        .onChange(of: store.lutEnabled) { enabled in
            if !enabled { compareOriginal = false }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importFiles(urls)
            case .failure(let error): errorText = error.localizedDescription
            }
        }
        .alert("LUT 操作提示", isPresented: Binding(
            get: { errorText != nil }, set: { if !$0 { errorText = nil } }
        )) {
            Button("知道了", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
        .confirmationDialog("删除这个 LUT？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("删除 LUT", role: .destructive) {
                if let item = deleting { delete(item) }
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            Text("删除“\(deleting?.displayName ?? "")”在 App 内的副本。已保存的照片不受影响。")
        }
    }

    private var previewPanel: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Color.black
                GeometryReader { proxy in
                    if let image = previewImage {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "viewfinder").font(.system(size: 32, weight: .light))
                            Text("等待相机画面").font(.subheadline.weight(.medium))
                            Text("连接相机后查看实时滤镜效果")
                                .font(.caption).foregroundColor(Studio.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
                Text(compareOriginal ? "原图对比" : store.lutEnabled ? "LUT 预览" : "原始画面")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(12)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                cycleButton("chevron.left", title: "上一个滤镜", direction: -1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(currentTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(store.lutEnabled ? "强度 \(Int(store.lutIntensity * 100))%" : "未应用滤镜")
                        .font(.system(size: 12)).foregroundColor(Studio.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                cycleButton("chevron.right", title: "下一个滤镜", direction: 1)
                Button { compareOriginal.toggle() } label: {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 18)).frame(width: 44, height: 44)
                        .foregroundColor(compareOriginal ? Studio.accent : .white)
                        .modifier(StudioSelectionSurface(selected: compareOriginal))
                }
                .buttonStyle(.plain)
                .disabled(!store.lutEnabled || store.frame == nil)
                .accessibilityLabel(compareOriginal ? "返回滤镜预览" : "对比原图")
                .accessibilityAddTraits(compareOriginal ? [.isSelected] : [])
            }
            .padding(10)
            .background(Studio.panel)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .studioCard()
    }

    private func cycleButton(_ icon: String, title: String, direction: Int) -> some View {
        Button { cycle(direction) } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundColor(Studio.muted)
        }
        .buttonStyle(.plain)
        .disabled(library.files.isEmpty)
        .accessibilityLabel(title)
    }

    private var libraryPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { developing = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3").foregroundColor(Studio.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("用原片调色").font(.system(size: 14, weight: .semibold))
                        Text("离线选 LUT、调色并导出文件").font(.system(size: 11)).foregroundColor(Studio.muted)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right").foregroundColor(Studio.accent)
                }.padding(12).studioCard()
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("我的滤镜", systemImage: "square.grid.2x2")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("\(library.files.count)").font(.system(size: 13, design: .monospaced))
                        .foregroundColor(Studio.muted)
                    Button { reload() } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain).accessibilityLabel("刷新滤镜库")
                }
                Button { importing = true } label: {
                    Label("导入 .cube 滤镜", systemImage: "plus")
                }.buttonStyle(StudioCompactButtonStyle(prominent: true))
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(Studio.muted)
                    TextField("搜索滤镜名称", text: $searchText)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }.buttonStyle(.plain).foregroundColor(Studio.muted).accessibilityLabel("清除搜索")
                    }
                }
                .font(.system(size: 14)).padding(.leading, 12)
                .frame(minHeight: 44)
                .background(Studio.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                originalButton
                if filteredFiles.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "cube.transparent").font(.system(size: 26))
                        Text(library.files.isEmpty ? "导入你的第一款滤镜" : "没有匹配的滤镜")
                            .font(.system(size: 13))
                    }
                    .foregroundColor(Studio.muted).frame(maxWidth: .infinity).padding(.vertical, 18)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredFiles) { item in fileRow(item) }
                    }
                }
            }
            .padding(12).studioCard()
            gradingControls.padding(12).studioCard()
            if !statusText.isEmpty {
                Label(statusText, systemImage: "checkmark.circle")
                    .font(.system(size: 13)).foregroundColor(Studio.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .accessibilityLabel(statusText)
            }
        }
    }

    private var originalButton: some View {
        Button { showOriginal() } label: {
            HStack(spacing: 10) {
                Image(systemName: "circle.lefthalf.filled").foregroundColor(Studio.muted)
                Text("原始色彩").font(.system(size: 14, weight: .semibold))
                Spacer()
                if !store.lutEnabled { Image(systemName: "checkmark.circle.fill").foregroundColor(Studio.accent) }
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .modifier(StudioSelectionSurface(selected: !store.lutEnabled))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(!store.lutEnabled ? [.isSelected] : [])
    }

    private func fileRow(_ item: StoredLUT) -> some View {
        let active = store.lutEnabled && selectedFilename == item.filename
        return HStack(spacing: 0) {
            Button { select(item) } label: {
                HStack(spacing: 10) {
                    Image(systemName: active ? "checkmark.circle.fill" : "camera.filters")
                        .foregroundColor(active ? Studio.accent : Studio.muted)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayName).font(.system(size: 14, weight: .medium)).lineLimit(2)
                        Text(active ? "正在使用" : ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
                            .font(.system(size: 12)).foregroundColor(active ? Studio.accent : Studio.muted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? [.isSelected] : [])
            Button { deleting = item } label: {
                Image(systemName: "trash").font(.system(size: 14)).foregroundColor(Studio.muted)
                    .frame(width: 44, height: 48)
            }
            .buttonStyle(.plain).accessibilityLabel("删除滤镜 \(item.displayName)")
        }
        .modifier(StudioSelectionSurface(selected: active))
        .contextMenu {
            Button { select(item) } label: { Label("应用滤镜", systemImage: "checkmark.circle") }
            Button(role: .destructive) { deleting = item } label: { Label("删除滤镜", systemImage: "trash") }
        }
    }

    private var gradingControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("色彩设置", systemImage: "slider.horizontal.3").font(.system(size: 14, weight: .semibold))
            Toggle("启用当前滤镜", isOn: Binding(
                get: { store.lutEnabled },
                set: { enabled in
                    if enabled {
                        if let item = selectedLUT { select(item) }
                        else if store.lut != nil { store.lutEnabled = true }
                    } else { showOriginal() }
                }
            ))
            .disabled(store.lut == nil && selectedLUT == nil)
            VStack(spacing: 2) {
                HStack {
                    Text("滤镜强度")
                    Spacer()
                    Text("\(Int(store.lutIntensity * 100))%")
                        .monospacedDigit().foregroundColor(Studio.accent)
                }
                Slider(value: $store.lutIntensity, in: 0...1)
                    .frame(minHeight: 44)
                    .disabled(!store.lutEnabled || store.lut == nil)
                    .accessibilityLabel("滤镜强度")
                    .accessibilityValue("\(Int(store.lutIntensity * 100))%")
            }
            Divider()
            Toggle("照片滤镜直出", isOn: $store.bakeLUTIntoPhotos)
            Text(store.bakeLUTIntoPhotos ? "机身原文件独立保存，另生成 LUT 成片；开启自动保存时两者分别存入系统相册。RAW 保持原文件，不生成 LUT 成片。" : "照片按机身传送的原文件保存，不应用滤镜。")
                .font(.system(size: 12)).foregroundColor(Studio.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("视频滤镜直出", isOn: $store.bakeLUTIntoVideos)
                .disabled(store.startingPreview || store.recordingPreview || store.finishingPreview)
            Text("开录时固定当前 LUT 与强度，监看视频不包含声音或辅助线。开启自动保存后，停止录制会存入系统相册。")
                .font(.system(size: 12)).foregroundColor(Studio.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 14))
        .toggleStyle(SwitchToggleStyle(tint: Studio.accent))
    }

    private func close() {
        if let onDone { onDone() } else { dismiss() }
    }

    private func showOriginal() {
        compareOriginal = false
        store.lutEnabled = false
        statusText = "已切换为原始色彩"
    }

    private func cycle(_ direction: Int) {
        let files = library.files
        guard !files.isEmpty else { return }
        let current = files.firstIndex { $0.filename == selectedFilename }
        let next = current.map { ($0 + direction + files.count) % files.count } ?? (direction < 0 ? files.count - 1 : 0)
        select(files[next])
    }

    private func select(_ item: StoredLUT) {
        do {
            try library.verifyUsable(item)
            store.message = nil
            store.importLUT(item.url)
            if let problem = store.message {
                errorText = problem
                store.message = nil
                return
            }
            selectedFilename = item.filename
            store.lutEnabled = true
            compareOriginal = false
            statusText = "已应用 \(item.displayName)"
        } catch { errorText = error.localizedDescription }
    }

    private func reloadAndRestore() {
        reload()
        if store.lut == nil, let item = selectedLUT {
            // Restoring the file must not silently turn the user's original-color choice on.
            let wasEnabled = store.lutEnabled
            select(item)
            store.lutEnabled = wasEnabled
            if !wasEnabled { statusText = "当前使用原始色彩" }
        }
    }

    private func reload() {
        do {
            try library.reload()
            if !selectedFilename.isEmpty, selectedLUT == nil {
                try store.clearLUT()
                selectedFilename = ""
            }
        } catch { errorText = error.localizedDescription }
    }

    private func importFiles(_ urls: [URL]) {
        var imported: [StoredLUT] = []
        var failures: [String] = []
        for url in urls {
            do { imported.append(try library.importFile(url)) }
            catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
        }
        reload()
        if let first = imported.first { select(first) }
        if !imported.isEmpty { statusText = "成功导入 \(imported.count) 个 LUT" }
        if !failures.isEmpty { errorText = failures.joined(separator: "\n") }
    }

    private func delete(_ item: StoredLUT) {
        do {
            if selectedFilename == item.filename {
                try store.clearLUT()
                selectedFilename = ""
                compareOriginal = false
            }
            try library.remove(item)
            statusText = "已删除 \(item.displayName)"
        } catch { errorText = error.localizedDescription }
    }
}
