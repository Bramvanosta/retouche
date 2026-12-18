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
