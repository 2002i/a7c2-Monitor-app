import AVFoundation
import CoreImage
import UIKit

/// Records received monitor frames only. The look is fixed for the whole session;
/// monitor overlays and subsequent UI adjustments never enter the encoded video.
actor PreviewRecorder {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionID: UUID?
    private var finishing = false
    private var writeFailure: Error?
    private var cube: CubeLUT?
    private var intensity = 1.0
    private var start = 0.0
    private var frames = 0
    private var dimensions = CGSize.zero
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    @discardableResult
    func begin(url: URL, size: CGSize, cube: CubeLUT? = nil, intensity: Double = 1) throws -> UUID {
        guard writer == nil, !finishing else { throw CameraError.unsupported("已有监看录制进行中或正在保存") }
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              intensity.isFinite else { throw CameraError.unsupported("实时画面尺寸或滤镜强度无效") }
        let scale = min(1, 1280 / max(size.width, size.height))
        let width = max(2, Int(size.width * scale) / 2 * 2)
        let height = max(2, Int(size.height * scale) / 2 * 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        do {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width, AVVideoHeightKey: height,
                // Explicit tagging prevents small monitor frames being encoded with
                // an SD matrix and then decoded as HD, shifting saturated LUT colors.
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ]
            ])
            input.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ])
            guard writer.canAdd(input) else { throw CameraError.unsupported("此设备不支持监看录像编码") }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? CameraError.invalidImage }
            writer.startSession(atSourceTime: .zero)
            let id = UUID()
            self.writer = writer; self.input = input; self.adaptor = adaptor
            self.sessionID = id; self.cube = cube; self.intensity = max(0, min(1, intensity))
            writeFailure = nil; frames = 0; start = CACurrentMediaTime()
            dimensions = CGSize(width: width, height: height)
            return id
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// False means encoder backpressure or a late frame from a closed session.
    /// Actual decoding/rendering/writer failures are thrown and retained for finish().
    @discardableResult
    func append(_ image: UIImage, sessionID expectedSession: UUID? = nil) throws -> Bool {
        if let expectedSession, expectedSession != sessionID { return false }
        guard !finishing, let writer, let input, let adaptor else {
            throw CameraError.unsupported("没有可写入的监看录制会话")
        }
        do {
            if let writeFailure { throw writeFailure }
            guard writer.status == .writing else { throw writer.error ?? CameraError.unsupported("监看视频编码已停止") }
            guard let original = CIImage(image: image), original.extent.width > 0,
                  original.extent.height > 0 else { throw CameraError.invalidImage }
            guard input.isReadyForMoreMediaData else { return false }
            guard let pool = adaptor.pixelBufferPool else { throw CameraError.invalidImage }
            // Scale before grading to keep processing bounded by the monitor recording size.
            var output = original.transformed(by: CGAffineTransform(translationX: -original.extent.minX, y: -original.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: dimensions.width / original.extent.width,
                                                  y: dimensions.height / original.extent.height))
            if let cube {
                guard let graded = LUTRenderer.filtered(output, cube: cube, intensity: intensity) else {
                    throw CameraError.unsupported("监看视频 LUT 处理失败")
                }
                output = graded
            }
            var pixelBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                  let pixelBuffer else { throw CameraError.invalidImage }
            context.render(output, to: pixelBuffer, bounds: CGRect(origin: .zero, size: dimensions), colorSpace: colorSpace)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            let timestamp = frames == 0 ? CMTime.zero : CMTime(seconds: CACurrentMediaTime() - start, preferredTimescale: 600)
            guard adaptor.append(pixelBuffer, withPresentationTime: timestamp) else {
                throw writer.error ?? CameraError.unsupported("监看视频帧写入失败")
            }
            frames += 1
            return true
        } catch {
            writeFailure = error
            throw error
        }
    }

    func finish(sessionID expectedSession: UUID? = nil) async throws -> URL {
        guard expectedSession == nil || expectedSession == sessionID,
              !finishing, let writer, let input else {
            throw CameraError.unsupported("没有正在录制的监看视频，或视频正在保存")
        }
        finishing = true
        defer { reset() }
        do {
            if let writeFailure { throw writeFailure }
            guard writer.status == .writing else { throw writer.error ?? CameraError.unsupported("监看视频编码已停止") }
            guard frames > 1 else { throw CameraError.unsupported("没有足够的实时画面可保存，请录制更长时间") }
            input.markAsFinished()
            await withCheckedContinuation { continuation in writer.finishWriting { continuation.resume() } }
            guard writer.status == .completed else { throw writer.error ?? CameraError.invalidImage }
            return writer.outputURL
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: writer.outputURL)
            throw error
        }
    }

    func cancel(sessionID expectedSession: UUID) {
        guard expectedSession == sessionID, !finishing, let writer else { return }
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: writer.outputURL)
        reset()
    }

    private func reset() {
        writer = nil; input = nil; adaptor = nil; sessionID = nil
        cube = nil; writeFailure = nil; frames = 0; finishing = false
    }
}
