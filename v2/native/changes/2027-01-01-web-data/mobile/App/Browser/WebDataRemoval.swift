import WebKit

/// Removes the saved data (cookies, sign-ins, storage) of one of the app's own web data stores.
@MainActor
enum WebDataRemoval {
    static func remove(_ id: UUID, done: @escaping (Error?) -> Void = { _ in }) {
        // WebKit answers a removal on its own main run loop, which exists only once WebKit has started. Signing out
        // before any page was shown would otherwise end the app in WebKit's I/O queue.
        _ = WKWebsiteDataStore.nonPersistent()
        WKWebsiteDataStore.remove(forIdentifier: id) { done($0) }
    }
}
