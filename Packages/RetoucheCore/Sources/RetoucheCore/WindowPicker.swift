import Foundation

/// A window's frame on screen, in points, from the top-left corner of the main display.
public struct WindowBounds: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A window, as `CGWindowListCopyWindowInfo` describes it.
public struct WindowInfo: Hashable, Sendable {
    /// `kCGWindowNumber`: the same ID as `SCWindow.windowID`.
    public var id: UInt32
    public var ownerPID: Int32
    public var ownerName: String?
    /// The title. Empty unless the app may record the screen.
    public var name: String?
    /// 0 for a normal window. Menus, the Dock and panels float above it.
    public var layer: Int
    public var alpha: Double
    public var bounds: WindowBounds
    public var isOnScreen: Bool

    public init(
        id: UInt32,
        ownerPID: Int32,
        ownerName: String? = nil,
        name: String? = nil,
        layer: Int = 0,
        alpha: Double = 1,
        bounds: WindowBounds,
        isOnScreen: Bool = true
    ) {
        self.id = id
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.name = name
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
        self.isOnScreen = isOnScreen
    }

    /// Reads one entry of `CGWindowListCopyWindowInfo`. Returns `nil` when the ID, the owner
    /// or the bounds are missing.
    public init?(dictionary: [String: Any]) {
        guard let id = Self.number(dictionary["kCGWindowNumber"]),
              let pid = Self.number(dictionary["kCGWindowOwnerPID"]),
              let boundsDictionary = dictionary["kCGWindowBounds"] as? [String: Any],
              let x = Self.number(boundsDictionary["X"]),
              let y = Self.number(boundsDictionary["Y"]),
              let width = Self.number(boundsDictionary["Width"]),
              let height = Self.number(boundsDictionary["Height"])
        else { return nil }
        self.init(
            id: UInt32(id),
            ownerPID: Int32(pid),
            ownerName: dictionary["kCGWindowOwnerName"] as? String,
            name: dictionary["kCGWindowName"] as? String,
            layer: Int(Self.number(dictionary["kCGWindowLayer"]) ?? 0),
            alpha: Self.number(dictionary["kCGWindowAlpha"]) ?? 1,
            bounds: WindowBounds(x: x, y: y, width: width, height: height),
            // The key is missing for windows that are not on screen.
            isOnScreen: (dictionary["kCGWindowIsOnscreen"] as? Bool) ?? false
        )
    }

    /// Core Graphics gives `NSNumber`s; tests give Swift numbers.
    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let value as Double: value
        case let value as Int: Double(value)
        case let value as Int32: Double(value)
        case let value as UInt32: Double(value)
        case let value as Int64: Double(value)
        case let value as NSNumber: value.doubleValue
        default: nil
        }
    }
}

/// Why no window can be captured. The text is shown to the user as is.
public enum WindowPickError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    /// Retouche itself is in front: it never captures its own windows.
    case retoucheIsFrontmost
    /// The app in front has no normal window on screen, like the Finder with only the desktop.
    case noWindow(appName: String?)
    /// Asked from the review window, with no other app's window on screen.
    case nothingBehind

    public var description: String {
        switch self {
        case .retoucheIsFrontmost:
            "Retouche does not capture its own windows. Click the window to review, then press the shortcut."
        case let .noWindow(appName):
            "\(appName ?? "The app in front") has no window to capture. Click the window to review, then press the shortcut."
        case .nothingBehind:
            "There is no other window on screen. Open the window to review, then try again."
        }
    }

    public var errorDescription: String? { description }
}

/// Chooses the window to capture when the user presses the shortcut.
public enum WindowPicker {
    /// Windows smaller than this, in points, are helpers rather than windows to review.
    public static let minimumSize = 40.0

    /// The first normal window of the app in front, `windows` being ordered from front to back
    /// as `CGWindowListCopyWindowInfo` returns them. Never a window of Retouche (`ownPID`).
    public static func pick(
        from windows: [WindowInfo],
        frontmostPID: Int32,
        frontmostAppName: String? = nil,
        ownPID: Int32
    ) throws -> WindowInfo {
        guard frontmostPID != ownPID else { throw WindowPickError.retoucheIsFrontmost }
        guard let window = windows.first(where: { $0.ownerPID == frontmostPID && isNormal($0) }) else {
            throw WindowPickError.noWindow(appName: frontmostAppName)
        }
        return window
    }

    /// The first normal window behind those of Retouche (`ownPID`), when the capture is asked from
    /// the review window. `pids`: the ordinary apps, so that no helper's window is taken.
    public static func pickBehind(from windows: [WindowInfo], pids: Set<Int32>, ownPID: Int32) throws -> WindowInfo {
        guard let window = windows.first(where: { $0.ownerPID != ownPID && pids.contains($0.ownerPID) && isNormal($0) }) else {
            throw WindowPickError.nothingBehind
        }
        return window
    }

    private static func isNormal(_ window: WindowInfo) -> Bool {
        window.layer == 0
            && window.isOnScreen
            && window.alpha > 0
            && window.bounds.width >= minimumSize
            && window.bounds.height >= minimumSize
    }
}

extension WindowPicker {
    /// The windows of the apps `pids` that could be the one captured before, the best first: with the
    /// same title, then on screen, then of the closest size, then the frontmost.
    ///
    /// Windows of other Spaces count: the user looks at Retouche, not at the window to check.
    public static func matches(
        in windows: [WindowInfo],
        pids: Set<Int32>,
        title: String?,
        width: Double,
        height: Double
    ) -> [WindowInfo] {
        func rank(_ window: WindowInfo) -> (Int, Int, Double) {
            let sameTitle = title != nil && window.name == title
            let gap = abs(window.bounds.width - width) + abs(window.bounds.height - height)
            return (sameTitle ? 0 : 1, window.isOnScreen ? 0 : 1, gap.rounded())
        }
        return windows.enumerated()
            .filter { _, window in
                pids.contains(window.ownerPID) && window.layer == 0 && window.alpha > 0
                    && window.bounds.width >= minimumSize && window.bounds.height >= minimumSize
            }
            .sorted { a, b in
                let (x, y) = (rank(a.element), rank(b.element))
                return x == y ? a.offset < b.offset : x < y
            }
            .map(\.element)
    }
}
