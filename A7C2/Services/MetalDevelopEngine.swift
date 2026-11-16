import CoreImage
import Metal
import MetalPetal
import simd

/// Actor-confined, lazy MetalPetal effect graph. Mutable filter instances are
/// created per graph; only the expensive rendering context is reused.
final class MetalDevelopEngine {
    let context: MTIContext
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private var customModes: [String: MTIBlendMode] = [:]
    private var spatialScale: CGFloat = 1
    init(device: MTLDevice) throws {
        let options = MTIContextOptions(); options.workingPixelFormat = .rgba16Float
        context = try MTIContext(device: device, options: options)
    }

    func apply(_ input: CIImage, effects: [DevelopEffect], spatialScale: CGFloat = 1) throws -> CIImage {
        guard effects.contains(where: { $0.enabled }) else { return input }
        self.spatialScale = spatialScale
        var current = metalImage(input)
        let active = effects.filter { $0.enabled && $0.mix > 0 }
        var index = 0
        while index < active.count {
            let effect = active[index]
            try Task.checkCancellation(); try effect.validate()
            let before = current
            if effect.kind == .layer && effect.mix == 1 && effect.blendMode != .colorLookup {
                let batch = Array(active[index...].prefix { $0.kind == .layer && $0.mix == 1 && $0.blendMode != .colorLookup })
                if batch.count > 1 {
                    current = try composeLayers(batch, background: before); index += batch.count; continue
                }
            }
            current = try output(effect, input: before)
            if let name = effect.mask, ![DevelopEffectKind.layer,.maskBlend,.lensBlur].contains(effect.kind) {
                guard current.dimensions == before.dimensions else { throw CubeError.invalid("尺寸改变的效果不能使用蒙版混合。") }
                let f = MTIBlendWithMaskFilter(); f.inputBackgroundImage = before; f.inputImage = current
                f.inputMask = MTIMask(content: try fitAsset(name,size: before.size),component: .red,mode: effect.invertMask ? .oneMinusMaskValue : .normal)
                current = try require(f.outputImage,effect)
            }
            if effect.mix < 1 {
                guard current.dimensions == before.dimensions else { throw CubeError.invalid("裁剪或尺寸变换不能使用部分混合，请将效果强度设为 100%。") }
                let amount = effect.mix
                current = MTICoreImageKernel.image(byProcessing: [before,current],using: { images in
                    images[0].applyingFilter("CIDissolveTransition",parameters: [kCIInputTargetImageKey: images[1],kCIInputTimeKey: amount])
                },colorSpace: space,outputDimensions: before.dimensions,outputPixelFormat: .rgba16Float,outputAlphaType: .nonPremultiplied)
            }
            index += 1
        }
        try Task.checkCancellation()
        return try context.makeCIImage(from: current,options: MTICIImageCreationOptions(colorSpace: space,flipped: true))
    }

    private func require(_ image: MTIImage?, _ e: DevelopEffect) throws -> MTIImage {
        guard let image else { throw CubeError.invalid("无法生成效果：\(e.title)。请检查输入图片及参数。") }; return image
    }
    private func unary(_ filter: MTIUnaryFilter, input: MTIImage, effect: DevelopEffect) throws -> MTIImage {
        filter.inputImage = input; filter.outputPixelFormat = .rgba16Float
        return try require(filter.outputImage, effect)
    }
    private func output(_ e: DevelopEffect, input: MTIImage) throws -> MTIImage {
        let v = e.value
        let size = input.size
        let radius = Float(min(size.width, size.height) * v("radius") / 100)
        switch e.kind {
        case .colorMatrix:
            let f = MTIColorMatrixFilter(); let m = e.matrix.map(Float.init)
            f.colorMatrix = MTIColorMatrix(matrix: simd_float4x4(columns: (
                SIMD4(m[0],m[1],m[2],m[3]), SIMD4(m[5],m[6],m[7],m[8]),
                SIMD4(m[10],m[11],m[12],m[13]), SIMD4(m[15],m[16],m[17],m[18]))), bias: SIMD4(m[4],m[9],m[14],m[19]))
            return try unary(f, input: input, effect: e)
        case .opacity: let f = MTIOpacityFilter(); f.opacity = Float(v("amount")); return try unary(f, input: input, effect: e)
        case .exposure: let f = MTIExposureFilter(); f.exposure = Float(v("amount")); return try unary(f, input: input, effect: e)
        case .saturation: let f = MTISaturationFilter(); f.saturation = Float(v("amount")); return try unary(f, input: input, effect: e)
        case .brightness: let f = MTIBrightnessFilter(); f.brightness = Float(v("amount")); return try unary(f, input: input, effect: e)
        case .contrast: let f = MTIContrastFilter(); f.contrast = Float(v("amount")); return try unary(f, input: input, effect: e)
        case .invert: return try unary(MTIColorInvertFilter(), input: input, effect: e)
        case .vibrance:
            let f = MTIVibranceFilter(); f.amount = Float(v("amount")); f.avoidsSaturatingSkinTones = v("skin") >= 0.5
            return try unary(f, input: input, effect: e)
        case .rgbCurves:
            let f = MTIRGBToneCurveFilter(); f.inputImage = input
            func points(_ index: Int) -> [MTIVector] { e.curves[index].enumerated().map { MTIVector(value: SIMD2<Float>(Float($0.offset)/4, Float($0.element))) } }
            f.rgbCompositeControlPoints = points(0); f.redControlPoints = points(1); f.greenControlPoints = points(2); f.blueControlPoints = points(3)
            return try require(f.outputImage, e)
        case .colorLookup:
            guard let name = e.asset else { throw CubeError.invalid("请导入颜色查找图（例如 512×512 PNG）。") }
            let lookup = try asset(name)
            if lookup.size == CGSize(width: 512,height: 512) {
                let kernel = MTIRenderPipelineKernel(vertexFunctionDescriptor: MTIFunctionDescriptor(name: MTIFilterPassthroughVertexFunctionName),fragmentFunctionDescriptor: MTIFunctionDescriptor(name: "a7GPUImageLookup",libraryURL: MTIDefaultLibraryURLForBundle(Bundle.main)))
                return kernel.apply(to: [input,lookup],parameters: ["intensity": Float(v("amount"))],outputDimensions: input.dimensions,outputPixelFormat: .rgba16Float)
            }
            let f = MTIColorLookupFilter(); f.inputImage = input; f.inputColorLookupTable = lookup; f.intensity = Float(v("amount"))
            return try require(f.outputImage, e)
        case .layer, .maskBlend, .chromaKey:
            guard let name = e.asset else { throw CubeError.invalid("请先为“\(e.title)”选择前景图片。") }
            if e.blendMode == .colorLookup && e.kind == .layer {
                let lut = try asset(name)
                guard lut.size == CGSize(width: 512, height: 512) else { throw CubeError.invalid("ColorLookup512×512 混合要求 512×512 的查找图。") }
                let f = MTIBlendFilter(blendMode: .colorLookup512x512); f.inputBackgroundImage = input; f.inputImage = lut; f.intensity = Float(v("opacity"))
                var result = try require(f.outputImage, e)
                if let name = e.mask {
                    let maskFilter = MTIBlendWithMaskFilter(); maskFilter.inputBackgroundImage = input; maskFilter.inputImage = result
                    maskFilter.inputMask = MTIMask(content: try fitAsset(name,size: size),component: .red,mode: e.invertMask ? .oneMinusMaskValue : .normal)
                    result = try require(maskFilter.outputImage,e)
                }
                return result
            }
            let foreground = try fitAsset(name, size: size, e: e)
            if e.kind == .chromaKey {
                let f = MTIChromaKeyBlendFilter(); f.inputBackgroundImage = input; f.inputImage = foreground
                f.color = MTIColor(red: Float(v("red")), green: Float(v("green")), blue: Float(v("blue")), alpha: 1)
                f.thresholdSensitivity = Float(v("threshold")); f.smoothing = Float(v("smoothing"))
                return try require(f.outputImage, e)
            }
            let blend = MTIBlendFilter(blendMode: try blendMode(e)); blend.inputBackgroundImage = input; blend.inputImage = foreground
            blend.intensity = Float(v("opacity")); var result = try require(blend.outputImage, e)
            if let mask = e.mask {
                let f = MTIBlendWithMaskFilter(); f.inputBackgroundImage = input; f.inputImage = result
                f.inputMask = MTIMask(content: try fitAsset(mask, size: size), component: .red, mode: e.invertMask ? .oneMinusMaskValue : .normal)
                result = try require(f.outputImage, e)
            } else if e.kind == .maskBlend { throw CubeError.invalid("请为蒙版混合选择蒙版图片（白色显示、黑色隐藏）。") }
            return result
        case .transform:
            return try ci(input) { image in
                let rect = image.extent, cx = rect.midX, cy = rect.midY
                let sx = v("scale") * (v("flipX") >= 0.5 ? -1 : 1), sy = v("scale") * (v("flipY") >= 0.5 ? -1 : 1)
                let t = CGAffineTransform(translationX: -cx, y: -cy).concatenating(CGAffineTransform(scaleX: sx, y: sy))
                    .concatenating(CGAffineTransform(rotationAngle: -v("rotation") * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: cx + v("x")*rect.width, y: cy - v("y")*rect.height))
                return image.transformed(by: t).composited(over: CIImage(color: .clear).cropped(to: rect)).cropped(to: rect)
            }
        case .crop:
            return try ci(input) { image in
                let r = image.extent
                let w = min(v("width"), 1-v("x")), h = min(v("height"), 1-v("y"))
                let rect = CGRect(x: r.minX + v("x")*r.width, y: r.minY + (1-v("y")-h)*r.height, width: max(1, (w*r.width).rounded()), height: max(1, (h*r.height).rounded())).integral.intersection(r)
                return image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            }
        case .pixelate: let f = MTIPixellateFilter(); f.scale = CGSize(width: max(1, Double(radius)), height: max(1, Double(radius))); return try unary(f, input: input, effect: e)
        case .convolution:
            let f = MTIMPSConvolutionFilter(kernelWidth: 3, kernelHeight: 3, weights: e.matrix.map(Float.init)); f.bias = Float(v("bias"))
            return try unary(f, input: input, effect: e)
        case .gaussian:
            if radius <= 0 { return input }; let f = MTIMPSGaussianBlurFilter(); f.radius = radius; return try unary(f, input: input, effect: e)
        case .definition: let f = MTIMPSDefinitionFilter(); f.intensity = Float(v("amount")); return try unary(f, input: input, effect: e)
        case .sobel:
            let f = MTIMPSSobelFilter(); f.colorMode = MTIMPSSobelColorMode(rawValue: UInt(v("mode").rounded())) ?? .auto
            return try unary(f, input: input, effect: e)
        case .unsharp:
            let f = MTIMPSUnsharpMaskFilter(); f.radius = max(0.1, radius); f.scale = Float(v("amount")); f.threshold = Float(v("threshold"))
            return try unary(f, input: input, effect: e)
        case .boxBlur:
            if radius <= 0 { return input }; let f = MTIMPSBoxBlurFilter(); let n = Int32(max(1, Int(radius)*2+1)); f.size = SIMD2(n,n)
            return try unary(f, input: input, effect: e)
        case .skinSmoothing:
            guard MTIHighPassSkinSmoothingFilter.isSupported(on: context.device) else { throw CubeError.invalid("当前设备不支持 MetalPetal 高通皮肤平滑。") }
            let f = MTIHighPassSkinSmoothingFilter(); f.inputImage = input; f.amount = Float(v("amount")); f.radius = max(0.1, radius)
            return try require(f.outputImage, e)
        case .clahe:
            let f = MTICLAHEFilter(); f.clipLimit = Float(v("clip")); let n = UInt(v("tiles").rounded()); f.tileGridSize = MTICLAHESize(width: n, height: n)
            return try unary(f, input: input, effect: e)
        case .lensBlur:
            if radius <= 0 { return input }; let f = MTIHexagonalBokehBlurFilter(); f.inputImage = input
            f.radius = radius; f.brightness = Float(v("brightness")); f.angle = Float(v("angle") * .pi / 180)
            if let mask = e.mask { f.inputMask = MTIMask(content: try fitAsset(mask, size: size), component: .red, mode: e.invertMask ? .oneMinusMaskValue : .normal) }
            return try require(f.outputImage, e)
        case .surfaceBlur: return surfaceBlur(input, radius: max(1, Int(radius.rounded())), threshold: Float(v("threshold")))
        case .bulge:
            let f = MTIBulgeDistortionFilter(); f.radius = radius; f.scale = Float(v("amount")); f.center = SIMD2(Float(v("x")*size.width), Float(v("y")*size.height))
            return try unary(f, input: input, effect: e)
        case .colorHalftone:
            let f = MTIColorHalftoneFilter(); f.scale = max(1, radius); let a = Float(v("angle") * .pi / 180)
            f.angles = SIMD4(a, a+Float.pi/3, a+Float.pi*2/3, 0); return try unary(f, input: input, effect: e)
        case .dotScreen:
            let f = MTIDotScreenFilter(); f.scale = max(1, radius); f.angle = Float(v("angle") * .pi / 180); return try unary(f, input: input, effect: e)
        case .roundCorners:
            let f = MTIRoundCornerFilter(); f.cornerRadius = MTICornerRadius(radius); f.cornerCurve = v("continuous") >= 0.5 ? .continuous : .circular
            return try unary(f, input: input, effect: e)
        case .coreImage: return try generic(e, input: input)
        case .colorGrading: return try ci(input) { image in try DevelopColorGrading.apply(image, effect: e) }
        }
    }

    private func ci(_ input: MTIImage, transform: @escaping (CIImage) throws -> CIImage) throws -> MTIImage {
        let placeholder = CIImage(color: .black).cropped(to: input.extent)
        let extent = try transform(placeholder).extent
        guard extent.width.isFinite, extent.height.isFinite, extent.width > 0, extent.height > 0, extent.width*extent.height <= 120_000_000 else { throw CubeError.invalid("滤镜输出尺寸无效或过大。") }
        return MTICoreImageKernel.image(byProcessing: [input], using: { images in try transform(images[0]).cropped(to: extent) }, colorSpace: space,
                                       outputDimensions: MTITextureDimensions(cgSize: extent.size), outputPixelFormat: .rgba16Float, outputAlphaType: .nonPremultiplied)
    }
    private func asset(_ name: String) throws -> MTIImage {
        let url = try DevelopAssets.url(for: name)
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw CubeError.invalid("无法解码图层或蒙版素材。") }
        return metalImage(image)
    }
    private func metalImage(_ image: CIImage) -> MTIImage {
        let options = MTICIImageRenderingOptions(destinationPixelFormat: .rgba16Float,colorSpace: space,flipped: true)
        return MTIImage(ciImage: image,isOpaque: false,options: options).unpremultiplyingAlpha()
    }
    private func fitAsset(_ name: String, size: CGSize, e: DevelopEffect? = nil) throws -> MTIImage {
        let input = try asset(name)
        return try ci(input) { image in
            let scale = min(size.width/image.extent.width, size.height/image.extent.height) * (e?.values["scale"] ?? 1)
            let center = CGPoint(x: size.width/2 + (e?.value("x") ?? 0)*size.width, y: size.height/2 - (e?.value("y") ?? 0)*size.height)
            let t = CGAffineTransform(translationX: -image.extent.midX, y: -image.extent.midY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(rotationAngle: -(e?.value("rotation") ?? 0) * .pi/180))
                .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            let canvas = CGRect(origin: .zero,size: size)
            return image.transformed(by: t).composited(over: CIImage(color: .clear).cropped(to: canvas)).cropped(to: canvas)
        }
    }
    private func composeLayers(_ effects: [DevelopEffect], background: MTIImage) throws -> MTIImage {
        var layers: [MTILayer] = []
        for e in effects {
            try e.validate()
            guard let name = e.asset else { throw CubeError.invalid("请先选择图层图片。") }
            let content = try asset(name), size = background.size
            let ratio = min(size.width/content.size.width,size.height/content.size.height) * e.value("scale")
            let mask = try e.mask.map { MTIMask(content: try fitAsset($0,size: size),component: .red,mode: e.invertMask ? .oneMinusMaskValue : .normal) }
            layers.append(MTILayer(content: content,contentRegion: content.extent,compositingMask: mask,layoutUnit: .pixel,
                                   position: CGPoint(x: size.width*(0.5+e.value("x")),y: size.height*(0.5+e.value("y"))),
                                   size: CGSize(width: content.size.width*ratio,height: content.size.height*ratio),rotation: Float(e.value("rotation") * .pi/180),
                                   opacity: Float(e.value("opacity")),blendMode: try blendMode(e)))
        }
        let filter = MTIMultilayerCompositingFilter(); filter.inputBackgroundImage = background; filter.layers = layers
        return try require(filter.outputImage,effects[0])
    }

    private func blendMode(_ e: DevelopEffect) throws -> MTIBlendMode {
        if e.blendMode != .custom { return MTIBlendMode(rawValue: e.blendMode.rawValue) }
        if let mode = customModes[e.formula] { return mode }
        // Compile first so invalid user formulas throw a visible compiler error.
        let testSource = "#include <metal_stdlib>\nusing namespace metal;\n" + e.formula
        _ = try context.device.makeLibrary(source: testSource, options: nil)
        let mode = MTIBlendMode(rawValue: "A7C2Custom-" + UUID().uuidString)
        MTIBlendModes.registerBlendMode(mode, with: MTIBlendFunctionDescriptors(blendFormula: e.formula)); customModes[e.formula] = mode
        return mode
    }
    private func surfaceBlur(_ input: MTIImage, radius: Int, threshold: Float) -> MTIImage {
        let constants = MTLFunctionConstantValues(); var r = Int32(radius)
        constants.setConstantValue(&r, type: .int, index: 0)
        let fragment = MTIFunctionDescriptor(name: "metalpetal::surfaceblur::mtiSurfaceBlur", constantValues: constants, libraryURL: MTIDefaultLibraryURLForBundle(Bundle.main))
        let kernel = MTIRenderPipelineKernel(vertexFunctionDescriptor: MTIFunctionDescriptor(name: MTIFilterPassthroughVertexFunctionName), fragmentFunctionDescriptor: fragment)
        let sigma = Float(radius), count = radius*2-1
        let weights: [Float] = (0..<count).map { i in let x = Float(i-radius+1); return exp(-x*x/(2*sigma*sigma)) / sqrt(2*Float.pi*sigma*sigma) }
        return kernel.apply(to: input, parameters: ["weights": MTIVector(values: weights), "bsigma": max(0.0001, threshold/255*2)], outputPixelFormat: .rgba16Float)
    }
    private func generic(_ e: DevelopEffect, input: MTIImage) throws -> MTIImage {
        guard let name = e.filterName, CIFilter(name: name) != nil else { throw CubeError.invalid("Core Image 滤镜不可用。") }
        let pixelScale = spatialScale
        return try ci(input) { image in
            let filter = CIFilter(name: name)!; filter.setDefaults()
            if filter.inputKeys.contains(kCIInputImageKey) { filter.setValue(image, forKey: kCIInputImageKey) }
            for (key, value) in e.inputs where filter.inputKeys.contains(key) {
                let object = try CoreImageCatalog.object(value, extent: image.extent, spatialScale: pixelScale)
                if key == "inputCubeData", let bytes = object as? Data {
                    let n = Int(e.inputs["inputCubeDimension"]?.values.first ?? 2)
                    guard (2...64).contains(n), bytes.count == n*n*n*4*4 else { throw CubeError.invalid("ColorCube 数据长度必须与 2–64 阶浮点 RGBA 色表一致，请使用专用 LUT 工具或导入原始色表数据。") }
                }
                filter.setValue(object, forKey: key)
            }
            guard let output = filter.outputImage else { throw CubeError.invalid("\(name) 缺少必要输入，请补齐图片或参数。") }
            let rect = output.extent
            if rect.isInfinite || rect.isEmpty || !rect.width.isFinite || !rect.height.isFinite { return output.cropped(to: image.extent) }
            return output.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        }
    }
}
