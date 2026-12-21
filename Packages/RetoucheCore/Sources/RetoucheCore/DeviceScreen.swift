import Foundation

/// What a phone or a tablet connected by cable says of its screen.
public enum DeviceScreen {
    /// Pixels per point of an iPhone or an iPad, from the size of its screen in pixels.
    public static func iOSScale(width: Int, height: Int) -> Double {
        let short = min(width, height)
        // iPads, and the iPhones with a Liquid Retina or an older Retina screen.
        return short >= 1400 || [640, 750, 828].contains(short) ? 2 : 3
    }

    /// The devices `adb devices -l` lists as ready: their serial number and their model.
    public static func androidDevices(_ output: String) -> [(serial: String, model: String)] {
        output.split(whereSeparator: \.isNewline).dropFirst().compactMap { line in
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count > 1, words[1] == "device" else { return nil }
            let model = words.first { $0.hasPrefix("model:") }.map { $0.dropFirst("model:".count).replacingOccurrences(of: "_", with: " ") }
            return (words[0], model ?? "Android device")
        }
    }

    /// Pixels per point, from `adb shell wm density`: `Physical density: 420`, then `Override density: 480`
    /// when the user changed it.
    public static func androidScale(_ output: String) -> Double? {
        let densities = output.split(whereSeparator: \.isNewline).compactMap { line in
            line.split(separator: ":").last.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        guard let density = densities.last, density > 0 else { return nil }
        return (density / 160 * 100).rounded() / 100
    }

    /// The app in front, from `adb shell dumpsys activity activities`:
    /// `topResumedActivity=ActivityRecord{1a2b u0 com.example.app/.MainActivity t12}`.
    public static func androidApp(_ output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) where line.contains("ResumedActivity") {
            for word in line.split(whereSeparator: { " {}=".contains($0) }) where word.contains("/") {
                let package = word.split(separator: "/")[0]
                if package.contains("."), package.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }) {
                    return String(package)
                }
            }
        }
        return nil
    }
}
