import CoreImage
import UIKit
import Vision
import CoreML
import AVFoundation

struct CoreImageInput: Identifiable {
    let key: String
    let title: String
    let value: DevelopParameter
    let range: ClosedRange<Double>
    var id: String { key }
}

enum CoreImageCatalog {
    private static let objectCache = NSCache<NSString, AnyObject>()
    static let names = CIFilter.filterNames(inCategories: nil).sorted()
    static func inputs(for name: String) -> [CoreImageInput] {
        guard let f = CIFilter(name: name) else { return [] }; f.setDefaults()
        return f.inputKeys.filter { $0 != kCIInputImageKey }.compactMap { key in
            guard let a = f.attributes[key] as? [String: Any], let cls = a[kCIAttributeClass] as? String else { return nil }
            let type = a[kCIAttributeType] as? String ?? ""
            let object = a[kCIAttributeDefault] ?? f.value(forKey: key)
            let minValue = (a[kCIAttributeSliderMin] as? NSNumber)?.doubleValue ?? (a[kCIAttributeMin] as? NSNumber)?.doubleValue ?? -10
            let maxValue = (a[kCIAttributeSliderMax] as? NSNumber)?.doubleValue ?? (a[kCIAttributeMax] as? NSNumber)?.doubleValue ?? 10
            let range = minValue.isFinite && maxValue.isFinite && minValue < maxValue ? minValue...maxValue : -10...10
            let value: DevelopParameter
            switch cls {
            case "NSNumber":
                let initial = (object as? NSNumber)?.doubleValue ?? max(0,range.lowerBound)
                let spatialKey = ["radius","width","height","distance","size","period"].contains { key.lowercased().contains($0) } || (key == "inputScale" && abs(initial) > 2)
                let pixels = type == kCIAttributeTypeDistance || (spatialKey && (range.upperBound > 8 || abs(initial) > 8))
                value = .init(kind: .number,values: [initial],text: pixels ? "pixels" : "")
            case "CIImage": value = .init(kind: .image)
            case "CIColor":
                let c = object as? CIColor ?? .white
                value = .init(kind: .color, values: [c.red, c.green, c.blue, c.alpha].map(Double.init))
            case "CIVector":
                let v = object as? CIVector
                let values = v.map { v in (0..<v.count).map { Double(v.value(at: $0)) } } ?? [0,0]
                if type == kCIAttributeTypePosition {
                    let corners: [String:[Double]] = ["inputTopLeft":[0,1],"inputTopRight":[1,1],"inputBottomRight":[1,0],"inputBottomLeft":[0,0]]
                    value = .init(kind: .vector,values: corners[key] ?? (key.lowercased().contains("center") ? [0.5,0.5] : values.map { $0/300 }),text: "relativePosition")
                } else if type == kCIAttributeTypeRectangle && (key == "inputExtent" || key == "inputRectangle" || v == nil) {
                    value = .init(kind: .vector,values: [0,0,1,1],text: "relativeRectangle")
                } else {
                    let offsetInPixels = type == kCIAttributeTypeOffset && name != "CIToneCurve" && name != "CITemperatureAndTint"
                    value = .init(kind: .vector,values: values,text: type == kCIAttributeTypeRectangle || offsetInPixels ? "pixelGeometry" : "")
                }
            case "NSValue", "NSAffineTransform": value = .init(kind: .transform, values: [1,0,0,1,0,0])
            case "NSData": value = .init(kind: .data, text: (object as? Data).map { "base64:" + $0.base64EncodedString() } ?? "A7C2")
            case "NSString": value = .init(kind: .text, text: (object as? String) ?? "A7C2")
            case "NSAttributedString": value = .init(kind: .attributedText, text: (object as? NSAttributedString)?.string ?? "A7C2")
            case "NSArray": value = .init(kind: .vectorArray, text: "0,0,300,300; 300,0,0,300")
            case "NSObject" where key.lowercased().contains("colorspace"): value = .init(kind: .colorSpace, text: "sRGB")
            case "CIBarcodeDescriptor": value = .init(kind: .barcode)
            case "MLModel": value = .init(kind: .model)
            case "AVCameraCalibrationData": value = .init(kind: .calibration)
            case "CGImageMetadataRef": value = .init(kind: .metadata)
            default: return nil
            }
            return CoreImageInput(key: key, title: a[kCIAttributeDisplayName] as? String ?? key, value: value, range: range)
        }
    }
    static func effect(_ name: String) -> DevelopEffect {
        var e = DevelopEffect(.coreImage); e.filterName = name
        e.inputs = Dictionary(uniqueKeysWithValues: inputs(for: name).filter { $0.value.kind != .image }.map { ($0.key, $0.value) })
        return e
    }
    static func unsupportedInputs(for name: String) -> [String] {
        guard let f = CIFilter(name: name) else { return [] }
        let supported = Set(inputs(for: name).map(\.key)).union([kCIInputImageKey])
        return f.inputKeys.filter { !supported.contains($0) }
    }
    static func object(_ p: DevelopParameter, extent: CGRect, spatialScale: CGFloat = 1) throws -> Any? {
        switch p.kind {
        case .number: return (p.values.first ?? 0) * (p.text == "pixels" ? spatialScale : 1)
        case .vector:
            var v = p.values.map { CGFloat($0) }
            if p.text == "relativePosition", v.count >= 2 { v[0] *= extent.width; v[1] *= extent.height }
            if p.text == "relativeRectangle", v.count == 4 { v[0] *= extent.width; v[1] *= extent.height; v[2] *= extent.width; v[3] *= extent.height }
            if p.text == "pixelGeometry" { v = v.map { $0 * spatialScale } }
            guard !v.isEmpty else { throw CubeError.invalid("向量不能为空。") }
            return v.withUnsafeBufferPointer { CIVector(values: $0.baseAddress!, count: v.count) }
        case .color:
            guard p.values.count == 4 else { throw CubeError.invalid("颜色必须包含 RGBA 四个数值。") }
            return CIColor(red: p.values[0], green: p.values[1], blue: p.values[2], alpha: p.values[3])
        case .transform:
            guard p.values.count == 6 else { throw CubeError.invalid("仿射变换需要六个数值。") }
            return NSValue(cgAffineTransform: CGAffineTransform(a: p.values[0], b: p.values[1], c: p.values[2], d: p.values[3], tx: p.values[4]*extent.width, ty: p.values[5]*extent.height))
        case .image:
            guard let name = p.asset, let image = CIImage(contentsOf: try DevelopAssets.url(for: name), options: [.applyOrientationProperty: true]) else { return nil }
            return image.transformed(by: CGAffineTransform(scaleX: spatialScale, y: spatialScale))
        case .data:
            if let name = p.asset { return try Data(contentsOf: DevelopAssets.url(for: name), options: .mappedIfSafe) }
            if p.text.hasPrefix("base64:") {
                guard let bytes = Data(base64Encoded: String(p.text.dropFirst(7))) else { throw CubeError.invalid("无效的 Base64 数据。") }; return bytes
            }
            return Data(p.text.utf8)
        case .text: return p.text
        case .attributedText: return NSAttributedString(string: p.text)
        case .vectorArray:
            return try p.text.split(separator: ";").map { row -> CIVector in
                let tokens = row.split(separator: ",")
                let components = tokens.compactMap { Double(String($0).trimmingCharacters(in: CharacterSet.whitespaces)) }
                guard !components.isEmpty, components.count == tokens.count, components.allSatisfy(\.isFinite) else { throw CubeError.invalid("向量格式为 x,y; x,y，每行用分号分隔。") }
                return components.map { CGFloat($0) }.withUnsafeBufferPointer { CIVector(values: $0.baseAddress!, count: components.count) }
            }
        case .colorSpace:
            return CGColorSpace(name: p.text == "Display P3" ? CGColorSpace.displayP3 : (p.text == "Linear sRGB" ? CGColorSpace.linearSRGB : CGColorSpace.sRGB))
        case .barcode, .model, .calibration, .metadata:
            guard let name = p.asset else { return nil }
            let key = (p.kind.rawValue + ":" + name) as NSString
            if let cached = objectCache.object(forKey: key) { return cached }
            let url = try DevelopAssets.url(for: name)
            let value: AnyObject
            if p.kind == .model {
                let compiled = try MLModel.compileModel(at: url)
                value = try MLModel(contentsOf: compiled)
            } else if p.kind == .barcode {
                let request = VNDetectBarcodesRequest()
                try VNImageRequestHandler(url: url).perform([request])
                guard let descriptor = request.results?.first?.barcodeDescriptor else { throw CubeError.invalid("导入图片中未检测到系统支持的二维码或条码。") }
                value = descriptor
            } else {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CameraError.invalidImage }
                if p.kind == .metadata {
                    guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { throw CubeError.invalid("这张照片不包含图像元数据。") }
                    value = metadata
                } else {
                    let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeDisparity) ?? CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeDepth)
                    guard let dictionary = aux as? [AnyHashable: Any], let data = try AVDepthData(fromDictionaryRepresentation: dictionary).cameraCalibrationData else { throw CubeError.invalid("请导入包含深度与相机标定数据的 HEIF 原片。") }
                    value = data
                }
            }
            objectCache.setObject(value, forKey: key); return value
        }
    }
}

/// Three color wheels implemented as a reusable 32³ encoded-sRGB lookup cube.
/// Tonal weights preserve neutral pixels when all wheels are at the center.
enum DevelopColorGrading {
    static func apply(_ input: CIImage, effect: DevelopEffect) throws -> CIImage {
        if effect.grading.allSatisfy({ $0[1] == 0 && $0[2] == 0 }) { return input }
        var data = [Float](); data.reserveCapacity(32*32*32*4)
        let colors: [[Double]] = effect.grading.map { b in
            let hue = (b[0] + 360).truncatingRemainder(dividingBy: 360) / 60
            let x = 1 - abs(hue.truncatingRemainder(dividingBy: 2)-1)
            switch hue { case ..<1: return [1,x,0]; case ..<2: return [x,1,0]; case ..<3: return [0,1,x]; case ..<4: return [0,x,1]; case ..<5: return [x,0,1]; default: return [1,0,x] }
        }
        for b in 0..<32 { for g in 0..<32 { for r in 0..<32 {
            var rgb = [Double(r)/31, Double(g)/31, Double(b)/31]
            let l = max(0, min(1, rgb[0]*0.2126 + rgb[1]*0.7152 + rgb[2]*0.0722 + (effect.values["balance"] ?? 0)/400))
            let weights = [(1-l)*(1-l), 4*l*(1-l), l*l]
            for band in 0..<3 { for channel in 0..<3 {
                rgb[channel] += weights[band] * ((colors[band][channel]-0.5)*effect.grading[band][1]/500 + effect.grading[band][2]/500)
            } }
            data.append(contentsOf: rgb.map { Float(max(0,min(1,$0))) } + [1])
        } } }
        return input.applyingFilter("CIColorCubeWithColorSpace", parameters: ["inputCubeDimension": 32, "inputCubeData": data.withUnsafeBufferPointer { Data(buffer: $0) }, "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!])
    }
}
