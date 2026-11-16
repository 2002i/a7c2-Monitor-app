import UIKit

struct MonitorOptions: Equatable {
    var histogram = false
    var waveform = false
    var vectorscope = false
    var zebra = false
    var zebraThreshold = 0.95
    var falseColor = false
    var peaking = false
    var peakingThreshold = 0.18
    var guide = 0.0
    var desqueeze = 1.0
    var mirror = false
    var flip = false
    var zoom = 1.0
    var locked = false
}

struct MonitorAnalysis {
    var overlay: UIImage?
    var histogram: [Double] = []
    var rgbHistogram: [[Double]] = []
    var waveform: UIImage?
    var vectorscope: UIImage?
}

actor MonitorProcessor {
    func process(_ image: UIImage, options: MonitorOptions) -> MonitorAnalysis {
        guard !Task.isCancelled, options.histogram || options.zebra || options.falseColor || options.peaking || options.waveform || options.vectorscope,
              let input = image.cgImage else { return MonitorAnalysis() }
        let width = 256, height = max(1, Int(256 * Double(input.height) / Double(input.width)))
        guard height <= 1024 else { return MonitorAnalysis() }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue
        let drew = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: bitmap) else { return false }
            context.draw(input, in: CGRect(x: 0, y: 0, width: width, height: height)); return true
        }
        guard drew else { return MonitorAnalysis() }
        var hist = [Double](repeating: 0, count: 64)
        var rgbHist = Array(repeating: [Double](repeating: 0, count: 64), count: 3)
        var luminance = [Double](repeating: 0, count: width * height)
        var overlay = [UInt8](repeating: 0, count: width * height * 4)
        var wave = [UInt8](repeating: 0, count: width * 96 * 4)
        var vector = [UInt8](repeating: 0, count: 128 * 128 * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                let r = Double(pixels[p]) / 255, g = Double(pixels[p+1]) / 255, b = Double(pixels[p+2]) / 255
                let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                luminance[y * width + x] = l
                hist[min(63, Int(l * 63))] += 1
                if options.histogram { rgbHist[0][min(63,Int(r*63))] += 1; rgbHist[1][min(63,Int(g*63))] += 1; rgbHist[2][min(63,Int(b*63))] += 1 }
                if options.waveform {
                    let wy = max(0, min(95, Int((1 - l) * 95))), wp = (wy * width + x) * 4
                    wave[wp] = 100; wave[wp+1] = 220; wave[wp+2] = 155; wave[wp+3] = UInt8(min(255, Int(wave[wp+3]) + 24))
                }
                if options.vectorscope {
                    let u = (b - l) * 0.54, v = (r - l) * 0.635
                    let vx = max(0, min(127, Int(64 + u * 110))), vy = max(0, min(127, Int(64 - v * 110)))
                    let vp = (vy * 128 + vx) * 4
                    vector[vp] = UInt8(max(40,r*255)); vector[vp+1] = UInt8(max(40,g*255)); vector[vp+2] = UInt8(max(40,b*255)); vector[vp+3] = UInt8(min(255, Int(vector[vp+3]) + 20))
                }
                if options.falseColor {
                    let color: (UInt8, UInt8, UInt8)
                    switch l {
                    case ..<0.10: color = (100, 30, 160)
                    case ..<0.20: color = (30, 70, 230)
                    case 0.40..<0.48: color = (80, 200, 100)
                    case 0.52..<0.62: color = (225, 130, 160)
                    case 0.90..<0.97: color = (240, 225, 30)
                    case 0.97...: color = (245, 40, 35)
                    default: let v = UInt8(l * 255); color = (v, v, v)
                    }
                    overlay[p] = color.0; overlay[p+1] = color.1; overlay[p+2] = color.2; overlay[p+3] = 255
                } else if options.zebra && l >= options.zebraThreshold && (x + y) % 12 < 6 {
                    overlay[p] = 230; overlay[p+1] = 205; overlay[p+2] = 25; overlay[p+3] = 230
                }
            }
        }
        if options.peaking && width > 2 && height > 2 {
            for y in 1..<(height - 1) { for x in 1..<(width - 1) {
                let i = y * width + x
                let gradient = abs(luminance[i+1] - luminance[i-1]) + abs(luminance[i+width] - luminance[i-width])
                if gradient > options.peakingThreshold { let p = i * 4; overlay[p] = 240; overlay[p+1] = 60; overlay[p+2] = 50; overlay[p+3] = 255 }
            } }
        }
        let maximum = max(1, hist.max() ?? 1)
        let rgbMaximum = max(1, rgbHist.flatMap { $0 }.max() ?? 1)
        return MonitorAnalysis(overlay: options.zebra || options.falseColor || options.peaking ? makeImage(overlay, width, height) : nil,
            histogram: options.histogram ? hist.map { $0 / maximum } : [], rgbHistogram: options.histogram ? rgbHist.map { $0.map { $0 / rgbMaximum } } : [], waveform: options.waveform ? makeImage(wave, width, 96) : nil,
            vectorscope: options.vectorscope ? makeImage(vector, 128, 128) : nil)
    }
    private func makeImage(_ bytes: [UInt8], _ width: Int, _ height: Int) -> UIImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
