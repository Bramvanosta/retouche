import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import RetoucheCore

/// Turns a recorded clip into what is saved with a capture: a video for the user, a storyboard for Claude.
enum ClipWriter {
    enum Failure: Error, LocalizedError {
        case writing(String?)

        var errorDescription: String? {
            switch self {
            case let .writing(reason): "The clip could not be saved\(reason.map { ": \($0)" } ?? "")."
            }
        }
    }

    /// The files, by path relative to the data folder.
    static func files(for clip: RecordedClip, captureId: String) async throws -> [String: Data] {
        let picked = Storyboard.pick(signatures: clip.frames.map(\.signature))
            .compactMap { index -> (image: CGImage, at: Double)? in
                image(clip.frames[index].jpeg).map { ($0, clip.frames[index].at) }
            }
        let storyboard = try Storyboard.render(picked)
        return [
            CaptureFiles.storyboard(captureId: captureId): try AnnotationRenderer.pngData(storyboard, scale: 1),
            CaptureFiles.clip(captureId: captureId): try await video(clip),
        ]
    }

    static func image(_ jpeg: Data) -> CGImage? {
        CGImageSourceCreateWithData(jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// H.264, each frame shown for as long as the window looked like it.
    private static func video(_ clip: RecordedClip) async throws -> Data {
        guard let first = clip.frames.first, let size = image(first.jpeg) else { throw Failure.writing(nil) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("retouche-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            // Even numbers, as H.264 wants.
            AVVideoWidthKey: size.width / 2 * 2,
            AVVideoHeightKey: size.height / 2 * 2,
            // Reordered frames shift the video's times a little: steps would miss their moment.
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width / 2 * 2,
            kCVPixelBufferHeightKey as String: size.height / 2 * 2,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writing(writer.error?.localizedDescription) }
        writer.startSession(atSourceTime: .zero)
        var lastTime = CMTime.invalid
        // The last frame lasts until the capture, which the steps are dated from: shown again then,
        // where the session ends.
        let frames = clip.frames + clip.frames.suffix(1).map { RecordedClip.Frame(at: 0, jpeg: $0.jpeg, signature: []) }
        for frame in frames {
            let time = CMTime(seconds: frame.at - first.at, preferredTimescale: 600)
            guard !lastTime.isValid || time > lastTime else { continue }
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool, let image = image(frame.jpeg),
                  let buffer = pixelBuffer(image, pool: pool), adaptor.append(buffer, withPresentationTime: time)
            else { throw Failure.writing(writer.error?.localizedDescription) }
            lastTime = time
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: max(-first.at, 0.1), preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writing(writer.error?.localizedDescription) }
        return try Data(contentsOf: url)
    }

    private static func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return buffer
    }
}
