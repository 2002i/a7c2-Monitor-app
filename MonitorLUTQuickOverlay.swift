import SwiftUI

struct MonitorLUTQuickOverlay: View {
    @EnvironmentObject private var store: CameraStore
    @StateObject private var library = LUTLibrary()
    @AppStorage("A7C2.selectedLUTFilename") private var selectedFilename = ""
    let openLibrary: () -> Void

    @State private var expanded = false
    @State private var errorText: String?
    @State private var dragOffset = CGSize.zero
    @GestureState private var dragTranslation = CGSize.zero

    private var selectedItem: StoredLUT? {
        library.files.first { $0.filename == selectedFilename }
    }
    private var currentTitle: String {
        store.lutEnabled ? (selectedItem?.displayName ?? store.lut?.title ?? "选择滤镜") : "原始色彩"
    }
    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($dragTranslation) { value, state, _ in state = value.translation }
            .onEnded { value in
                let bounds = UIScreen.main.bounds
                let verticalLimit = max(0, (bounds.height - 250) / 2 - 24)
                dragOffset.width = max(0, min(bounds.width - 310, dragOffset.width + value.translation.width))
                dragOffset.height = max(-verticalLimit, min(verticalLimit, dragOffset.height + value.translation.height))
            }
    }

    var body: some View {
        Group {
            if expanded { expandedPanel }
            else { collapsedButton }
        }
        .offset(x: dragOffset.width + dragTranslation.width, y: dragOffset.height + dragTranslation.height)
        .animation(.easeInOut(duration: 0.2), value: expanded)
        .onAppear { reload() }
        .onChange(of: selectedFilename) { _ in reload() }
        .onChange(of: expanded) { if $0 { reload() } }
        .alert("LUT 操作提示", isPresented: Binding(
            get: { errorText != nil }, set: { if !$0 { errorText = nil } }
        )) {
            Button("知道了", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

   
    private var collapsedButton: some View {

        Button {
            withAnimation(
                .spring(response: 0.3, dampingFraction: 0.82)
            ) {
                expanded = true
            }
        } label: {

            ZStack(alignment: .bottomTrailing) {

                Image(systemName: "camera.filters")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(
                        store.lutEnabled
                            ? Studio.accent
                            : .white.opacity(0.75)
                    )
                    .frame(width: 44, height: 44)

                // 启用 LUT 时显示绿色状态点
                Circle()
                    .fill(
                        store.lutEnabled
                            ? Studio.accent
                            : .gray
                    )
                    .frame(width: 6, height: 6)
                    .padding(7)
            }
            .frame(width: 44, height: 44)
            .modifier(
                LUTAcrylicSurface(
                    radius: 12,
                    glow: false
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开 LUT 调色面板")
    }


    private func quickPill(
        _ title: String,
        icon: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {

        Button(action: action) {

            HStack(spacing: 4) {

                Image(
                    systemName: active
                        ? "checkmark.circle.fill"
                        : icon
                )
                .font(.system(size: 11))

                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(
                active ? Studio.accent : .white.opacity(0.8)
            )
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(
                active
                    ? Studio.accent.opacity(0.15)
                    : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(
                        active
                            ? Studio.accent.opacity(0.50)
                            : Color.white.opacity(0.12),
                        lineWidth: 0.8
                    )
            }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44).contentShape(Rectangle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    
    private var expandedPanel: some View {

        VStack(spacing: 11) {

            // 顶部标题
            HStack(spacing: 7) {

                Image(systemName: "camera.filters")
                    .font(.system(size: 14))
                    .foregroundColor(Studio.accent)

                Text("LUT 滤镜")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expanded = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 28, height: 28)
                        .background(
                            .white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                }
                .buttonStyle(.plain)
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .accessibilityLabel("关闭 LUT 面板")
            }

            // 滤镜切换
            HStack(spacing: 7) {

                // 上一个 LUT
                smallButton("chevron.left", title: "上一款") {
                    cycle(-1)
                }
                .disabled(library.files.isEmpty)


                VStack(spacing: 2) {

                    Text(currentTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text(store.lutEnabled ? "已启用" : "未启用")
                        .font(.system(size: 9))
                        .foregroundColor(
                            store.lutEnabled
                                ? Studio.accent
                                : Studio.muted
                        )
                }
                .frame(maxWidth: .infinity)

                smallButton("chevron.right", title: "下一款") {
                    cycle(1)
                }
                .disabled(library.files.isEmpty)            }

            // 强度调节
            HStack(spacing: 7) {

                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12))
                    .foregroundColor(Studio.accent)

                Slider(
                    value: $store.lutIntensity,
                    in: 0...1
                )
                .tint(Studio.accent)
                .disabled(!store.lutEnabled || store.lut == nil)
                .accessibilityLabel("LUT 强度")

                Text("\(Int(store.lutIntensity * 100))%")
                    .font(
                        .system(
                            size: 10,
                            weight: .medium,
                            design: .monospaced
                        )
                    )
                    .foregroundColor(Studio.accent)
                    .frame(width: 34, alignment: .trailing)
            }

            // 三个迷你功能按钮
            HStack(spacing: 6) {

                quickPill(
                    "LUT",
                    icon: "circle.lefthalf.filled",
                    active: store.lutEnabled
                ) {
                    if store.lutEnabled {
                        store.lutEnabled = false
                    } else {
                        enableCurrent()
                    }
                }

                quickPill(
                    "照片",
                    icon: "photo",
                    active: store.bakeLUTIntoPhotos
                ) {
                    store.bakeLUTIntoPhotos.toggle()
                }

                Button {
                    expanded = false
                    openLibrary()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.2x2")
                        Text("滤镜库")
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(Studio.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        Studio.accent.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 9)
                    )
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44).contentShape(Rectangle())
                .accessibilityLabel("打开完整滤镜库")
            }
        }
        .padding(11)
        .frame(width: 252)
        .modifier(
            LUTAcrylicSurface(
                radius: 16,
                glow: false
            )
        )
    }


    private func smallButton(_ icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
                .modifier(StudioSelectionSurface(selected: false))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(library.files.isEmpty).accessibilityLabel(title)
    }

    private func reload() {
        do { try library.reload() }
        catch { errorText = error.localizedDescription }
    }

    private func cycle(_ direction: Int) {
        reload()
        let files = library.files
        guard !files.isEmpty else { errorText = "请先导入 LUT 文件。"; return }
        let current = files.firstIndex { $0.filename == selectedFilename }
        let next = current.map { ($0 + direction + files.count) % files.count } ?? (direction < 0 ? files.count - 1 : 0)
        activate(files[next])
    }

    private func enableCurrent() {
        reload()
        if let item = selectedItem { activate(item) }
        else if let first = library.files.first { activate(first) }
        else { errorText = "请先导入 LUT 文件。" }
    }

    private func activate(_ item: StoredLUT) {
        do {
            try library.verifyUsable(item)
            store.message = nil
            store.importLUT(item.url)
            if let problem = store.message {
                errorText = problem; store.message = nil; return
            }
            selectedFilename = item.filename
            store.lutEnabled = true
        } catch { errorText = error.localizedDescription }
    }
}
