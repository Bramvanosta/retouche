import AppKit
import RetoucheCore

/// Captures the window of an earlier capture again, to compare before and after a fix, without
/// bringing it in front.
@MainActor
enum WindowRecapture {
    enum Failure: Error, LocalizedError {
        case unknownApp
        case notRunning(String)
        case noWindow(String)
        case permission

        var errorDescription: String? {
            switch self {
            case .unknownApp:
                "Retouche does not know which app this capture comes from: capture its window with the shortcut, and add it to this remark."
            case let .notRunning(app): "\(app) is not running: open it on the same screen, then try again."
            case let .noWindow(app): "\(app) has no window to capture: open the same screen, then try again."
            case .permission: "Retouche needs the Screen Recording permission: allow it in System Settings."
            }
        }
    }

    static func capture(like before: Capture) async throws -> PendingCapture {
        guard ScreenRecordingPermission.isGranted else { throw Failure.permission }
        guard let bundleId = before.bundleId else { throw Failure.unknownApp }
        let name = before.appName ?? bundleId
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        guard !apps.isEmpty else { throw Failure.notRunning(name) }

        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = WindowPicker.matches(
            in: list.compactMap(WindowInfo.init(dictionary:)),
            pids: Set(apps.map(\.processIdentifier)),
            title: before.windowTitle, width: before.windowWidth, height: before.windowHeight
        )
        // A closed window can stay in the list for a while: the next one then.
        for window in windows.prefix(5) {
            guard let shot = try? await ScreenCapturer.capture(windowID: window.id, onScreenOnly: false) else { continue }
            // The browser gives the URL of its front window only: right when that is the one captured.
            let url = await BrowserURLReader.url(bundleId: bundleId)
            // What was hidden on the first capture is hidden on this one too.
            let hidden = before.hiddenAreas ?? []
            let image = try Redaction.apply(hidden, to: shot.image, scale: shot.scale)
            return PendingCapture(
                id: UUID().uuidString.lowercased(),
                image: image,
                pngData: try AnnotationRenderer.pngData(image, scale: shot.scale),
                context: CaptureContext(
                    appName: before.appName, bundleId: bundleId,
                    windowTitle: shot.title.nonEmpty ?? window.name.nonEmpty, url: url
                ),
                pointSize: shot.pointSize, scale: shot.scale, sourcePID: nil, startedAt: .now
            )
        }
        throw Failure.noWindow(name)
    }
}
