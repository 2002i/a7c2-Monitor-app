import SwiftUI
import UniformTypeIdentifiers
import CoreImage

struct DevelopEffectsView: View {
    @Binding var effects: [DevelopEffect]
    var initialSelection: UUID?
    var previewImage: UIImage?
    var sourceImage: UIImage?
    var rendering = false
    var renderIssue: String?
    var onEditingChanged: (Bool) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var adding = false
    @State private var query = ""
    @State private var category = "全部"
    @State private var importing = false
    @State private var importTarget: ImportTarget?
    @State private var errorText: String?
    @State private var importingAsset = false
    @State private var paintingMask = false
    private struct ImportTarget { let id: UUID; let key: String; let isData: Bool }
    private let categories = ["全部", "颜色与曲线", "图层与合成", "几何与画幅", "细节与效果", "Core Image"]
    private var selectedIndex: Int? { effects.firstIndex { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            StudioPageHeader(title: "效果与图层", subtitle: "从上到下处理 · 预览与导出使用同一配方", icon: "square.3.layers.3d").disabled(importingAsset)
            GeometryReader { g in
                HStack(spacing: 12) {
                    stack.frame(width: min(220, max(196, g.size.width*0.30)))
                    ScrollView {
                        if let index = selectedIndex {
                            inspector(index).padding(12)
                        } else {
                            VStack(spacing: 12) {
                                Image(systemName: "slider.horizontal.3").font(.system(size: 32, weight: .light)).foregroundColor(Studio.accent)
                                Text("添加效果、图层或 Core Image 滤镜").font(.system(size: 15, weight: .semibold))
                                Text("点击图层可调节参数；使用箭头改变处理顺序。图片与蒙版会保留在 App 中供重开和导出使用。")
                                    .font(.subheadline).foregroundColor(Studio.muted).multilineTextAlignment(.center)
                                Button("添加效果") { adding = true }.buttonStyle(.borderedProminent).foregroundColor(.black)
                            }.padding(16).frame(maxWidth: .infinity)
                        }
                    }.frame(maxWidth: .infinity).studioCard()
                }.padding(12)
            }
        }.background(Studio.background).tint(Studio.accent).preferredColorScheme(.dark)
            .onAppear { selected = initialSelection ?? effects.first?.id }
            .onChange(of: effects.map(\.id)) { ids in if let selected, !ids.contains(selected) { self.selected = ids.first } }
            .sheet(isPresented: $adding) { catalog }
            .sheet(isPresented: $paintingMask) {
                if let index = selectedIndex {
                    DevelopMaskPainter(image: previewImage,existingMask: effects[index].mask.flatMap { try? DevelopAssets.url(for: $0) }.flatMap { UIImage(contentsOfFile: $0.path) },
                                       subtitle: effects[index].kind == .lensBlur ? "白色区域模糊，黑色区域保持清晰" : "白色显示前景或效果，黑色保留底图") { data in
                        effects[index].mask = try DevelopAssets.storePNG(data)
                        paintingMask = false
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: importTarget?.isData == true ? [.item] : [.image], allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first, let target = importTarget else { return }
                    importingAsset = true
                    Task {
                        do {
                            let name = try await Task.detached(priority: .userInitiated) { try DevelopAssets.importFile(url, requireImage: !target.isData) }.value
                            if let index = effects.firstIndex(where: { $0.id == target.id }) {
                                if target.key == "asset" { effects[index].asset = name }
                                else if target.key == "mask" { effects[index].mask = name }
                                else {
                                    var parameter = effects[index].inputs[target.key] ?? DevelopParameter(kind: target.isData ? .data : .image)
                                    parameter.asset = name; effects[index].inputs[target.key] = parameter
                                }
                            }
                        } catch { errorText = error.localizedDescription }
                        importingAsset = false
                    }
                } catch { if !isDevelopImportCancellation(error) { errorText = error.localizedDescription } }
            }
            .alert("效果参数", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("知道了", role: .cancel) { errorText = nil }
            } message: { Text(errorText ?? "") }
            .interactiveDismissDisabled(importingAsset)
    }

    private var stack: some View {
        VStack(spacing: 8) {
            if let previewImage {
                ZStack(alignment: .bottomTrailing) {
                    TransparencyGrid()
                    Image(uiImage: previewImage).resizable().scaledToFit()
                    if rendering { ProgressView().padding(8).background(.black.opacity(0.65),in: Capsule()).padding(6) }
                }.frame(maxHeight: 130).aspectRatio(previewImage.size,contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("当前调色实时预览")
            }
            if let renderIssue {
                Text(renderIssue).font(.system(size: 11)).foregroundColor(.orange).fixedSize(horizontal: false,vertical: true)
            }
            Button { adding = true } label: { Label("添加效果 / 图层", systemImage: "plus").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 32) }
                .buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(Array(effects.enumerated()), id: \.element.id) { index, effect in
                        VStack(alignment: .leading, spacing: 5) {
                            Button { selected = effect.id } label: {
                                HStack {
                                    Text("\(index+1)").font(.system(size: 11, design: .monospaced)).foregroundColor(Studio.accent)
                                    Text(effect.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                    Spacer(minLength: 0)
                                    Image(systemName: effect.enabled ? "eye" : "eye.slash").foregroundColor(Studio.muted)
                                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }.buttonStyle(.plain)
                            HStack(spacing: 0) {
                                Button { effects[index].enabled.toggle() } label: { Image(systemName: effect.enabled ? "checkmark.circle.fill" : "circle").frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("启停效果")
                                Button { effects.swapAt(index, index-1) } label: { Image(systemName: "arrow.up").frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle()) }.disabled(index == 0).accessibilityLabel("向前处理")
                                Button { effects.swapAt(index, index+1) } label: { Image(systemName: "arrow.down").frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle()) }.disabled(index+1 == effects.count).accessibilityLabel("向后处理")
                                Spacer(minLength: 0)
                                Button { var copy = effect; copy.id = UUID(); effects.insert(copy, at: index+1); selected = copy.id } label: { Image(systemName: "plus.square.on.square").frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("复制效果")
                            }.font(.system(size: 12)).buttonStyle(.plain)
                        }.padding(10).modifier(StudioSelectionSurface(selected: selected == effect.id)).opacity(effect.enabled ? 1 : 0.55)
                    }
                }
            }
            Text("\(effects.filter(\.enabled).count) 个启用 · \(effects.count) 个效果").font(.system(size: 11)).foregroundColor(Studio.muted)
        }
    }

    private func inspector(_ index: Int) -> some View {
        let binding = $effects[index]
        let effect = effects[index]
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(effect.title).font(.system(size: 15, weight: .semibold))
                Spacer()
                Toggle("启用", isOn: binding.enabled).labelsHidden()
                Button {
                    var fresh = effect.filterName.map(CoreImageCatalog.effect) ?? DevelopEffect(effect.kind)
                    fresh.id = effect.id; fresh.asset = effect.asset; fresh.mask = effect.mask
                    for (key,value) in effect.inputs where value.asset != nil { fresh.inputs[key] = value }
                    effects[index] = fresh
                } label: { Image(systemName: "arrow.counterclockwise").frame(width: 32,height: 32).frame(width: 44,height: 44).contentShape(Rectangle()) }.accessibilityLabel("重置效果参数")
                Button(role: .destructive) { effects.remove(at: index) } label: { Image(systemName: "trash").frame(width: 32,height: 32).frame(width: 44,height: 44).contentShape(Rectangle()) }.accessibilityLabel("删除效果")
            }
            if effect.kind != .crop && effect.kind != .transform {
                numberControl("效果混合", value: binding.mix, range: 0...1)
            }
            ForEach(effect.kind.controls.filter { !(effect.kind == .layer && effect.blendMode == .colorLookup) || $0.key == "opacity" }) { control in
                numberControl(control.title, value: valueBinding(index, control.key), range: control.range)
            }
            specialControls(index)
            if ![DevelopEffectKind.layer,.maskBlend,.lensBlur,.crop].contains(effect.kind) {
                Divider()
                assetButton("选择效果蒙版（可选）",index: index,key: "mask",name: effect.mask)
                Button("绘制效果蒙版") { selected = effect.id; paintingMask = true }.buttonStyle(.bordered)
                Toggle("反转效果蒙版",isOn: binding.invertMask)
                if effect.mask != nil { Button("移除效果蒙版") { effects[index].mask = nil } }
            }
        }
    }
    @ViewBuilder private func specialControls(_ index: Int) -> some View {
        let e = effects[index]
        switch e.kind {
        case .colorMatrix, .convolution:
            matrixEditor(index)
        case .rgbCurves:
            RGBCurveControls(curves: $effects[index].curves,onEditingChanged: onEditingChanged)
        case .colorGrading:
            ForEach(0..<3) { band in
                Text(["阴影", "中间调", "高光"][band]).font(.subheadline.bold())
                numberControl("色相", value: $effects[index].grading[band][0], range: 0...360)
                numberControl("饱和度", value: $effects[index].grading[band][1], range: 0...100)
                numberControl("亮度", value: $effects[index].grading[band][2], range: -100...100)
            }
            numberControl("平衡", value: valueBinding(index, "balance"), range: -100...100)
        case .colorLookup:
            assetButton("导入查找图", index: index, key: "asset", name: e.asset)
            Text("支持 512×512 方形 LUT，以及 MetalPetal 支持的方形/横条/竖条查找图；.cube 文件仍从底部 LUT 库选择。")
                .font(.caption).foregroundColor(Studio.muted)
        case .layer, .maskBlend, .chromaKey:
            assetButton(e.blendMode == .colorLookup ? "选择 512×512 查找图" : "选择前景图片", index: index, key: "asset", name: e.asset)
            if e.kind != .chromaKey {
                Picker("混合模式", selection: $effects[index].blendMode) {
                    ForEach(DevelopBlendMode.allCases) { mode in Text(mode.title).tag(mode) }
                }.pickerStyle(.menu)
                assetButton("选择蒙版", index: index, key: "mask", name: e.mask)
                Button("绘制蒙版") { selected = e.id; paintingMask = true }.buttonStyle(.bordered)
                Toggle("反转蒙版", isOn: $effects[index].invertMask)
                if e.mask != nil { Button("移除蒙版") { effects[index].mask = nil } }
                if e.blendMode == .custom { BlendFormulaEditor(formula: $effects[index].formula) }
            }
        case .lensBlur:
            assetButton("选择散景蒙版（可选）", index: index, key: "mask", name: e.mask)
            Button("绘制散景蒙版") { selected = e.id; paintingMask = true }.buttonStyle(.bordered)
            Toggle("反转蒙版", isOn: $effects[index].invertMask)
            if e.mask != nil { Button("移除蒙版") { effects[index].mask = nil } }
        case .transform:
            DevelopTransformCanvas(image: sourceImage,effect: $effects[index],onEditingChanged: onEditingChanged).aspectRatio(sourceImage.map { $0.size.width/max(1,$0.size.height) } ?? 1.5,contentMode: .fit).frame(maxHeight: 220)
            Text("拖动定位，双指缩放与旋转；输出保留原片画布。").font(.caption).foregroundColor(Studio.muted)
        case .crop:
            HStack {
                ForEach(["自由", "1:1", "3:2", "16:9"], id: \.self) { ratio in
                    Button(ratio) {
                        let original = (sourceImage?.size.width ?? 3) / max(1,sourceImage?.size.height ?? 2)
                        let target: CGFloat = ratio == "1:1" ? 1 : (ratio == "16:9" ? 16/9 : (ratio == "3:2" ? 3/2 : original))
                        let width = min(1, target/original), height = min(1, original/target)
                        effects[index].values["x"] = Double((1-width)/2); effects[index].values["y"] = Double((1-height)/2)
                        effects[index].values["width"] = Double(width); effects[index].values["height"] = Double(height)
                    }.buttonStyle(.bordered)
                }
            }
            DevelopCropCanvas(image: sourceImage, effect: $effects[index],onEditingChanged: onEditingChanged).aspectRatio(sourceImage.map { $0.size.width/max(1,$0.size.height) } ?? 1.5,contentMode: .fit).frame(maxHeight: 220)
            Text("拖动裁剪框定位，拖动右下角改变大小。裁剪后的真实尺寸用于导出。")
                .font(.caption).foregroundColor(Studio.muted)
        case .coreImage:
            ForEach(CoreImageCatalog.inputs(for: e.filterName ?? "")) { schema in
                genericControl(schema, index: index)
            }
            let unsupported = CoreImageCatalog.unsupportedInputs(for: e.filterName ?? "")
            if !unsupported.isEmpty {
                Text("此滤镜还有专用系统对象输入：" + unsupported.joined(separator: ", ") + "。默认值无效时会显示具体错误，不会静默跳过。")
                    .font(.caption).foregroundColor(.orange)
            }
        default: EmptyView()
        }
    }

    private func matrixEditor(_ index: Int) -> some View {
        let isColor = effects[index].kind == .colorMatrix
        let columns = isColor ? 5 : 3
        return VStack(alignment: .leading, spacing: 12) {
            Text(isColor ? "RGBA × RGBA + 偏置（4×5）" : "3×3 卷积核").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
                ForEach(effects[index].matrix.indices, id: \.self) { i in
                    TextField("0", value: $effects[index].matrix[i], format: .number.precision(.fractionLength(0...3)))
                        .font(.system(size: 12, design: .monospaced)).keyboardType(.numbersAndPunctuation)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("矩阵第 \(i/columns+1) 行第 \(i%columns+1) 列")
                }
            }
            HStack {
                Button("重置") { effects[index].matrix = DevelopEffect(isColor ? .colorMatrix : .convolution).matrix }
                if isColor {
                    Button("灰度") { effects[index].matrix = [0.2126,0.7152,0.0722,0,0, 0.2126,0.7152,0.0722,0,0, 0.2126,0.7152,0.0722,0,0, 0,0,0,1,0] }
                    Button("复古") { effects[index].matrix = [0.393,0.769,0.189,0,0, 0.349,0.686,0.168,0,0, 0.272,0.534,0.131,0,0, 0,0,0,1,0] }
                } else {
                    Button("锐化") { effects[index].matrix = [0,-1,0,-1,5,-1,0,-1,0] }
                    Button("边缘") { effects[index].matrix = [-1,-1,-1,-1,8,-1,-1,-1,-1] }
                    Button("归一化") { let sum = effects[index].matrix.reduce(0,+); if abs(sum) > 0.00001 { effects[index].matrix = effects[index].matrix.map { $0/sum } } }
                }
            }.font(.system(size: 12)).buttonStyle(.bordered)
        }
    }
    private func valueBinding(_ index: Int, _ key: String) -> Binding<Double> {
        Binding(get: { effects[index].value(key) }, set: { value in
            effects[index].values[key] = value
            if effects[index].kind == .crop {
                effects[index].values["width"] = min(effects[index].value("width"),1-effects[index].value("x"))
                effects[index].values["height"] = min(effects[index].value("height"),1-effects[index].value("y"))
            }
        })
    }
    private func numberControl(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12)).frame(width: 86, alignment: .leading)
            Slider(value: Binding(get: { min(range.upperBound,max(range.lowerBound,value.wrappedValue)) }, set: { value.wrappedValue = $0 }), in: range,onEditingChanged: onEditingChanged).accessibilityLabel(title)
            TextField("0", value: value, format: .number.precision(.fractionLength(0...3)))
                .font(.system(size: 12, design: .monospaced)).keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing).frame(width: 74).textFieldStyle(.roundedBorder).accessibilityLabel(title + "数值")
        }.frame(minHeight: 44)
    }
    private func assetButton(_ title: String, index: Int, key: String, name: String?, isData: Bool = false) -> some View {
        HStack {
            Button {
                importTarget = ImportTarget(id: effects[index].id, key: key, isData: isData); importing = true
            } label: { Label(name == nil ? title : "更换 · " + title, systemImage: isData ? "doc" : "photo") }.buttonStyle(.bordered)
            if name != nil { Image(systemName: "checkmark.circle.fill").foregroundColor(Studio.accent) }
            if importingAsset { ProgressView() }
        }
    }
    private func parameterBinding(_ index: Int, _ schema: CoreImageInput) -> Binding<DevelopParameter> {
        Binding(get: { effects[index].inputs[schema.key] ?? schema.value }, set: { effects[index].inputs[schema.key] = $0 })
    }
    @ViewBuilder private func genericControl(_ schema: CoreImageInput, index: Int) -> some View {
        let parameter = parameterBinding(index, schema)
        switch parameter.wrappedValue.kind {
        case .number:
            numberControl(schema.title, value: parameter.values[0], range: schema.range)
            if ["radius","width","height","distance","size","period","scale"].contains(where: { schema.key.lowercased().contains($0) }) {
                Toggle("按原片像素设置，预览同步缩放",isOn: Binding(get: { parameter.wrappedValue.text == "pixels" },set: { parameter.wrappedValue.text = $0 ? "pixels" : "" })).font(.caption)
            }
        case .vector, .color, .transform:
            VStack(alignment: .leading, spacing: 6) {
                Text(schema.title).font(.system(size: 12, weight: .semibold))
                if parameter.wrappedValue.text == "relativePosition" { Text("位置使用图片宽高的比例（0–1）").font(.caption).foregroundColor(Studio.muted) }
                if parameter.wrappedValue.text == "relativeRectangle" { Text("矩形使用图片宽高比例：X、Y、宽、高").font(.caption).foregroundColor(Studio.muted) }
                HStack {
                    ForEach(parameter.wrappedValue.values.indices, id: \.self) { i in
                        TextField("0", value: parameter.values[i], format: .number.precision(.fractionLength(0...4)))
                            .keyboardType(.numbersAndPunctuation).font(.system(size: 12, design: .monospaced)).textFieldStyle(.roundedBorder)
                            .accessibilityLabel(schema.title + " \(i+1)")
                    }
                }
            }
        case .image, .data, .barcode, .model, .calibration, .metadata:
            assetButton(schema.title, index: index, key: schema.key, name: parameter.wrappedValue.asset, isData: parameter.wrappedValue.kind == .data || parameter.wrappedValue.kind == .model)
            if parameter.wrappedValue.asset != nil { Button("移除输入文件") { parameter.wrappedValue.asset = nil }.font(.caption) }
            if parameter.wrappedValue.kind == .data {
                TextField("UTF-8 文本，或 base64:…", text: parameter.text).textFieldStyle(.roundedBorder).font(.system(size: 12))
            }
        case .text, .attributedText, .vectorArray:
            Text(schema.title).font(.system(size: 12, weight: .semibold))
            TextField("参数", text: parameter.text).textFieldStyle(.roundedBorder).font(.system(size: 12))
        case .colorSpace:
            Picker(schema.title, selection: parameter.text) { ForEach(["sRGB", "Linear sRGB", "Display P3"], id: \.self) { Text($0).tag($0) } }
        }
    }
    private var catalog: some View {
        VStack(spacing: 12) {
            StudioPageHeader(title: "添加效果", subtitle: "MetalPetal · \(CoreImageCatalog.names.count) 个 Core Image 滤镜", icon: "plus", onDone: { adding = false })
            HStack {
                TextField("搜索名称 / CI 滤镜名称", text: $query).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never)
                Picker("分类", selection: $category) { ForEach(categories, id: \.self) { Text($0).tag($0) } }.pickerStyle(.menu)
            }.padding(.horizontal, 16)
            List {
                if category != "Core Image" {
                    ForEach(DevelopEffectKind.allCases.filter { $0 != .coreImage && (category == "全部" || $0.category == category) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }) { kind in
                        Button { add(DevelopEffect(kind)) } label: {
                            HStack { Text(kind.title); Spacer(); Text(kind.category).font(.caption).foregroundColor(Studio.muted); Image(systemName: "plus.circle") }
                        }
                    }
                }
                if category == "Core Image" || category == "全部" {
                    ForEach(CoreImageCatalog.names.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) || (CIFilter.localizedName(forFilterName: $0) ?? "").localizedCaseInsensitiveContains(query) }, id: \.self) { name in
                        Button { add(CoreImageCatalog.effect(name)) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(CIFilter.localizedName(forFilterName: name) ?? name)
                                Text(name).font(.system(size: 11, design: .monospaced)).foregroundColor(Studio.muted)
                            }
                        }
                    }
                }
            }.listStyle(.plain).studioForm()
        }.background(Studio.background).tint(Studio.accent).preferredColorScheme(.dark)
    }
    private func add(_ effect: DevelopEffect) { effects.append(effect); selected = effect.id; adding = false }
}

private struct BlendFormulaEditor: View {
    @Binding var formula: String
    @State private var draft = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Metal 自定义混合函数").font(.subheadline.bold())
            Text("函数签名：float4 blend(float4 backdrop, float4 source)。点击应用后编译；编译失败会保留上一次有效预览。")
                .font(.caption).foregroundColor(Studio.muted)
            TextEditor(text: $draft).font(.system(size: 11, design: .monospaced)).frame(minHeight: 110)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.1)))
            Button("应用混合函数") { formula = draft }.buttonStyle(.bordered)
        }.onAppear { draft = formula }
    }
}

struct RGBCurveControls: View {
    @Binding var curves: [[Double]]
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var channel = 0
    var body: some View {
        VStack(spacing: 12) {
            Picker("通道", selection: $channel) { Text("RGB").tag(0); Text("R").tag(1); Text("G").tag(2); Text("B").tag(3) }.pickerStyle(.segmented)
            InteractiveToneCurve(values: $curves[channel], color: [.white,.red,.green,.blue][channel],onEditingChanged: onEditingChanged).frame(height: 155)
            HStack {
                ForEach(0..<5) { index in
                    VStack { Text("\(index*25)%").font(.caption); TextField("Y", value: $curves[channel][index], format: .number.precision(.fractionLength(0...3))).textFieldStyle(.roundedBorder).keyboardType(.decimalPad) }
                }
            }.font(.system(size: 11, design: .monospaced))
            Button("重置当前通道") { curves[channel] = [0,0.25,0.5,0.75,1] }.font(.system(size: 12))
        }
    }
}

struct InteractiveToneCurve: View {
    @Binding var values: [Double]
    var color = Color.white
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var dragging = false
    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black.opacity(0.3)
                GridOverlay().stroke(.white.opacity(0.12), lineWidth: 0.5)
                Path { p in
                    for i in values.indices {
                        let point = CGPoint(x: CGFloat(i)*g.size.width/4, y: (1-values[i])*g.size.height)
                        if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
                    }
                }.stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                ForEach(0..<5) { i in
                    Circle().fill(color).frame(width: 10, height: 10).position(x: CGFloat(i)*g.size.width/4, y: (1-values[i])*g.size.height)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    if !dragging { dragging = true; onEditingChanged(true) }
                    let i = min(4,max(0,Int((event.location.x/g.size.width*4).rounded())))
                    values[i] = min(1,max(0,1-event.location.y/g.size.height))
                }.onEnded { _ in dragging = false; onEditingChanged(false) }).accessibilityLabel("可拖动五个控制点的色调曲线")
        }
    }
}

private struct DevelopCropCanvas: View {
    let image: UIImage?
    @Binding var effect: DevelopEffect
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var origin: [String: Double]?
    var body: some View {
        GeometryReader { g in
            let x = effect.value("x"), y = effect.value("y"), w = min(effect.value("width"), 1-x), h = min(effect.value("height"),1-y)
            ZStack(alignment: .topLeading) {
                Color.black
                if let image { Image(uiImage: image).resizable().scaledToFit().frame(width: g.size.width, height: g.size.height).opacity(0.65) }
                Rectangle().fill(.white.opacity(0.05)).overlay(Rectangle().stroke(Studio.accent, lineWidth: 1.5))
                    .frame(width: w*g.size.width, height: h*g.size.height).offset(x: x*g.size.width, y: y*g.size.height)
                    .gesture(DragGesture().onChanged { v in
                        if origin == nil { origin = effect.values }
                        effect.values["x"] = min(1-w,max(0,(origin?["x"] ?? 0)+v.translation.width/g.size.width))
                        effect.values["y"] = min(1-h,max(0,(origin?["y"] ?? 0)+v.translation.height/g.size.height))
                    }.onEnded { _ in origin = nil })
                Circle().fill(Studio.accent).frame(width: 20,height: 20).position(x: (x+w)*g.size.width-5,y: (y+h)*g.size.height-5)
                    .gesture(DragGesture().onChanged { v in
                        if origin == nil { origin = effect.values }
                        effect.values["width"] = min(1-x,max(0.05,(origin?["width"] ?? 1)+v.translation.width/g.size.width))
                        effect.values["height"] = min(1-y,max(0.05,(origin?["height"] ?? 1)+v.translation.height/g.size.height))
                    }.onEnded { _ in origin = nil })
            }.clipped().clipShape(RoundedRectangle(cornerRadius: 10))
        }.onChange(of: origin != nil) { onEditingChanged($0) }.onDisappear { onEditingChanged(false) }
    }
}

private struct DevelopMaskPainter: View {
    let image: UIImage?
    let existingMask: UIImage?
    let subtitle: String
    let save: (Data) throws -> Void
    @Environment(\.dismiss) private var dismiss
    private struct Stroke { var points: [CGPoint]; let width: Double; let white: Bool }
    @State private var strokes: [Stroke] = []
    @State private var brush = 0.06
    @State private var reveal = true
    @State private var whiteBase = false
    @State private var drawing = false
    @State private var useExisting = true
    @State private var errorText: String?
    var body: some View {
        VStack(spacing: 10) {
            StudioPageHeader(title: "绘制蒙版", subtitle: subtitle, icon: "paintbrush", onDone: { dismiss() })
            HStack {
                Toggle("白色画笔", isOn: $reveal)
                Slider(value: $brush,in: 0.005...0.3).accessibilityLabel("画笔大小")
                Button("撤销") { if !strokes.isEmpty { strokes.removeLast() } }.disabled(strokes.isEmpty)
                Button("清空") { strokes = []; useExisting = false }
                Button(whiteBase ? "底色：白" : "底色：黑") { whiteBase.toggle(); useExisting = false }
                Button("应用蒙版") {
                    do {
                        guard let bytes = renderMask()?.pngData() else { throw CameraError.invalidImage }
                        try save(bytes)
                    } catch { errorText = error.localizedDescription }
                }.buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44)
            }.font(.system(size: 12)).padding(.horizontal,16)
            GeometryReader { g in
                ZStack {
                    Color.black
                    if let image { Image(uiImage: image).resizable().scaledToFit().opacity(0.55) }
                    Color.white.opacity(whiteBase ? 0.25 : 0)
                    if useExisting, let existingMask { Image(uiImage: existingMask).resizable().scaledToFit().colorMultiply(Studio.accent).opacity(0.35).blendMode(.screen) }
                    ForEach(strokes.indices,id: \.self) { i in
                        Path { p in
                            guard let first = strokes[i].points.first else { return }
                            p.move(to: CGPoint(x: first.x*g.size.width,y: first.y*g.size.height))
                            for point in strokes[i].points.dropFirst() { p.addLine(to: CGPoint(x: point.x*g.size.width,y: point.y*g.size.height)) }
                        }.stroke(strokes[i].white ? Color.white.opacity(0.7) : Color.black.opacity(0.8),style: StrokeStyle(lineWidth: strokes[i].width*min(g.size.width,g.size.height),lineCap: .round,lineJoin: .round))
                    }
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let point = CGPoint(x: min(1,max(0,value.location.x/g.size.width)),y: min(1,max(0,value.location.y/g.size.height)))
                    if !drawing { strokes.append(Stroke(points: [point,point],width: brush,white: reveal)); drawing = true }
                    else { strokes[strokes.count-1].points.append(point) }
                }.onEnded { _ in drawing = false })
            }.aspectRatio(image.map { $0.size.width/max(1,$0.size.height) } ?? 1.5,contentMode: .fit).padding(16)
        }.background(Studio.background).tint(Studio.accent)
            .alert("保存蒙版", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("知道了", role: .cancel) { errorText = nil }
            } message: { Text(errorText ?? "") }
    }
    private func renderMask() -> UIImage? {
        let aspect = image.map { $0.size.width/max(1,$0.size.height) } ?? 1.5
        let size = CGSize(width: aspect >= 1 ? 1600 : 1600*aspect,height: aspect >= 1 ? 1600/aspect : 1600)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size,format: format).image { renderer in
            let c = renderer.cgContext; c.setFillColor((whiteBase ? UIColor.white : .black).cgColor); c.fill(CGRect(origin: .zero,size: size))
            if useExisting { existingMask?.draw(in: CGRect(origin: .zero,size: size)) }
            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                c.setStrokeColor((stroke.white ? UIColor.white : .black).cgColor); c.setLineWidth(stroke.width*min(size.width,size.height)); c.setLineCap(.round); c.setLineJoin(.round)
                c.beginPath(); c.move(to: CGPoint(x: first.x*size.width,y: first.y*size.height))
                for p in stroke.points.dropFirst() { c.addLine(to: CGPoint(x: p.x*size.width,y: p.y*size.height)) }; c.strokePath()
            }
        }
    }
}

private struct DevelopTransformCanvas: View {
    let image: UIImage?
    @Binding var effect: DevelopEffect
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var origin: [String:Double]?
    @State private var startScale: Double?
    @State private var startRotation: Double?
    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .scaleEffect(x: effect.value("scale")*(effect.value("flipX") >= 0.5 ? -1 : 1),y: effect.value("scale")*(effect.value("flipY") >= 0.5 ? -1 : 1))
                        .rotationEffect(.degrees(effect.value("rotation")))
                        .offset(x: effect.value("x")*g.size.width,y: effect.value("y")*g.size.height)
                }
                GridOverlay().stroke(.white.opacity(0.2),lineWidth: 0.5).allowsHitTesting(false)
            }.clipped().clipShape(RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
                .gesture(DragGesture().onChanged { v in
                    if origin == nil { origin = effect.values }
                    effect.values["x"] = min(1,max(-1,(origin?["x"] ?? 0)+v.translation.width/g.size.width))
                    effect.values["y"] = min(1,max(-1,(origin?["y"] ?? 0)+v.translation.height/g.size.height))
                }.onEnded { _ in origin = nil })
                .simultaneousGesture(MagnificationGesture().onChanged { v in
                    if startScale == nil { startScale = effect.value("scale") }
                    effect.values["scale"] = min(3,max(0.05,(startScale ?? 1)*v))
                }.onEnded { _ in startScale = nil })
                .simultaneousGesture(RotationGesture().onChanged { angle in
                    if startRotation == nil { startRotation = effect.value("rotation") }
                    effect.values["rotation"] = min(180,max(-180,(startRotation ?? 0)+angle.degrees))
                }.onEnded { _ in startRotation = nil })
        }.onChange(of: origin != nil || startScale != nil || startRotation != nil) { onEditingChanged($0) }.onDisappear { onEditingChanged(false) }
    }
}
