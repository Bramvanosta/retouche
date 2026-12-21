import Foundation
import RetoucheCore

// The JSON that the tools send to Claude. Keys are snake_case, empty values are left out.

struct ProjectListOutput: Encodable {
    struct Entry: Encodable {
        var key: String
        var name: String
        var repo: String?
        var remarks: StatusCounts
    }

    struct StatusCounts: Encodable {
        var open: Int
        var inProgress: Int
        var needsInfo: Int
        var readyForReview: Int
        var validated: Int
        var discarded: Int

        init(_ counts: [RemarkStatus: Int]) {
            open = counts[.open] ?? 0
            inProgress = counts[.inProgress] ?? 0
            needsInfo = counts[.needsInfo] ?? 0
            readyForReview = counts[.readyForReview] ?? 0
            validated = counts[.validated] ?? 0
            discarded = counts[.discarded] ?? 0
        }
    }

    var projects: [Entry]
    /// The project of the working directory, when one is found.
    var currentProject: String?
    var currentProjectSource: String?
}

struct RemarkListOutput: Encodable {
    struct Entry: Encodable {
        var id: String
        var status: String
        var nature: String?
        var category: String?
        var priority: String?
        var note: String
        var where_: String?
        var createdAt: String
        var comments: Int

        enum CodingKeys: String, CodingKey {
            case id, status, nature, category, priority, note, createdAt, comments
            case where_ = "where"
        }
    }

    var project: String
    var projectSource: String
    var statuses: [String]
    var remarks: [Entry]
    /// Remarks left out by the limit.
    var more: Int?
}

struct RemarkOutput: Encodable {
    struct Context: Encodable {
        var app: String?
        var bundleId: String?
        var windowTitle: String?
        var url: String?
        /// `1280×800 pt, scale 2`
        var window: String
    }

    struct ShapeOutput: Encodable {
        var type: String
        var px: Pixels?
    }

    /// Position on the captured image, in pixels: `x, y, w, h` for a rectangle,
    /// `x1, y1` to `x2, y2` for an arrow (the tip is `x2, y2`), `x, y` for a pin.
    struct Pixels: Encodable {
        var x: Int?
        var y: Int?
        var w: Int?
        var h: Int?
        var x1: Int?
        var y1: Int?
        var x2: Int?
        var y2: Int?
    }

    struct Event: Encodable {
        var by: String
        var at: String
        var event: String
        var from: String?
        var to: String?
        var text: String?
        var files: [String]?
        var commit: String?
        /// A status change that did not apply: a change made on another Mac came first.
        var notApplied: Bool?
        /// An attachment's image, also among `images`.
        var image: String?
        /// How the user sorted the remark from then on.
        var nature: String?
        var category: String?
        var priority: String?
    }

    struct Element: Encodable {
        var selector: String
        var tag: String
        /// The closest first.
        var components: [String]?
        var source: String?
    }

    struct ConsoleError: Encodable {
        var at: String
        var message: String
        var source: String?
    }

    struct Step: Encodable {
        /// `-7.2 s`, from the capture.
        var at: String
        var did: String
    }

    struct Image: Encodable {
        var kind: String
        var path: String
        var description: String
        /// Why the image is not in the result, when it is not.
        var notSent: String?
    }

    var id: String
    var status: String
    /// `bug` or `impression`.
    var nature: String?
    var category: String?
    var priority: String?
    var note: String
    var captureNote: String?
    var context: Context
    var shape: ShapeOutput
    /// Covered by the user before saving, for privacy.
    var hiddenAreas: [ShapeOutput]?
    /// The element of the web page the remark points at.
    var element: Element?
    var consoleErrors: [ConsoleError]?
    /// What the user did in the window before the capture, in order.
    var steps: [Step]?
    /// The video of those seconds, for a tool that reads one.
    var clip: String?
    var history: [Event]
    var images: [Image]
}

struct ChecklistsOutput: Encodable {
    struct Entry: Encodable {
        var title: String
        var source: String?
        var createdAt: String
        var remaining: Int
        var items: [Item]
    }

    struct Item: Encodable {
        var text: String
        /// `passed`, `failed` or `skipped`; missing while the user has not checked it.
        var result: String?
        /// The remark that says what failed.
        var remark: String?
    }

    var project: String
    var checklists: [Entry]
}

enum JSONOutput {
    static func encode(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension PixelShape {
    var output: RemarkOutput.ShapeOutput {
        switch self {
        case let .rect(x, y, width, height):
            RemarkOutput.ShapeOutput(type: "rect", px: .init(x: x, y: y, w: width, h: height))
        case let .arrow(fromX, fromY, toX, toY):
            RemarkOutput.ShapeOutput(type: "arrow", px: .init(x1: fromX, y1: fromY, x2: toX, y2: toY))
        case let .pin(x, y):
            RemarkOutput.ShapeOutput(type: "pin", px: .init(x: x, y: y))
        case .window:
            RemarkOutput.ShapeOutput(type: "window", px: nil)
        }
    }
}

extension Double {
    /// `2`, `1.5`: no trailing `.0`.
    var compact: String {
        rounded() == self ? String(Int(self)) : String(self)
    }
}
