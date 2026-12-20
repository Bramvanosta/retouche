import Foundation
import GRDB

extension RetoucheStore {
    /// Deletes a project: its captures and their images, its remarks and their history.
    /// With iCloud sync, the other Macs delete it too. Its key can serve again, for a new project.
    public func deleteProject(
        key: String,
        dataDirectory: URL = RetoucheStore.defaultDirectory(),
        at date: Date = Date()
    ) throws {
        let key = key.uppercased()
        let captures = try writer.write { db -> [String] in
            guard let project = try Project.filter(Column("key") == key).fetchOne(db) else {
                throw StoreError.projectNotFound(key)
            }
            return try Self.removeProject(db, project, deletedAt: date)
        }
        Self.removeCaptureFolders(captures, dataDirectory: dataDirectory)
    }

    /// Removes the image folders of deleted captures.
    public static func removeCaptureFolders(_ captureIds: some Sequence<String>, dataDirectory: URL) {
        for id in captureIds {
            try? FileManager.default.removeItem(
                at: dataDirectory.appendingPathComponent(CaptureFiles.folder(captureId: id), isDirectory: true)
            )
        }
    }
}
