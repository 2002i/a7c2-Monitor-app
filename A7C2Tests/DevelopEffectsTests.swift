import XCTest
import UIKit
import CoreImage
import ImageIO
import Metal
@testable import A7C2

final class DevelopEffectsTests: XCTestCase {
    private func image(_ color: UIColor? = nil, size: CGSize = CGSize(width: 160,height: 96)) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size,format: format).image { renderer in
            if let color { color.setFill(); renderer.fill(CGRect(origin: .zero,size: size)); return }
            for i in 0..<16 {
                UIColor(red: CGFloat(i)/20+0.1,green: 0.6-CGFloat(i)/40,blue: 0.2+CGFloat(i%3)/6,alpha: 1).setFill()
                renderer.fill(CGRect(x: CGFloat(i)*size.width/16,y: 0,width: size.width/16,height: size.height))
            }
        }
    }
    private func rgba(_ image: UIImage, x: CGFloat = 0.5, y: CGFloat = 0.5) throws -> [Double] {
        let cg = try XCTUnwrap(image.cgImage); var data = [UInt8](repeating: 0,count: 4)
        let context = try XCTUnwrap(CGContext(data: &data,width: 1,height: 1,bitsPerComponent: 8,bytesPerRow: 4,space: CGColorSpace(name: CGColorSpace.sRGB)!,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: -x*CGFloat(cg.width),y: -y*CGFloat(cg.height))
        context.draw(cg,in: CGRect(x: 0,y: 0,width: cg.width,height: cg.height))
        return data.map { Double($0)/255 }
    }
    private func asset(_ image: UIImage) throws -> String { try DevelopAssets.storePNG(XCTUnwrap(image.pngData())) }
    private func cleanup(_ names: [String]) { for name in names { if let url = try? DevelopAssets.url(for: name) { try? FileManager.default.removeItem(at: url) } } }
    private func identityLookup() throws -> UIImage {
        let n = 512; var bytes = [UInt8](repeating: 255,count: n*n*4)
        for b in 0..<64 { for g in 0..<64 { for r in 0..<64 {
            let x = (b%8)*64+r,y = (b/8)*64+g,p = (y*n+x)*4
            bytes[p] = UInt8(Double(r)*255/63); bytes[p+1] = UInt8(Double(g)*255/63); bytes[p+2] = UInt8(Double(b)*255/63)
        } } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let cg = try XCTUnwrap(CGImage(width: n,height: n,bitsPerComponent: 8,bitsPerPixel: 32,bytesPerRow: n*4,space: CGColorSpace(name: CGColorSpace.sRGB)!,bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),provider: provider,decode: nil,shouldInterpolate: true,intent: .defaultIntent))
        return UIImage(cgImage: cg)
    }
    private func requireMetal() throws { if MTLCreateSystemDefaultDevice() == nil { throw XCTSkip("当前测试环境没有 Metal 设备。") } }

    func testEveryDedicatedEffectRendersAndExportsFullSize() async throws {
        try requireMetal()
        let renderer = PhotoDevelopRenderer(); let sample = image(); _ = try await renderer.loadSample(sample)
        let overlay = try asset(image(.red)), mask = try asset(image(.white)), lookup = try asset(identityLookup())
        defer { cleanup([overlay,mask,lookup]) }
        for kind in DevelopEffectKind.allCases {
            var effect = DevelopEffect(kind)
            switch kind {
            case .layer, .maskBlend, .chromaKey: effect.asset = overlay; effect.mask = mask
            case .colorLookup: effect.asset = lookup
            case .colorGrading: effect.grading[1] = [220,35,4]
            case .coreImage: effect = CoreImageCatalog.effect("CIColorInvert")
            case .rgbCurves: effect.curves[1][2] = 0.65
            default: break
            }
            var recipe = PhotoDevelopRecipe(); recipe.effects = [effect]
            do {
                let preview = try await renderer.preview(recipe: recipe,cube: nil)
                XCTAssertEqual(preview.cgImage?.width,160,"\(kind)"); XCTAssertEqual(preview.cgImage?.height,96,"\(kind)")
                let data = try await renderer.export(recipe: recipe,cube: nil,format: .png)
                let output = try XCTUnwrap(UIImage(data: data))
                XCTAssertEqual(output.cgImage?.width,160,"\(kind)"); XCTAssertEqual(output.cgImage?.height,96,"\(kind)")
            } catch { XCTFail("\(kind.title) failed: \(error)") }
        }
    }

    func testEveryBlendModeAndCustomMetalFormulaRenders() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image(UIColor(red: 0.3,green: 0.5,blue: 0.7,alpha: 1)))
        let overlay = try asset(image(UIColor(red: 0.8,green: 0.3,blue: 0.2,alpha: 1))), lookup = try asset(identityLookup())
        defer { cleanup([overlay,lookup]) }
        for mode in DevelopBlendMode.allCases {
            var effect = DevelopEffect(.layer); effect.asset = mode == .colorLookup ? lookup : overlay; effect.blendMode = mode
            effect.formula = "float4 blend(float4 backdrop, float4 source) { return float4(backdrop.rgb*source.rgb, 1.0); }"
            var recipe = PhotoDevelopRecipe(); recipe.effects = [effect]
            do {
                let output = try await renderer.preview(recipe: recipe,cube: nil)
                let pixel = try rgba(output); XCTAssertTrue(pixel.allSatisfy(\.isFinite),mode.title)
                XCTAssertGreaterThan(pixel[3],0.98,mode.title)
            } catch { XCTFail("Blend \(mode.title): \(error)") }
        }
    }

    func testGPUImage512LookupKeepsIdentityAndAlpha() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer()
        let loaded = try await renderer.loadSample(image(UIColor(red: 0.25,green: 0.60,blue: 0.18,alpha: 1)))
        let lookup = try asset(identityLookup()); defer { cleanup([lookup]) }
        var e = DevelopEffect(.colorLookup); e.asset = lookup; var recipe = PhotoDevelopRecipe(); recipe.effects = [e]
        let output = try rgba(await renderer.preview(recipe: recipe,cube: nil)), baseline = try rgba(loaded.preview)
        for c in 0..<4 { XCTAssertEqual(output[c],baseline[c],accuracy: 0.035) }
    }

    func testMaskWhiteShowsForegroundAndBlackKeepsBackground() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image(.green))
        let red = try asset(image(.red)), white = try asset(image(.white)), black = try asset(image(.black))
        defer { cleanup([red,white,black]) }
        var effect = DevelopEffect(.maskBlend); effect.asset = red; effect.mask = white
        var recipe = PhotoDevelopRecipe(); recipe.effects = [effect]
        var pixel = try rgba(await renderer.preview(recipe: recipe,cube: nil)); XCTAssertGreaterThan(pixel[0],0.95); XCTAssertLessThan(pixel[1],0.03)
        recipe.effects?[0].mask = black
        pixel = try rgba(await renderer.preview(recipe: recipe,cube: nil)); XCTAssertLessThan(pixel[0],0.03); XCTAssertGreaterThan(pixel[1],0.95)
        recipe.effects?[0].invertMask = true
        pixel = try rgba(await renderer.preview(recipe: recipe,cube: nil)); XCTAssertGreaterThan(pixel[0],0.95)
    }

    func testCropChangesActualExportDimensionsAndTIFFDepth() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image())
        var crop = DevelopEffect(.crop); crop.values["x"] = 0.25; crop.values["y"] = 0.25; crop.values["width"] = 0.5; crop.values["height"] = 0.5
        var recipe = PhotoDevelopRecipe(); recipe.effects = [crop]
        for format in PhotoExportFormat.allCases {
            let data = try await renderer.export(recipe: recipe,cube: nil,format: format)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil)), cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
            XCTAssertEqual(cg.width,80); XCTAssertEqual(cg.height,48)
            if format == .tiff { XCTAssertEqual(cg.bitsPerComponent,16) }
        }
    }

    func testOpacityPNGPreservesAlphaAndJPEGFlattensOnWhite() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image(.red))
        var effect = DevelopEffect(.opacity); effect.values["amount"] = 0.5; var recipe = PhotoDevelopRecipe(); recipe.effects = [effect]
        let png = try await renderer.export(recipe: recipe,cube: nil,format: .png)
        let alpha = try rgba(XCTUnwrap(UIImage(data: png)))
        XCTAssertEqual(alpha[3],0.5,accuracy: 0.03)
        let jpeg = try await renderer.export(recipe: recipe,cube: nil,format: .jpeg)
        let flattened = try rgba(XCTUnwrap(UIImage(data: jpeg)))
        XCTAssertGreaterThan(flattened[3],0.98); XCTAssertGreaterThan(flattened[1],0.4)
    }

    func testEffectOrderEnableAndMixChangeActualPixels() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image(UIColor(white: 0.25,alpha: 1)))
        var exposure = DevelopEffect(.exposure); exposure.values["amount"] = 1
        let invert = DevelopEffect(.invert); var recipe = PhotoDevelopRecipe(); recipe.effects = [exposure,invert]
        let first = try rgba(await renderer.preview(recipe: recipe,cube: nil))
        recipe.effects = [invert,exposure]; let second = try rgba(await renderer.preview(recipe: recipe,cube: nil))
        XCTAssertGreaterThan(abs(first[0]-second[0]),0.1)
        recipe.effects = [exposure]; recipe.effects?[0].enabled = false
        let disabled = try rgba(await renderer.preview(recipe: recipe,cube: nil)); XCTAssertEqual(disabled[0],0.25,accuracy: 0.03)
        recipe.effects?[0].enabled = true; recipe.effects?[0].mix = 0
        let zero = try rgba(await renderer.preview(recipe: recipe,cube: nil)); XCTAssertEqual(zero[0],disabled[0],accuracy: 0.02)
    }

    func testCoreImageCatalogCoversAllDeclaredInputClasses() {
        XCTAssertGreaterThan(CoreImageCatalog.names.count,150)
        let unsupported = CoreImageCatalog.names.flatMap { name in CoreImageCatalog.unsupportedInputs(for: name).map { name+"."+$0 } }
        XCTAssertEqual(unsupported,[],"Every current SDK parameter class needs an input adapter")
    }

    func testGenericCoreImageGeneratorAndAffineTransform() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image())
        var recipe = PhotoDevelopRecipe(); recipe.effects = [CoreImageCatalog.effect("CIQRCodeGenerator")]
        let generated = try await renderer.preview(recipe: recipe,cube: nil)
        XCTAssertGreaterThan(generated.size.width,10)
        var affine = CoreImageCatalog.effect("CIAffineTransform"); affine.inputs["inputTransform"] = .init(kind: .transform,values: [0.5,0,0,0.5,0,0])
        recipe.effects = [affine]
        let transformed = try await renderer.preview(recipe: recipe,cube: nil); XCTAssertEqual(transformed.cgImage?.width,80); XCTAssertEqual(transformed.cgImage?.height,48)
    }

    func testMalformedResourcesAndShaderProduceErrors() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image())
        var recipe = PhotoDevelopRecipe(); recipe.effects = [DevelopEffect(.layer)]
        do { _ = try await renderer.preview(recipe: recipe,cube: nil); XCTFail("Missing asset must fail") } catch { }
        let red = try asset(image(.red)); defer { cleanup([red]) }
        var custom = DevelopEffect(.layer); custom.asset = red; custom.blendMode = .custom; custom.formula = "this is not valid metal"
        recipe.effects = [custom]
        do { _ = try await renderer.preview(recipe: recipe,cube: nil); XCTFail("Bad Metal must fail") } catch { }
        XCTAssertThrowsError(try DevelopAssets.url(for: "../outside.png"))
        var matrix = DevelopEffect(.colorMatrix); matrix.matrix = [1]
        XCTAssertThrowsError(try matrix.validate())
        var vector = CoreImageCatalog.effect("CIVignetteEffect"); vector.inputs["inputCenter"] = .init(kind: .vector,values: [])
        XCTAssertThrowsError(try vector.validate())
    }

    @MainActor func testTemplatePackagesRestoreAssetsRecipeAndLookup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try asset(image(.red)), mask = try asset(image(.white)); var cleanupNames = [source,mask]
        defer { cleanup(cleanupNames) }
        var effect = DevelopEffect(.layer); effect.asset = source; effect.mask = mask; effect.blendMode = .softLight
        var recipe = PhotoDevelopRecipe(); recipe.effects = [effect]; recipe.adjustments.exposure = 0.4
        let library = DevelopTemplates(directory: root)
        let template = try library.save(recipe,name: "Reusable Look",thumbnail: image())
        let restored = try library.load(template.url)
        let loaded = try XCTUnwrap(restored.effects?.first); cleanupNames += [loaded.asset,loaded.mask].compactMap { $0 }
        XCTAssertNotEqual(loaded.asset,source); XCTAssertEqual(loaded.blendMode,.softLight)
        XCTAssertEqual(restored.adjustments.exposure,0.4)
        XCTAssertEqual(try Data(contentsOf: DevelopAssets.url(for: XCTUnwrap(loaded.asset))),try Data(contentsOf: DevelopAssets.url(for: source)))
        let exported = try library.export(template); defer { PhotoLibrary.removeExportCopy(at: exported) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.appendingPathComponent("manifest.json").path))
        try library.remove(template); XCTAssertTrue(library.items.isEmpty)
    }
    func testMatrixRowsRGBCurveAndColorWheelsChangeTheIntendedChannels() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer()
        let original = try await renderer.loadSample(image(UIColor(red: 0.25,green: 0.6,blue: 0.2,alpha: 1)))
        let baseline = try rgba(original.preview)
        var matrix = DevelopEffect(.colorMatrix)
        matrix.matrix = [0.2126,0.7152,0.0722,0,0, 0.2126,0.7152,0.0722,0,0, 0.2126,0.7152,0.0722,0,0, 0,0,0,1,0]
        var recipe = PhotoDevelopRecipe(); recipe.effects = [matrix]
        let gray = try rgba(await renderer.preview(recipe: recipe,cube: nil))
        XCTAssertEqual(gray[0],gray[1],accuracy: 0.02); XCTAssertEqual(gray[1],gray[2],accuracy: 0.02)
        var curve = DevelopEffect(.rgbCurves); curve.curves[1][1] = 0.55
        recipe.effects = [curve]
        let redLifted = try rgba(await renderer.preview(recipe: recipe,cube: nil))
        XCTAssertGreaterThan(redLifted[0],baseline[0]+0.15); XCTAssertEqual(redLifted[1],baseline[1],accuracy: 0.025)
        var grade = DevelopEffect(.colorGrading); grade.grading[1] = [240,100,0]
        recipe.effects = [grade]
        let blueLifted = try rgba(await renderer.preview(recipe: recipe,cube: nil))
        XCTAssertGreaterThan(blueLifted[2],baseline[2]+0.03)
        let copy = try JSONDecoder().decode(PhotoDevelopRecipe.self,from: JSONEncoder().encode(recipe)); XCTAssertEqual(copy,recipe)
    }

    func testCoreImageDefaultsKeepCurvesWhiteBalanceGeometryAndCubeUnits() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); let loaded = try await renderer.loadSample(image())
        for name in ["CIToneCurve","CIColorCube","CICrop","CIPerspectiveTransform"] {
            var recipe = PhotoDevelopRecipe(); recipe.effects = [CoreImageCatalog.effect(name)]
            let result = try await renderer.preview(recipe: recipe,cube: nil)
            XCTAssertEqual(result.size,loaded.preview.size,name)
            XCTAssertLessThan(try imageDifference(result,loaded.preview),0.04,name)
        }
        let neutral = try XCTUnwrap(CoreImageCatalog.effect("CITemperatureAndTint").inputs["inputNeutral"])
        let vector = try XCTUnwrap(CoreImageCatalog.object(neutral,extent: CGRect(x: 0,y: 0,width: 160,height: 96),spatialScale: 0.5) as? CIVector)
        XCTAssertEqual(vector.x,6500)
    }

    func testNativeMultilayerMatchesSequentialLayersIncludingRotation() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image(.gray))
        let firstAsset = try asset(image()), secondAsset = try asset(image(.red)); defer { cleanup([firstAsset,secondAsset]) }
        var first = DevelopEffect(.layer); first.asset = firstAsset; first.values["rotation"] = 30; first.values["scale"] = 0.7
        var second = DevelopEffect(.layer); second.asset = secondAsset; second.values["scale"] = 0.35; second.values["x"] = 0.2; second.values["opacity"] = 0.6
        var recipe = PhotoDevelopRecipe(); recipe.effects = [first,second]
        let batched = try await renderer.preview(recipe: recipe,cube: nil)
        first.mix = 0.999999; recipe.effects = [first,second]
        let sequential = try await renderer.preview(recipe: recipe,cube: nil)
        XCTAssertLessThan(try imageDifference(batched,sequential),0.04)
        var opacity = DevelopEffect(.opacity); opacity.values["amount"] = 0.5; opacity.mix = 0.5
        recipe.effects = [opacity]
        let alpha = try rgba(await renderer.preview(recipe: recipe,cube: nil))
        XCTAssertEqual(alpha[3],0.75,accuracy: 0.03)
    }

    func testScaledPreviewMatchesFullResolutionMPSAndCoreImageEffects() async throws {
        try requireMetal(); let renderer = PhotoDevelopRenderer(); _ = try await renderer.loadSample(image(size: CGSize(width: 3200,height: 1920)))
        var gaussian = DevelopEffect(.gaussian); gaussian.values["radius"] = 0.5
        var crop = DevelopEffect(.crop); crop.values["width"] = 0.5; crop.values["height"] = 0.5
        for effect in [gaussian,CoreImageCatalog.effect("CIGaussianBlur")] {
            var recipe = PhotoDevelopRecipe(); recipe.effects = [effect,crop]
            let preview = try await renderer.preview(recipe: recipe,cube: nil)
            let bytes = try await renderer.export(recipe: recipe,cube: nil,format: .png)
            let full = try XCTUnwrap(UIImage(data: bytes))
            XCTAssertEqual(full.size.width,preview.size.width*2,accuracy: 2)
            let difference = try imageDifference(preview,full)
            XCTAssertLessThan(difference,0.04,effect.title)
        }
    }

    @MainActor func testPortableTemplateRestoresDeletedSourceAssetsAndLUT() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = try asset(image(.red)); let originalBytes = try Data(contentsOf: DevelopAssets.url(for: name))
        var cleanupNames = [name]; defer { cleanup(cleanupNames) }
        let source = root.appendingPathComponent(UUID().uuidString + ".cube")
        var text = "LUT_3D_SIZE 2\n"; for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(r) \(g) \(b)\n" } } }
        try text.write(to: source,atomically: true,encoding: .utf8)
        let luts = LUTLibrary(); let imported = try luts.importFile(source)
        var layer = DevelopEffect(.layer); layer.asset = name
        var recipe = PhotoDevelopRecipe(); recipe.effects = [layer]; recipe.lutFilename = imported.filename
        let templates = DevelopTemplates(directory: root.appendingPathComponent("Templates"))
        let template = try templates.save(recipe,name: "Portable",thumbnail: image())
        try FileManager.default.removeItem(at: DevelopAssets.url(for: name)); try luts.remove(imported)
        let restored = try templates.load(template.url)
        let newName = try XCTUnwrap(restored.effects?.first?.asset); cleanupNames.append(newName)
        XCTAssertEqual(try Data(contentsOf: DevelopAssets.url(for: newName)),originalBytes)
        let restoredLUT = try XCTUnwrap(LUTLibrary().files.first { $0.filename == restored.lutFilename })
        XCTAssertEqual(try String(contentsOf: restoredLUT.url),text); try LUTLibrary().remove(restoredLUT)
    }

    private func imageDifference(_ a: UIImage,_ b: UIImage) throws -> Double {
        func pixels(_ image: UIImage) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0,count: 32*24*4)
            // Normalize premultiplied / straight-alpha CGImage storage before
            // resampling, matching the representation used by saved exports.
            let source = try XCTUnwrap(CIImage(data: XCTUnwrap(image.pngData())))
            let scaled = source.applyingFilter("CILanczosScaleTransform",parameters: [kCIInputScaleKey: 24/source.extent.height,kCIInputAspectRatioKey: (32/source.extent.width)/(24/source.extent.height)])
            CIContext().render(scaled,toBitmap: &bytes,rowBytes: 32*4,bounds: CGRect(x: 0,y: 0,width: 32,height: 24),format: .RGBA8,colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return bytes
        }
        let x = try pixels(a), y = try pixels(b)
        var total: Double = 0
        for i in x.indices { total += Double(abs(Int(x[i])-Int(y[i])))/255.0 }
        return total/Double(x.count)
    }

}
