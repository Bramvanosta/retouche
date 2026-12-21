import Foundation
import GRDB
import Testing
@testable import RetoucheCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Captures attached to a remark that already exists.
@Suite("Attachments")
struct AttachmentTests {
    let store: RetoucheStore
    let folder: URL
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        store = try RetoucheStore.inMemory()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("retouche-attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.createProject(key: "MA", name: "MyApp", createdAt: start)
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func draft(_ store: RetoucheStore, at date: Date, remarks: [RemarkDraft] = []) throws -> CaptureDraft {
        let id = UUID().uuidString.lowercased()
        return CaptureDraft(
            id: id, projectId: try #require(try store.project(key: "MA")).id!, context: CaptureContext(appName: "Safari"),
            windowWidth: 40, windowHeight: 30, scale: 1, imagePath: CaptureFiles.original(captureId: id),
            remarks: remarks, createdAt: date
        )
    }

    /// A small PNG where the platform can draw one, else bytes the store keeps as they are.
    private var image: Data {
        #if canImport(CoreGraphics)
        let context = CGContext(
            data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        return try! AnnotationRenderer.pngData(context.makeImage()!, scale: 1)
        #else
        return Data("image".utf8)
        #endif
    }

    @discardableResult
    private func remark(_ store: RetoucheStore, at date: Date) throws -> String {
        try store.saveCapture(
            try draft(store, at: date, remarks: [RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Truncated title")]),
            imageData: image, dataDirectory: folder
        ).remarks[0].id
    }

    private func toReview(_ id: String, _ store: RetoucheStore) throws {
        try store.setStatus(of: id, to: .inProgress, by: .claude, at: at(2))
        try store.setStatus(of: id, to: .readyForReview, by: .claude, message: "Fixed", at: at(3))
    }

    @Test("A capture attached to a remark joins its history, with the shapes drawn and the comment")
    func attaches() throws {
        let id = try remark(store, at: at(1))
        try toReview(id, store)
        let shapes: [Shape] = [.rect(x: 0.1, y: 0.1, width: 0.3, height: 0.3)]

        let attached = try store.attachCapture(
            try draft(store, at: at(10)), imageData: image, to: "ma-1", shapes: shapes,
            message: "  Still cut on the right  ", dataDirectory: folder
        )

        #expect(attached.item.remark.status == .readyForReview)
        let detail = try store.detail(of: id)
        #expect(detail.item.remark.updatedAt == at(10))
        let event = try #require(detail.events.last)
        #expect(event.kind == .attachment)
        #expect(event.body == "Still cut on the right")
        #expect(event.captureId == attached.capture.id)
        #expect(event.shapes == shapes)
        // The remark keeps its own capture; no remark comes with the new one.
        #expect(detail.capture.id != attached.capture.id)
        #expect(try store.remarks().count == 1)
        let original = folder.appendingPathComponent(CaptureFiles.original(captureId: attached.capture.id))
        #expect(FileManager.default.fileExists(atPath: original.path))
        #if canImport(CoreGraphics)
        let drawn = folder.appendingPathComponent(CaptureFiles.attachment(captureId: attached.capture.id))
        #expect(FileManager.default.fileExists(atPath: drawn.path))
        #endif
    }

    @Test("Reopening with a capture: a remark to review or validated goes back to the list, a question is answered")
    func reopens() throws {
        for (start, reason) in [
            (RemarkStatus.readyForReview, "Reopened with the capture attached."),
            (.validated, "Reopened with the capture attached."),
            (.needsInfo, "Answered with the capture attached."),
        ] {
            let store = try RetoucheStore.inMemory()
            try store.createProject(key: "MA", name: "MyApp", createdAt: at(0))
            let id = try remark(store, at: at(1))
            try store.setStatus(of: id, to: .inProgress, by: .claude, at: at(2))
            if start == .needsInfo {
                try store.setStatus(of: id, to: .needsInfo, by: .claude, message: "Which button?", at: at(3))
            } else {
                try store.setStatus(of: id, to: .readyForReview, by: .claude, message: "Fixed", at: at(3))
                if start == .validated { try store.setStatus(of: id, to: .validated, by: .user, at: at(4)) }
            }

            let attached = try store.attachCapture(
                try draft(store, at: at(10)), imageData: image, to: id, reopen: true, dataDirectory: folder
            )

            #expect(attached.item.remark.status == .open, "from \(start)")
            let detail = try store.detail(of: id)
            #expect(detail.item.remark.status == .open)
            #expect(detail.item.remark.closedAt == nil)
            let change = try #require(detail.events.last)
            #expect(change.kind == .statusChange && change.fromStatus == start && change.toStatus == .open)
            #expect(change.body == reason)
            // The same history gives the same status, on any Mac.
            #expect(RemarkReplay.replay(detail.events, createdAt: at(1)).status == .open)
        }
    }

    @Test("Reopening leaves a remark already on the list as it is; a comment is not repeated")
    func reopenOnlyWhenItMeansSomething() throws {
        let id = try remark(store, at: at(1))
        try store.attachCapture(try draft(store, at: at(5)), imageData: image, to: id, reopen: true, dataDirectory: folder)
        #expect(try store.detail(of: id).events.map(\.kind) == [.created, .attachment])

        try toReview(id, store)
        try store.attachCapture(
            try draft(store, at: at(10)), imageData: image, to: id, message: "Look", reopen: true, dataDirectory: folder
        )
        let events = try store.detail(of: id).events.suffix(2)
        #expect(events.map(\.kind) == [.attachment, .statusChange])
        #expect(events.map(\.body) == ["Look", nil])
    }

    @Test("A remark that does not exist gets no capture, and no image is left behind")
    func unknownRemark() throws {
        let draft = try draft(store, at: at(1))
        #expect(throws: StoreError.self) {
            try store.attachCapture(draft, imageData: image, to: "MA-9", dataDirectory: folder)
        }
        let leftover = folder.appendingPathComponent(CaptureFiles.folder(captureId: draft.id))
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(try store.writer.read { db in try Capture.fetchCount(db) } == 0)
    }

    @Test("An attachment travels with sync, and waits for its capture when it arrives first")
    func syncs() throws {
        let other = try RetoucheStore.inMemory()
        try store.setSyncEnabled(true)
        try other.setSyncEnabled(true)
        let id = try remark(store, at: at(1))
        try other.applySyncRecords(try store.pendingSyncChanges().compactMap { try store.syncRecord(for: $0.id) })
        try store.removePendingSyncChanges(try store.pendingSyncChanges())

        let shapes: [Shape] = [.pin(x: 0.2, y: 0.8)]
        let attached = try store.attachCapture(
            try draft(store, at: at(10)), imageData: image, to: id, shapes: shapes, message: "Here", role: .after,
            dataDirectory: folder
        )
        let records = try store.pendingSyncChanges().compactMap { try store.syncRecord(for: $0.id) }
        #expect(Set(records.map(\.id.type)) == [.capture, .event])

        // The event alone first: it waits for its capture.
        let waiting = try other.applySyncRecords(records.filter { $0.id.type == .event })
        #expect(waiting.waiting == 1)
        let result = try other.applySyncRecords(records.filter { $0.id.type == .capture })
        #expect(result.waiting == 0)
        #expect(result.capturesToRender == [attached.capture.id])
        let event = try #require(try other.detail(of: id).events.last)
        #expect(event.kind == .attachment && event.captureId == attached.capture.id && event.shapes == shapes)
        #expect(event.body == "Here" && event.role == .after)
    }

    @Test("An archive carries attachments, under the key the project gets")
    func archives() throws {
        let id = try remark(store, at: at(1))
        let captured = try draft(store, at: at(10))
        let attached = try store.attachCapture(
            captured, imageData: image, files: [CaptureFiles.clip(captureId: captured.id): Data("clip".utf8)],
            to: id, message: "Here", dataDirectory: folder
        )
        let url = folder.appendingPathComponent("a.retouche")
        try store.exportArchive(to: url, dataDirectory: folder)

        let other = try RetoucheStore.inMemory()
        let otherFolder = folder.appendingPathComponent("other")
        try other.importArchive(
            try RetoucheArchive(contentsOf: url), choices: [ImportChoice(key: "MA", targetKey: "MB")], dataDirectory: otherFolder
        )
        let event = try #require(try other.detail(of: "MB-1").events.last)
        #expect(event.kind == .attachment && event.captureId == attached.capture.id)
        let image = otherFolder.appendingPathComponent(CaptureFiles.original(captureId: attached.capture.id))
        #expect(FileManager.default.fileExists(atPath: image.path))
        let clip = otherFolder.appendingPathComponent(CaptureFiles.clip(captureId: attached.capture.id))
        #expect(try Data(contentsOf: clip) == Data("clip".utf8))
    }
}
