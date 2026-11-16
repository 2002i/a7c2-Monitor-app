import SwiftUI
import UniformTypeIdentifiers

/// Offline, non-destructive development of files downloaded from the camera.
struct PhotoDevelopView: View {
    @EnvironmentObject private var store: CameraStore
    @ObservedObject var library: PhotoLibrary
    @StateObject private var luts = LUTLibrary()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.switchCameraWorkspace) private var switchWorkspace
    @State private var showingMore = false
    @State private var photo: CapturedPhoto?
    @State private var recipe = PhotoDevelopRecipe()
    @State private var cube: CubeLUT?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var original: UIImage?
    @State private var rendered: UIImage?
    @State private var dimensions = ""
    @State private var generation = 0
    @State private var tab: DevelopTab = .basic
    @State private var band = 0
    @State private var gradeBand = 1
    @State private var comparing = false
    @State private var loading = false
    @State private var rendering = false
    @State private var exporting = false
    @State private var picking = false
    private enum ImportKind { case image, lut }
    @State private var importKind: ImportKind = .image
    @State private var importingFile = false
    @State private var pendingImport: ImportKind?
    @State private var resetting = false
    @State private var format: PhotoExportFormat = .jpeg
    @State private var sharing: ShareItem?
    @State private var errorText: String?
    @State private var status = ""
    @State private var analysis = MonitorAnalysis()
    @State private var undoStack: [PhotoDevelopRecipe] = []
    @State private var redoStack: [PhotoDevelopRecipe] = []
    @State private var restoring = false
    @State private var editingAdjustment = false
    @State private var lutSelectionID = UUID()
    @State private var canvasSize = UIScreen.main.bounds.size
    @State private var sidebar: DevelopSidebar = .adjust
    @State private var showScopes = true
    @State private var showGuides = true
    @State private var showLUTBrowser = false
    @State private var showEffects = false
    @State private var showTemplates = false
    @State private var selectedEffectID: UUID?
    @State private var previewIssue: String?
    @State private var savedSample: CapturedPhoto?
    private var scale: CGFloat { min(0.72, max(0.4, canvasSize.width / 1536)) }
    private enum DevelopSidebar: String, CaseIterable {
        case adjust = "调色", filters = "滤镜", lut = "LUT", curves = "曲线", parameters = "参数", frame = "画幅"
        var icon: String {
            switch self { case .adjust: return "slider.horizontal.3"; case .filters: return "camera.filters"
            case .lut: return "cube"; case .curves: return "chart.xyaxis.line"
            case .parameters: return "slider.horizontal.3"; case .frame: return "viewfinder" }
        }
    }
    @State private var renderer = PhotoDevelopRenderer()
    @State private var analyzer = MonitorProcessor()

    init(library: PhotoLibrary, photo: CapturedPhoto? = nil) {
        self.library = library
        _photo = State(initialValue: photo)
    }

    private enum DevelopTab: String, CaseIterable {
        case basic = "基础", wheels = "色轮", hsl = "HSL", grading = "分级", curves = "曲线", detail = "细节"
    }
    private struct PreviewKey: Equatable { let photoID: UUID?; let generation: Int; let recipe: PhotoDevelopRecipe }
    private var sourceURL: URL? { photo.map { library.originalURL(for: $0) ?? library.url(for: $0) } }
    private var ready: Bool { original != nil && !loading && !exporting && !rendering && previewIssue == nil }
    private var selectedName: String {
        recipe.lutFilename.map { ($0 as NSString).deletingPathExtension } ?? "原始色彩"
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 4) {
                header.frame(height: 48).disabled(exporting)
                HStack(alignment: .top, spacing: 8) {
                    sideRail.frame(width: 48).disabled(exporting)
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                            controls.frame(width: min(330, max(220, canvasSize.width * 0.34)))
                        }
                        HStack(spacing: 8) {
                            lutStrip
                            exportMenu.frame(width: 44)
                        }.frame(height: min(70, max(50, 104 * scale)))
                    }.padding(.bottom, 8).padding(.trailing, 12)
                }
            }.frame(width: proxy.size.width, height: proxy.size.height)
                .onAppear { canvasSize = proxy.size }
                .onChange(of: proxy.size) { canvasSize = $0 }
        }
        .ignoresSafeArea(edges: .bottom).statusBar(hidden: true)
        .background(ReferenceStyle.background).foregroundColor(.white).tint(ReferenceStyle.green)
        .preferredColorScheme(.dark).interactiveDismissDisabled(exporting)
        .overlay {
            if showingMore {
                StudioActionPanel(title: "调色操作", close: { showingMore = false }) { moreActions }
            }
        }
        .task { await store.stopPreviewRecording() }
        .overlay(alignment: .bottom) { MessageBanner() }
        .overlay(alignment: .top) {
            if !status.isEmpty {
                Text(status).font(.system(size: 12)).padding(10).background(.ultraThinMaterial, in: Capsule()).padding(.top, 40)
                    .allowsHitTesting(false)
                    .task(id: status) {
                        do { try await Task.sleep(nanoseconds: 4_000_000_000); status = "" }
                        catch { }
                    }
            }
        }
        .task(id: photo?.id) { await loadSource() }
        .task(id: PreviewKey(photoID: photo?.id, generation: generation, recipe: recipe)) { await updatePreview() }
        .onChange(of: recipe) { _ in recipeChanged() }
        .fullScreenCover(isPresented: $picking, onDismiss: resumePendingImport) { sourcePicker }
        .fullScreenCover(isPresented: $showLUTBrowser, onDismiss: resumePendingImport) { lutBrowser }
        .fullScreenCover(isPresented: $showEffects) { DevelopEffectsView(effects: effectsBinding, initialSelection: selectedEffectID, previewImage: rendered ?? original,sourceImage: original,rendering: rendering,renderIssue: previewIssue,onEditingChanged: { editing in editingAdjustment = editing; if !editing { finishHistoryStep() } }) }
        .fullScreenCover(isPresented: $showTemplates) { DevelopTemplatesView(recipe: $recipe, thumbnail: rendered ?? original, onLoad: { cubeCache = [:]; try? luts.reload() }) }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .fileImporter(isPresented: $importingFile,
                      allowedContentTypes: importKind == .image ? [.image, .rawImage] : [.item],
                      allowsMultipleSelection: importKind == .lut, onCompletion: importFiles)
        .alert("图片调色", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("知道了", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
        .confirmationDialog("重置全部调色参数？", isPresented: $resetting, titleVisibility: .visible) {
            Button("重置调色与 LUT", role: .destructive) { recipe = PhotoDevelopRecipe(); cube = nil }
            Button("取消", role: .cancel) { }
        } message: { Text("原文件始终保留。可以使用撤销恢复本次参数。") }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32).background(.white.opacity(0.06), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("关闭调色工作台")
                .accessibilityIdentifier("develop.close")
            Button { picking = true } label: {
                Label("原片", systemImage: "photo")
                    .font(.system(size: 13, weight: .semibold)).frame(minWidth: 60, minHeight: 44)
            }.buttonStyle(.plain).accessibilityLabel("选择图片来源")
            Spacer(minLength: 0)
            CameraWorkspacePicker(selection: nil, identifierPrefix: "develop.workspace", select: { mode in
                if let switchWorkspace { switchWorkspace(mode) }
                else { dismiss() }
            }, grading: {}).disabled(store.busy || store.switchingWorkspace || store.finishingPreview)
            Spacer(minLength: 0)
            Button { showLUTBrowser = true } label: {
                Text("LUT").font(.system(size: 13, weight: .semibold))
                    .frame(width: 36, height: 32).modifier(ReferenceGlass(radius: 10))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("打开 LUT 滤镜库")
            moreMenu
        }.padding(.horizontal, 12)
    }

    private var moreMenu: some View {
        Button { showingMore.toggle() } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 32).modifier(ReferenceGlass(radius: 10))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().disabled(exporting).accessibilityLabel("更多调色操作")
    }


    @ViewBuilder private var moreActions: some View {

            Button { showingMore = false; showEffects = true } label: { Label("效果、图层与 Core Image", systemImage: "square.3.layers.3d") }
            Button { showingMore = false; showTemplates = true } label: { Label("调色模板", systemImage: "square.stack") }
            Button { showingMore = false; tab = .detail; sidebar = .parameters } label: { Label("基础锐化与暗角", systemImage: "circle.dotted") }
            Group {
            Button { showingMore = false; presentImporter(.image) } label: { Label("从文件导入图片", systemImage: "folder") }
            Button { showingMore = false; presentImporter(.lut) } label: { Label("导入 .cube LUT", systemImage: "cube") }
            Button { showingMore = false; comparing.toggle() } label: { Label(comparing ? "返回调色" : "原图对比", systemImage: "circle.lefthalf.filled") }
            Button { showingMore = false; undo() } label: { Label("撤销", systemImage: "arrow.uturn.backward") }.disabled(undoStack.isEmpty)
            Button { showingMore = false; redo() } label: { Label("重做", systemImage: "arrow.uturn.forward") }.disabled(redoStack.isEmpty)
            Button { showingMore = false; exportRecipe() } label: { Label("导出调色参数 JSON", systemImage: "doc.text") }.disabled(!ready)
            Button { showingMore = false; resetting = true } label: { Label("重置全部参数", systemImage: "arrow.counterclockwise") }.disabled(!ready)
            Button { showingMore = false; dismiss() } label: { Label("关闭调色工作台", systemImage: "xmark") }
            }

    }

    private var sideRail: some View {
        ScrollView(showsIndicators: false) {
        VStack(spacing: 2) {
            ForEach(DevelopSidebar.allCases, id: \.self) { item in
                Button {
                    sidebar = item
                    switch item {
                    case .adjust: tab = .basic
                    case .filters, .lut: showLUTBrowser = true
                    case .curves: tab = .curves
                    case .parameters: selectedEffectID = nil; showEffects = true
                    case .frame: openEffect(.crop)
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon).font(.system(size: 15, weight: .regular))
                        Text(item.rawValue).font(.system(size: 10, weight: .medium))
                    }.frame(width: 44, height: 44)
                        .foregroundColor(sidebar == item ? ReferenceStyle.green : .white.opacity(0.9))
                        .background(sidebar == item ? ReferenceStyle.green.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).accessibilityLabel(item == .frame ? "裁剪与画幅" : item.rawValue).accessibilityAddTraits(sidebar == item ? [.isSelected] : [])
            }
        }
        }
    }

    private var showsTransparency: Bool {
        recipe.effects?.contains { $0.enabled && ($0.kind == .opacity || $0.kind == .roundCorners || $0.kind == .transform) } == true
    }
    private var preview: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if showsTransparency { TransparencyGrid() }
                if let image = comparing ? original : (rendered ?? original) {
                    ZoomablePhoto(image: image, fillFrame: false,showTransparency: showsTransparency).id(photo?.id)
                } else {
                    Image("StudioCoast").resizable().scaledToFill()
                    VStack(spacing: 16*scale) {
                        Text(loading ? "正在读取原片…" : "选择一张原片开始调色").font(.system(size: 28*scale, weight: .medium))
                        Button("选择图片") { picking = true }.buttonStyle(.borderedProminent).foregroundColor(.black)
                    }.padding(24*scale).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18*scale))
                }
                if showGuides {
                    ReferenceCorners(length: 34*scale, radius: 8*scale).stroke(.white.opacity(0.65), lineWidth: 1*scale)
                        .padding(.horizontal, 17*scale).padding(.top, 72*scale).padding(.bottom, 16*scale).allowsHitTesting(false)
                }
                VStack {
                    HStack(spacing: 10*scale) {
                        Label(photo == nil ? "示例原片" : (photo?.isRAW == true ? "RAW 原片" : "全尺寸原片"), systemImage: "camera.fill")
                            .font(.system(size: 20*scale, weight: .semibold)).padding(.horizontal, 14*scale).frame(height: 39*scale)
                            .background(.black.opacity(0.63), in: RoundedRectangle(cornerRadius: 15*scale))
                        Text(comparing ? "原图" : "sRGB").font(.system(size: 21*scale, weight: .medium))
                            .padding(.horizontal, 17*scale).frame(height: 39*scale)
                            .background(.black.opacity(0.63), in: RoundedRectangle(cornerRadius: 15*scale))
                        Spacer()
                        Button { showScopes.toggle() } label: {
                            Image(systemName: "chart.bar.xaxis").font(.system(size: 30*scale, weight: .medium))
                                .frame(width: 62*scale, height: 46*scale).background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).accessibilityLabel("显示或隐藏示波器")
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        if showScopes && !comparing && !analysis.histogram.isEmpty { scopesPanel }
                        Spacer()
                        if loading || rendering { ProgressView().tint(ReferenceStyle.green) }
                    }
                }.padding(14*scale)
                if let issue = previewIssue {
                    Text(issue + " · 显示上一次有效预览").font(.system(size: 18*scale)).padding(12*scale)
                        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 10*scale)).padding(20*scale)
                }
            }.frame(width: proxy.size.width, height: proxy.size.height).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 18*scale))
                .overlay(RoundedRectangle(cornerRadius: 18*scale).stroke(.white.opacity(0.09), lineWidth: 0.6))
        }
    }

    private var scopesPanel: some View {
        HStack(spacing: 10*scale) {
            scopeChart(rgb: false).frame(width: 137*scale, height: 84*scale)
            scopeChart(rgb: true).frame(width: 137*scale, height: 84*scale)
            ZStack {
                Circle().stroke(.white.opacity(0.50), lineWidth: 0.7).padding(3*scale)
                Circle().stroke(.white.opacity(0.15), lineWidth: 0.5).padding(22*scale)
                Path { p in p.move(to: CGPoint(x: 44*scale, y: 0)); p.addLine(to: CGPoint(x: 44*scale, y: 88*scale)); p.move(to: CGPoint(x: 0, y: 44*scale)); p.addLine(to: CGPoint(x: 88*scale, y: 44*scale)) }.stroke(.white.opacity(0.25), lineWidth: 0.5)
                if let image = analysis.vectorscope { Image(uiImage: image).resizable().blendMode(.screen) }
            }.frame(width: 88*scale, height: 88*scale)
        }.padding(10*scale).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20*scale))
    }

    private func scopeChart(rgb: Bool) -> some View {
        ZStack {
            Color.black.opacity(0.5)
            GridOverlay().stroke(.white.opacity(0.15), lineWidth: 0.4).padding(8*scale)
            if rgb, analysis.rgbHistogram.count == 3 {
                ForEach(0..<3) { channel in HistogramShape(values: analysis.rgbHistogram[channel]).fill([Color.red,.green,.blue][channel].opacity(0.8)).blendMode(.screen).padding(6*scale) }
            } else { HistogramShape(values: analysis.histogram).fill(.white.opacity(0.7)).padding(6*scale) }
        }.clipShape(RoundedRectangle(cornerRadius: 8*scale)).overlay(RoundedRectangle(cornerRadius: 8*scale).stroke(.white.opacity(0.65), lineWidth: 0.6))
    }

    private var controls: some View {
        VStack(spacing: 20*scale) {
            HStack(spacing: 0) {
                ForEach([DevelopTab.basic, .wheels, .hsl, .grading, .curves], id: \.self) { value in
                    Button { tab = value; sidebar = .adjust } label: {
                        Text(value.rawValue).font(.system(size: 11, weight: tab == value ? .semibold : .medium))
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .foregroundColor(tab == value ? .black : .white.opacity(0.90))
                            .background { if tab == value { Capsule().fill(ReferenceStyle.green).modifier(ReferenceNeon()) } }
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == value ? [.isSelected] : [])
                }
            }.padding(3*scale).background(.white.opacity(0.035), in: Capsule()).padding(.horizontal, 8*scale).padding(.top, 5*scale)
            Group {
                if tab == .basic { basicControls }
                else {
                    ScrollView {
                        VStack(spacing: 12*scale) {
                            switch tab {
                            case .hsl: hslControls
                            case .curves: curveControls
                            case .wheels: wheelControls
                            case .grading: gradingControls
                            case .detail:
                                adjustment("锐化", icon: "triangle", value: $recipe.adjustments.sharpness, range: 0...100)
                                adjustment("暗角", icon: "circle.dotted", value: $recipe.adjustments.vignette, range: 0...100)
                                Text(dimensions).font(.system(size: 21*scale)).foregroundColor(Studio.muted)
                            case .basic: EmptyView()
                            }
                        }.padding(14*scale)
                    }
                }
            }.disabled(exporting || loading || original == nil)
        }
            .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 22*scale))
            .overlay(RoundedRectangle(cornerRadius: 22*scale).stroke(.white.opacity(0.04), lineWidth: 0.6))
    }

    private var basicControls: some View {
        ScrollView {
        VStack(spacing: 0) {
            adjustment("曝光", icon: "sun.max", value: $recipe.adjustments.exposure, range: -4...4, decimals: true)
            adjustment("对比度", icon: "circle.lefthalf.filled", value: $recipe.adjustments.contrast, range: -100...100)
            adjustment("高光", icon: "sun.max", value: $recipe.adjustments.highlights, range: -100...100)
            adjustment("阴影", icon: "circle.bottomhalf.filled", value: $recipe.adjustments.shadows, range: -100...100)
            adjustment("白色色阶", icon: "triangle", value: $recipe.adjustments.whites, range: -100...100)
            adjustment("黑色色阶", icon: "triangleshape", value: $recipe.adjustments.blacks, range: -100...100)
            adjustment("饱和度", icon: "drop", value: $recipe.adjustments.saturation, range: -100...100)
            adjustment("自然饱和度", icon: "camera.filters", value: $recipe.adjustments.vibrance, range: -100...100)
            adjustment("色温", icon: "thermometer", value: $recipe.adjustments.temperature, range: 2500...10000, unit: "K")
            adjustment("色调", icon: "drop", value: $recipe.adjustments.tint, range: -100...100)
        }.padding(.horizontal, 10)
        }
    }

    private var effectsBinding: Binding<[DevelopEffect]> {
        Binding(get: { recipe.effects ?? [] }, set: { recipe.effects = $0 })
    }
    private func openEffect(_ kind: DevelopEffectKind) {
        var list = recipe.effects ?? []
        if let e = list.first(where: { $0.kind == kind }) { selectedEffectID = e.id }
        else { let effect = DevelopEffect(kind); list.append(effect); recipe.effects = list; selectedEffectID = effect.id }
        showEffects = true
    }
    private func gradeBandBinding(_ index: Int) -> Binding<HSLAdjustment> {
        Binding(get: {
            let data = recipe.effects?.first(where: { $0.kind == .colorGrading })?.grading[index] ?? [0,0,0]
            return HSLAdjustment(hue: data[0], saturation: data[1], luminance: data[2])
        }, set: { value in
            var list = recipe.effects ?? []
            if list.firstIndex(where: { $0.kind == .colorGrading }) == nil { list.append(DevelopEffect(.colorGrading)) }
            let i = list.firstIndex(where: { $0.kind == .colorGrading })!
            list[i].grading[index] = [value.hue,value.saturation,value.luminance]; recipe.effects = list
        })
    }
    private func gradeValue(_ key: WritableKeyPath<HSLAdjustment, Double>) -> Binding<Double> {
        let band = gradeBandBinding(gradeBand)
        return Binding(get: { band.wrappedValue[keyPath: key] }, set: { value in var data = band.wrappedValue; data[keyPath:key] = value; band.wrappedValue = data })
    }
    private var gradeBalanceBinding: Binding<Double> {
        Binding(get: { recipe.effects?.first(where: { $0.kind == .colorGrading })?.values["balance"] ?? 0 }, set: { value in
            var list = recipe.effects ?? []
            if list.firstIndex(where: { $0.kind == .colorGrading }) == nil { list.append(DevelopEffect(.colorGrading)) }
            let i = list.firstIndex(where: { $0.kind == .colorGrading })!; list[i].values["balance"] = value; recipe.effects = list
        })
    }
    private var rgbCurvesBinding: Binding<[[Double]]> {
        Binding(get: { recipe.effects?.first(where: { $0.kind == .rgbCurves })?.curves ?? DevelopEffect(.rgbCurves).curves }, set: { value in
            var list = recipe.effects ?? []
            if list.firstIndex(where: { $0.kind == .rgbCurves }) == nil { list.append(DevelopEffect(.rgbCurves)) }
            let i = list.firstIndex(where: { $0.kind == .rgbCurves })!; list[i].curves = value; recipe.effects = list
        })
    }
    private var wheelControls: some View {
        VStack(spacing: 18*scale) {
            HStack(spacing: 12*scale) {
                ForEach(0..<3) { index in
                    VStack(spacing: 10*scale) {
                        ReferenceColorWheel(value: gradeBandBinding(index), selected: gradeBand == index,onEditingChanged: { editing in editingAdjustment = editing; if !editing { finishHistoryStep() } })
                            .frame(width: 134*scale, height: 134*scale).onTapGesture { gradeBand = index }
                        Text(["阴影", "中间调", "高光"][index]).font(.system(size: 20*scale)).foregroundColor(gradeBand == index ? ReferenceStyle.green : .white)
                    }
                }
            }
            adjustment("色相", icon: "circle.hexagongrid", value: gradeValue(\.hue), range: 0...360)
            adjustment("饱和度", icon: "drop", value: gradeValue(\.saturation), range: 0...100)
            adjustment("明度", icon: "sun.max", value: gradeValue(\.luminance))
        }
    }
    private var gradingControls: some View {
        VStack(spacing: 20*scale) {
            wheelControls
            adjustment("平衡", icon: "circle.lefthalf.filled", value: gradeBalanceBinding)
        }
    }

    private var hslControls: some View {
        VStack(spacing: 16*scale) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 2) {
                ForEach(0..<8) { index in
                    Button { band = index } label: {
                        Circle().fill([Color.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink][index])
                            .frame(width: 28*scale, height: 28*scale).padding(6*scale)
                            .overlay(Circle().stroke(band == index ? Color.white : .clear, lineWidth: 1.5))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.plain).accessibilityLabel(["红色", "橙色", "黄色", "绿色", "青色", "蓝色", "紫色", "洋红"][index])
                        .accessibilityAddTraits(band == index ? [.isSelected] : [])
                }
            }
            Text(["红色", "橙色", "黄色", "绿色", "青色", "蓝色", "紫色", "洋红"][band]).font(.system(size: 21*scale)).foregroundColor(Studio.muted)
            adjustment("色相", icon: "circle.hexagongrid", value: $recipe.adjustments.hsl[band].hue, range: -45...45)
            adjustment("饱和度", icon: "drop", value: $recipe.adjustments.hsl[band].saturation)
            adjustment("明度", icon: "sun.max", value: $recipe.adjustments.hsl[band].luminance)
        }
    }

    private var curveControls: some View {
        VStack(spacing: 14*scale) {
            RGBCurveControls(curves: rgbCurvesBinding,onEditingChanged: { editing in editingAdjustment = editing; if !editing { finishHistoryStep() } })
            Button("打开曲线与效果栈") { openEffect(.rgbCurves) }.font(.system(size: 20*scale))
        }
    }

    private func adjustment(_ title: String, icon: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
                            decimals: Bool = false, unit: String = "") -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85)
                .frame(width: 55, alignment: .leading)
            DevelopSlider(value: value, range: range, scale: max(0.6, scale), gradient: title == "色温" ? 1 : (title == "色调" ? 2 : 0),
                          onEditingChanged: { editing in editingAdjustment = editing; if !editing { finishHistoryStep() } })
                .frame(minHeight: 44).accessibilityLabel(title)
            Text(unit == "K" ? "\(Int(value.wrappedValue)) K" : (decimals ? String(format: "%+.2f", value.wrappedValue) : String(format: "%+.0f", value.wrappedValue)))
                .font(.system(size: 10, weight: .medium, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 44, height: 24)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }.frame(minHeight: 44)
    }

    private var orderedLUTs: [StoredLUT] {
        let names = ["WarmLight", "电影暖", "电影冷", "青片 50D", "日系清新", "黑金", "暖金", "经典黑白"]
        return luts.files.sorted { (names.firstIndex(of: $0.displayName) ?? 99) < (names.firstIndex(of: $1.displayName) ?? 99) }
    }
    private var lutStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14*scale) {
                Button { presentImporter(.lut) } label: {
                    VStack(spacing: 5*scale) {
                        Image(systemName: "plus").font(.system(size: 34*scale, weight: .light))
                        Text("导入 LUT").font(.system(size: 22*scale)).foregroundColor(.white.opacity(0.7))
                    }.frame(width: 120*scale, height: 102*scale).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 18*scale))
                        .overlay(RoundedRectangle(cornerRadius: 18*scale).stroke(.white.opacity(0.04), lineWidth: 0.7))
                }.buttonStyle(.plain).disabled(exporting)
                lutTile(filename: nil)
                ForEach(orderedLUTs) { file in lutTile(filename: file.filename) }
            }.padding(2*scale)
        }
    }
    private func lutTile(filename: String?, displayScale: CGFloat? = nil) -> some View {
        DevelopLUTTile(filename: filename, selected: recipe.lutFilename == filename,
                       generation: generation, renderer: renderer, url: luts.files.first { $0.filename == filename }?.url,
                       scale: displayScale ?? scale, action: { selectLUT(filename: filename) }).disabled(exporting || loading)
    }
    private var exportMenu: some View {
        Menu {
            Picker("导出格式", selection: $format) { ForEach(PhotoExportFormat.allCases) { Text($0.title).tag($0) } }
            Button { shareOriginal() } label: { Label("导出原文件（不转码）", systemImage: "doc") }.disabled(original == nil || exporting)
            Button { Task { await export(.app) } } label: { Label("保存调色版本到 App", systemImage: "square.and.arrow.down") }.disabled(!ready)
            Button { Task { await export(.photos) } } label: { Label("保存调色版本到系统相册", systemImage: "photo") }.disabled(!ready)
            Button { Task { await export(.file) } } label: { Label("导出调色文件 / 存储到文件", systemImage: "folder") }.disabled(!ready)
        } label: {
            ZStack {
                Circle().fill(.black.opacity(0.62))
                if exporting { ProgressView().tint(ReferenceStyle.green) }
                else { Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .regular)) }
            }.frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle())
        }.disabled(exporting).accessibilityLabel("导出原文件或调色文件")
    }
    private var lutBrowser: some View {
        VStack(spacing: 8) {
            StudioPageHeader(title: "LUT 滤镜库", subtitle: "直接选择并应用到当前原片", icon: "cube", onDone: { showLUTBrowser = false })
            HStack {
                Text(selectedName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Slider(value: $recipe.lutIntensity, in: 0...1, onEditingChanged: { if !$0 { finishHistoryStep() } }).accessibilityLabel("LUT 强度")
                Text("\(Int(recipe.lutIntensity*100))%")
            }.padding(.horizontal, 16)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160))], spacing: 16) {
                    lutTile(filename: nil, displayScale: 1)
                    ForEach(orderedLUTs) { file in lutTile(filename: file.filename, displayScale: 1) }
                }.padding(16)
            }
            Button("导入 .cube LUT") { pendingImport = .lut; showLUTBrowser = false }.buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44).padding(.bottom, 8)
        }.background(Studio.background).tint(ReferenceStyle.green)
    }

    private var sourcePicker: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "选择原片", subtitle: "相机下载与导入的图片 · RAW / HEIF / JPEG", icon: "photo", onDone: { picking = false })
            HStack {
                Text("调色版本会关联最初的原文件。").font(.system(size: 12)).foregroundColor(Studio.muted)
                Spacer()
                Button("从文件导入") { pendingImport = .image; picking = false }.font(.system(size: 13)).frame(minHeight: 44)
            }.padding(.horizontal, 16)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160))], spacing: 12) {
                    ForEach(library.photos.filter { !$0.isVideo && ($0.mediaKind != "file") }) { item in
                        Button { photo = item; picking = false } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                PhotoThumbnail(url: library.url(for: item), isVideo: false).frame(height: 110).clipped()
                                Text(item.sourceFilename ?? item.filename).font(.system(size: 11)).lineLimit(1).padding(.horizontal, 10)
                                Text(item.isRAW ? "RAW" : (item.developRecipe == nil ? "原片" : "调色版本"))
                                    .font(.system(size: 10)).foregroundColor(Studio.accent).padding(.horizontal, 10).padding(.bottom, 10)
                            }.modifier(StudioSelectionSurface(selected: photo?.id == item.id))
                        }.buttonStyle(.plain).disabled(library.busyIDs.contains(item.id))
                    }
                }.padding(16)
                if library.photos.filter({ !$0.isVideo }).isEmpty {
                    Text("还没有原片，可从“照片与视频”下载相机文件，或直接从文件导入。")
                        .font(.subheadline).foregroundColor(Studio.muted).padding(30)
                }
            }
        }.background(Studio.background).tint(Studio.accent).preferredColorScheme(.dark)
    }

    private func presentImporter(_ kind: ImportKind) {
        importKind = kind
        importingFile = true
    }

    private func resumePendingImport() {
        guard let kind = pendingImport else { return }
        pendingImport = nil
        presentImporter(kind)
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            if importKind == .image {
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                photo = try library.addOriginalFile(url, filename: url.lastPathComponent)
            } else {
                var last: StoredLUT?
                for url in urls { last = try luts.importFile(url) }
                if let last { selectLUT(filename: last.filename) }
            }
        } catch {
            if !isDevelopImportCancellation(error) { errorText = error.localizedDescription }
        }
    }

    private func loadSource() async {
        original = nil; rendered = nil; analysis = MonitorAnalysis(); dimensions = ""; status = ""
        rendering = false; comparing = false
        previewIssue = nil
        if photo == nil {
            loading = true; defer { loading = false }
            do {
                guard let sample = UIImage(named: "StudioCoast") else { throw CameraError.invalidImage }
                let source = try await renderer.loadSample(sample)
                try Task.checkCancellation()
                let reset = PhotoDevelopRecipe(); if recipe != reset { restoring = true; recipe = reset }
                historyCurrent = reset; undoStack = []; redoStack = []
                original = source.preview; dimensions = "\(source.width) × \(source.height)"; generation += 1
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--effects-demo") {
                    var matrix = DevelopEffect(.colorMatrix); matrix.matrix[0] = 0.95; matrix.matrix[4] = 0.02
                    var curves = DevelopEffect(.rgbCurves); curves.curves[1][2] = 0.55
                    recipe.effects = [matrix,curves]; selectedEffectID = matrix.id; showEffects = true
                }
                #endif
            } catch is CancellationError { }
            catch { errorText = error.localizedDescription }
            return
        }
        guard let photo, let url = sourceURL else { return }
        loading = true; defer { if self.photo?.id == photo.id { loading = false } }
        do {
            let isRAW = CapturedPhoto.rawExtensions.contains(url.pathExtension.lowercased())
            let source = try await renderer.load(url, isRAW: isRAW)
            try Task.checkCancellation()
            var restored = photo.developRecipe ?? PhotoDevelopRecipe()
            do { try restored.validate() }
            catch { restored = PhotoDevelopRecipe(); errorText = error.localizedDescription }
            var restoredCube: CubeLUT?
            do { restoredCube = try await readCube(filename: restored.lutFilename) }
            catch { restored.lutFilename = nil; errorText = error.localizedDescription }
            try Task.checkCancellation()
            if recipe != restored { restoring = true; recipe = restored }; cube = restoredCube
            historyCurrent = restored; undoStack = []; redoStack = []
            original = source.preview; dimensions = "\(source.width) × \(source.height)"
            generation += 1
        } catch is CancellationError { }
        catch { errorText = error.localizedDescription }
    }

    private func updatePreview() async {
        guard original != nil else { return }
        do {
            try await Task.sleep(nanoseconds: 70_000_000)
            rendering = true
            let snapshot = recipe
            let look = try await readCube(filename: snapshot.lutFilename)
            let result = try await renderer.preview(recipe: snapshot, cube: look)
            try Task.checkCancellation()
            rendered = result; cube = look; previewIssue = nil
            var options = MonitorOptions(); options.histogram = true; options.waveform = true; options.vectorscope = true
            let scopes = await analyzer.process(result, options: options)
            try Task.checkCancellation()
            analysis = scopes; rendering = false
        } catch is CancellationError { }
        catch { rendering = false; previewIssue = error.localizedDescription }
    }

    private func readCube(filename: String?) async throws -> CubeLUT? {
        guard let filename else { return nil }
        if let cached = cubeCache[filename] { return cached }
        guard let file = luts.files.first(where: { $0.filename == filename }) else { throw CubeError.invalid("找不到 LUT：\(filename)，请重新导入。") }
        try luts.verifyUsable(file)
        let parsed = try await Task.detached(priority: .userInitiated) {
            try CubeLUT(text: String(contentsOf: file.url, encoding: .utf8), fallbackName: file.displayName)
        }.value
        cubeCache[filename] = parsed
        return parsed
    }

    private func selectLUT(filename: String?) {
        let selectionID = UUID(); lutSelectionID = selectionID
        let sourceID = photo?.id
        Task {
            do {
                let parsed = try await readCube(filename: filename)
                guard lutSelectionID == selectionID, photo?.id == sourceID, !exporting else { return }
                cube = parsed; recipe.lutFilename = filename; finishHistoryStep()
            }
            catch { errorText = error.localizedDescription }
        }
    }
    @State private var historyCurrent = PhotoDevelopRecipe()
    private func recipeChanged() {
        if restoring { restoring = false; return }
        // A slider gesture commits once on release; menus and accessibility
        // increments commit immediately.
        if !editingAdjustment { finishHistoryStep() }
    }
    private func finishHistoryStep() {
        guard recipe != historyCurrent else { return }
        undoStack.append(historyCurrent); if undoStack.count > 40 { undoStack.removeFirst() }
        historyCurrent = recipe; redoStack = []
    }
    private func undo() {
        finishHistoryStep()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(recipe); restoring = true; recipe = previous; historyCurrent = previous
    }
    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(recipe); restoring = true; recipe = next; historyCurrent = next
    }

    private enum ExportTarget { case app, photos, file }
    private func export(_ target: ExportTarget) async {
        guard ready else { return }
        let photo: CapturedPhoto
        do { photo = try sourcePhotoForSaving() } catch { errorText = error.localizedDescription; return }
        exporting = true
        var acquiredLock = false
        defer { if acquiredLock { library.endProcessing(photo.id) }; exporting = false }
        do {
            try library.beginProcessing(photo.id)
            acquiredLock = true
            let snapshot = recipe, outputFormat = format
            let look = try await readCube(filename: snapshot.lutFilename)
            let bytes = try await renderer.export(recipe: snapshot, cube: look, format: outputFormat)
            let result = try library.addLUTDerivative(bytes, original: photo, name: selectedName == "原始色彩" ? "自定义调色" : selectedName,
                                                       intensity: snapshot.lutIntensity, format: outputFormat, recipe: snapshot)
            status = "已保存 \(outputFormat.title) 调色版本到 App"
            if target == .photos {
                try await library.saveToSystem(result)
                status = "调色版本已保存到系统相册"
            } else if target == .file { sharing = ShareItem(url: try library.exportURL(for: result)) }
        } catch { errorText = error.localizedDescription }
    }

    private func sourcePhotoForSaving() throws -> CapturedPhoto {
        if let photo { return photo }
        if let savedSample, library.photos.contains(where: { $0.id == savedSample.id }) { return savedSample }
        guard let data = UIImage(named: "StudioCoast")?.pngData() else { throw CameraError.invalidImage }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try data.write(to: file, options: .atomic); defer { try? FileManager.default.removeItem(at: file) }
        let source = try library.addOriginalFile(file, filename: "海岸日落_示例.png", isDemo: true)
        savedSample = source; return source
    }

    private func shareOriginal() {
        do { let source = try sourcePhotoForSaving(); sharing = ShareItem(url: try library.exportURL(for: source, original: true)) }
        catch { errorText = error.localizedDescription }
    }

    private func exportRecipe() {
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("A7C2Exports").appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("A7C2-调色参数.json")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recipe).write(to: file, options: .atomic)
            sharing = ShareItem(url: file)
        } catch { errorText = error.localizedDescription }
    }
}

private struct DevelopSlider: UIViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var scale: CGFloat = 1
    var gradient = 0
    let onEditingChanged: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ReferenceNativeSlider {
        let slider = ReferenceNativeSlider()
        slider.minimumTrackTintColor = .clear; slider.maximumTrackTintColor = .clear
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.began), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.ended), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }
    func updateUIView(_ slider: ReferenceNativeSlider, context: Context) {
        context.coordinator.parent = self; slider.isEnabled = context.environment.isEnabled
        slider.minimumValue = Float(range.lowerBound); slider.maximumValue = Float(range.upperBound)
        if !slider.isTracking { slider.value = Float(value) }
        slider.uiScale = scale; slider.gradient = gradient
        let thumb = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22*scale, weight: .regular))?.withTintColor(.white, renderingMode: .alwaysOriginal)
        slider.setThumbImage(thumb, for: .normal)
        slider.accessibilityValue = String(format: "%.2f", value); slider.setNeedsDisplay()
    }
    final class Coordinator: NSObject {
        var parent: DevelopSlider
        init(_ parent: DevelopSlider) { self.parent = parent }
        @objc func changed(_ slider: UISlider) { parent.value = Double(slider.value); slider.setNeedsDisplay() }
        @objc func began() { parent.onEditingChanged(true) }
        @objc func ended() { parent.onEditingChanged(false) }
    }
}

private final class ReferenceNativeSlider: UISlider {
    var uiScale: CGFloat = 1
    var gradient = 0
    override func trackRect(forBounds bounds: CGRect) -> CGRect { CGRect(x: 0, y: bounds.midY - 3*uiScale, width: bounds.width, height: 6*uiScale) }
    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let track = trackRect(forBounds: bounds)
        c.saveGState(); UIBezierPath(roundedRect: track, cornerRadius: track.height/2).addClip()
        UIColor.white.withAlphaComponent(0.24).setFill(); c.fill(track)
        let colors: [CGColor]
        if gradient == 1 { colors = [UIColor.systemBlue.cgColor, UIColor.cyan.cgColor, UIColor.white.cgColor, UIColor.orange.cgColor] }
        else if gradient == 2 { colors = [UIColor.green.cgColor, UIColor.white.cgColor, UIColor.magenta.cgColor] }
        else {
            let percent = CGFloat((value-minimumValue)/max(0.001, maximumValue-minimumValue))
            let start = min(0.3, percent), end = max(0.3, percent)
            c.clip(to: CGRect(x: track.width*start, y: track.minY, width: max(2, track.width*(end-start)), height: track.height))
            colors = [UIColor(ReferenceStyle.green).withAlphaComponent(0.4).cgColor, UIColor(ReferenceStyle.green).cgColor]
        }
        if let fill = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
            c.drawLinearGradient(fill, start: CGPoint(x: 0, y: track.midY), end: CGPoint(x: track.width, y: track.midY), options: [])
        }
        c.restoreGState()
    }
}

private struct DevelopLUTTile: View {
    let filename: String?
    let selected: Bool
    let generation: Int
    let renderer: PhotoDevelopRenderer
    let url: URL?
    var scale: CGFloat = 1
    let action: () -> Void
    @State private var thumbnail: UIImage?
    @State private var failed = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                ZStack {
                    Color.white.opacity(0.035)
                    if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
                    else { Image("StudioCoast").resizable().scaledToFill().opacity(failed ? 0.3 : 1) }
                }.frame(width: 152*scale, height: 66*scale).clipped()
                Text(filename.map { ($0 as NSString).deletingPathExtension } ?? "默认")
                    .font(.system(size: 20*scale, weight: .regular)).foregroundColor(.white.opacity(0.8)).lineLimit(1)
                    .padding(.horizontal, 5*scale).frame(height: 36*scale)
            }.background(.white.opacity(0.025)).clipShape(RoundedRectangle(cornerRadius: 13*scale))
                .overlay(RoundedRectangle(cornerRadius: 13*scale).stroke(selected ? ReferenceStyle.green.opacity(0.88) : .white.opacity(0.04), lineWidth: selected ? 2*scale : 0.6))
                .shadow(color: selected ? ReferenceStyle.green.opacity(0.30) : .clear, radius: 8*scale)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
            .task(id: generation) {
                guard generation > 0 else { return }
                thumbnail = nil; failed = false
                do {
                    let cube = try await Task.detached { () -> CubeLUT? in
                        guard let url else { return nil }
                        return try CubeLUT(text: String(contentsOf: url, encoding: .utf8))
                    }.value
                    let result = try await renderer.thumbnail(cube: cube)
                    try Task.checkCancellation(); thumbnail = result
                } catch is CancellationError { }
                catch { failed = true }
            }
    }
}

private struct ReferenceColorWheel: View {
    @Binding var value: HSLAdjustment
    let selected: Bool
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var dragging = false
    var body: some View {
        GeometryReader { g in
            let radius = g.size.width/2
            ZStack {
                Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
                Circle().stroke(selected ? ReferenceStyle.green : .white.opacity(0.3), lineWidth: 1)
                Circle().stroke(.black.opacity(0.9), lineWidth: 1).background(Circle().fill(.white)).frame(width: 8, height: 8)
                    .offset(x: cos(value.hue * .pi/180) * radius * value.saturation/100,
                            y: sin(value.hue * .pi/180) * radius * value.saturation/100)
            }.contentShape(Circle()).gesture(DragGesture(minimumDistance: 0).onChanged { event in
                if !dragging { dragging = true; onEditingChanged(true) }
                let dx = event.location.x-radius, dy = event.location.y-radius
                value.hue = (atan2(dy, dx)*180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                value.saturation = min(100, hypot(dx, dy)/radius * 100)
            }.onEnded { _ in dragging = false; onEditingChanged(false) }).accessibilityLabel("色轮，可通过下方滑块调整色相和饱和度")
        }
    }
}

private struct DevelopCurve: Shape {
    let shadows: Double
    let midtones: Double
    let highlights: Double
    func path(in rect: CGRect) -> Path {
        let values = [0, shadows, midtones, highlights, 1]
        var path = Path()
        // Catmull-Rom approximation to the five control points used by CIToneCurve.
        for index in 0..<4 {
            let p0 = values[max(0, index - 1)], p1 = values[index], p2 = values[index + 1], p3 = values[min(4, index + 2)]
            for step in 0...24 {
                let t = Double(step) / 24
                let y = 0.5 * ((2 * p1) + (-p0 + p2) * t + (2*p0 - 5*p1 + 4*p2 - p3)*t*t + (-p0 + 3*p1 - 3*p2 + p3)*t*t*t)
                let point = CGPoint(x: rect.width * (Double(index) + t) / 4, y: rect.height * (1 - y))
                if index == 0 && step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        return path
    }
}

/// Cancelling a system document picker is a normal navigation action.
func isDevelopImportCancellation(_ error: Error) -> Bool {
    let ns = error as NSError
    return error is CancellationError || (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
        || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
}
