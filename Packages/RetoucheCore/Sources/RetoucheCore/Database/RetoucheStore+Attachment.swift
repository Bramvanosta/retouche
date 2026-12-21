import Foundation
import GRDB

/// A capture attached to a remark that already exists: taken while checking a fix, it shows what
/// still does not work, in the remark's history rather than as a new remark.
public struct AttachedCapture: Hashable, Sendable {
    public var capture: Capture
    public var event: RemarkEvent
    /// The remark as it stands after: reopened, or as it was.
    public var item: RemarkItem
}

extension RetoucheStore {
    /// Attaches a capture to the remark `id`, with what the user drew on it and an optional comment.
    ///
    /// With `reopen`, a remark to review or validated goes back to the to-do list, and a question
    /// is answered: the capture says why. The capture goes in the remark's project, whatever
    /// `draft.projectId` says; its own remarks, if any, are ignored. `files`: the clip and its
    /// storyboard, by path relative to the data folder.
    @discardableResult
    public func attachCapture(
        _ draft: CaptureDraft,
        imageData: Data,
        files: [String: Data] = [:],
        to id: String,
        shapes: [Shape] = [],
        message: String? = nil,
        role: AttachmentRole? = nil,
        reopen: Bool = false,
        dataDirectory: URL = RetoucheStore.defaultDirectory()
    ) throws -> AttachedCapture {
        let remarkID = try Self.parse(id)
        for (index, shape) in shapes.enumerated() where !shape.isValid {
            throw StoreError.invalidShape(number: index + 1)
        }
        let comment = message.trimmedNonEmpty
        let folder = dataDirectory.appendingPathComponent(CaptureFiles.folder(captureId: draft.id), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let attached: AttachedCapture
        do {
            try imageData.write(to: dataDirectory.appendingPathComponent(draft.imagePath), options: .atomic)
            for (path, data) in files {
                try data.write(to: dataDirectory.appendingPathComponent(path), options: .atomic)
            }
            attached = try writer.write { db in
                var (remark, project) = try Self.fetch(db, remarkID)
                guard let projectId = project.id else { throw StoreError.projectNotFound(project.key) }
                var capture = Capture(
                    id: draft.id, projectId: projectId, createdAt: draft.createdAt,
                    appName: draft.context.appName, bundleId: draft.context.bundleId,
                    windowTitle: draft.context.windowTitle, url: draft.context.url,
                    windowWidth: draft.windowWidth, windowHeight: draft.windowHeight, scale: draft.scale,
                    generalNote: nil, imagePath: draft.imagePath
                )
                capture.hiddenAreas = draft.hiddenAreas.isEmpty ? nil : draft.hiddenAreas
                capture.steps = draft.steps.isEmpty ? nil : draft.steps
                capture.consoleErrors = draft.consoleErrors.isEmpty ? nil : draft.consoleErrors
                try capture.insert(db)

                var event = RemarkEvent(
                    id: nil, remarkId: remark.id!, author: .user, kind: .attachment,
                    body: comment, fromStatus: nil, toStatus: nil, files: nil, commitSha: nil,
                    createdAt: draft.createdAt
                )
                event.captureId = capture.id
                event.role = role
                event.shapes = shapes.isEmpty ? nil : shapes
                try event.insert(db)
                var changes: [SyncRecordID] = [.capture(capture.id), .event(event.uuid)]

                if reopen, remark.status == .readyForReview || remark.status == .validated || remark.status == .needsInfo {
                    // The capture is the reason: the comment, or a word that points at it.
                    let reason = comment ?? (remark.status == .needsInfo
                        ? "Answered with the capture attached."
                        : "Reopened with the capture attached.")
                    try TransitionRules.validate(
                        remark: remarkID.description, from: remark.status, to: .open, by: .user, message: reason
                    )
                    var change = RemarkEvent(
                        id: nil, remarkId: remark.id!, author: .user, kind: .statusChange,
                        body: comment == nil ? reason : nil, fromStatus: remark.status, toStatus: .open,
                        files: nil, commitSha: nil, createdAt: draft.createdAt.addingTimeInterval(0.001)
                    )
                    try change.insert(db)
                    changes.append(.event(change.uuid))
                    remark.status = .open
                    remark.closedAt = nil
                }
                remark.updatedAt = draft.createdAt
                try remark.update(db)
                try Self.enqueue(db, changes)
                return AttachedCapture(capture: capture, event: event, item: RemarkItem(remark: remark, projectKey: project.key))
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        #if canImport(CoreGraphics) && canImport(ImageIO)
        try? renderRemarkImages(captureId: attached.capture.id, dataDirectory: dataDirectory)
        #endif
        return attached
    }
}
