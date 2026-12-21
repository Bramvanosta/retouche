import Foundation

extension RetoucheStore {
    /// Writes the capture's image at `draft.imagePath` under the data folder, and `files`
    /// (the focus and close-up images, by path relative to the data folder), then saves the capture.
    /// When saving fails, the capture's folder is removed, so no image is left without its capture.
    @discardableResult
    public func saveCapture(
        _ draft: CaptureDraft,
        imageData: Data,
        files: [String: Data] = [:],
        dataDirectory: URL = RetoucheStore.defaultDirectory()
    ) throws -> SavedCapture {
        let folder = dataDirectory.appendingPathComponent(CaptureFiles.folder(captureId: draft.id), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try imageData.write(to: dataDirectory.appendingPathComponent(draft.imagePath), options: .atomic)
            for (path, data) in files {
                try data.write(to: dataDirectory.appendingPathComponent(path), options: .atomic)
            }
            return try saveCapture(draft)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import GRDB
import ImageIO

extension RetoucheStore {
    /// Draws the focus and close-up images of a capture's remarks from its original image,
    /// on a Mac that received the capture from another one. Remarks still on their way leave
    /// their numbers empty: drawing again once they arrive completes the images.
    ///
    /// For a capture attached to a remark, draws `attachment.png`: the capture with what the user drew on it.
    public func renderRemarkImages(captureId: String, dataDirectory: URL = RetoucheStore.defaultDirectory()) throws {
        let found = try writer.read { db -> (Capture, [Remark], [Shape]?)? in
            guard let capture = try Capture.fetchOne(db, key: captureId) else { return nil }
            let attachment = try RemarkEvent.filter(Column("capture_id") == captureId).fetchOne(db)
            return (capture, try Remark.filter(Column("capture_id") == captureId).fetchAll(db), attachment?.shapes)
        }
        guard let (capture, remarks, attachmentShapes) = found else { return }
        let url = dataDirectory.appendingPathComponent(capture.imagePath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        if let attachmentShapes, !attachmentShapes.isEmpty {
            let drawn = try AnnotationRenderer.render(image, shapes: attachmentShapes, scale: capture.scale)
            try AnnotationRenderer.pngData(drawn, scale: capture.scale)
                .write(to: dataDirectory.appendingPathComponent(CaptureFiles.attachment(captureId: captureId)), options: .atomic)
        }
        guard let count = remarks.map(\.number).max(), count > 0 else { return }
        var shapes = Array(repeating: Shape.window, count: count)
        for remark in remarks where remark.number >= 1 {
            shapes[remark.number - 1] = remark.shape
        }
        let files = try AnnotationRenderer.remarkImages(
            captureId: captureId, image: image, shapes: shapes, scale: capture.scale
        )
        for (path, data) in files {
            try data.write(to: dataDirectory.appendingPathComponent(path), options: .atomic)
        }
    }
}
#endif
