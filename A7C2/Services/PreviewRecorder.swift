import AVFoundation
import UIKit

actor PreviewRecorder {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var start = 0.0
    private var frames = 0
    private var dimensions = CGSize.zero
    func begin(url: URL, size: CGSize) throws {
        guard writer == nil else { throw CameraError.unsupported("已有监看录制进行中") }
        let scale = min(1, 1280 / max(size.width, size.height))
        let width = max(2, Int(size.width * scale) / 2 * 2), height = max(2, Int(size.height * scale) / 2 * 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(input) else { throw CameraError.unsupported("此设备不支持监看录像编码") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CameraError.invalidImage }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer; self.input = input; self.adaptor = adaptor
        start = CACurrentMediaTime(); frames = 0; dimensions = CGSize(width: width, height: height)
    }
    func append(_ image: UIImage) throws {
        guard let writer, writer.status == .writing, let input, input.isReadyForMoreMediaData,
              let adaptor, let pool = adaptor.pixelBufferPool, let cg = image.cgImage else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw CameraError.invalidImage }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(dimensions.width), height: Int(dimensions.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { throw CameraError.invalidImage }
        context.draw(cg, in: CGRect(origin: .zero, size: dimensions))
        let timestamp = frames == 0 ? CMTime.zero : CMTime(seconds: CACurrentMediaTime() - start, preferredTimescale: 600)
        guard adaptor.append(buffer, withPresentationTime: timestamp) else { throw writer.error ?? CameraError.invalidImage }
        frames += 1
    }
    func finish() async throws -> URL {
        guard let writer, let input else { throw CameraError.unsupported("没有正在录制的监看视频") }
        self.writer = nil; self.input = nil; adaptor = nil
        guard frames > 1 else { writer.cancelWriting(); throw CameraError.unsupported("没有足够的实时画面可保存") }
        input.markAsFinished()
        await withCheckedContinuation { continuation in writer.finishWriting { continuation.resume() } }
        guard writer.status == .completed else { throw writer.error ?? CameraError.invalidImage }
        return writer.outputURL
    }
}
