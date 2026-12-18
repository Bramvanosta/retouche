import RetoucheCore

/// The database in the data folder, opened once and shared by the editor, the review window and the settings.
@MainActor
enum SharedStore {
    private static var store: RetoucheStore?

    static func open() throws -> RetoucheStore {
        if let store { return store }
        let opened = try RetoucheStore.openDefault()
        store = opened
        return opened
    }
}
