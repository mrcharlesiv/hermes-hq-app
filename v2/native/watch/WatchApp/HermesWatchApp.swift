import SwiftUI
import WatchKit

@main struct HermesWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchApplicationDelegate.self) private var appDelegate
    @State private var store = WatchStore.launch()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let gallery = WatchComplicationGallery.request(ProcessInfo.processInfo.arguments) { gallery } else { root }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        Group {
            WatchRootView(store: store)
                .modifier(WatchDebugTextSize())
                // The app's dark appearance accent (ThemeTrait), without importing UIKit.
                .tint(Color(red: 107 / 255, green: 176 / 255, blue: 1))
        }
        // Back on the wrist: a question or approval may have come in meanwhile.
        .onChange(of: scenePhase) { old, new in
            if new == .active && old != .active { store.resumed() }
        }
    }
}

enum WatchPalette {
    /// A deeper blue than the app accent, so white text stays readable on prominent glass.
    static let strong = Color(red: 0.10, green: 0.42, blue: 0.92)
}

/// DEBUG `-WatchTextSize xxxLarge|accessibility3`: the simulator's watchOS cannot change the system text size
/// (`simctl ui content_size` is not supported), so a launch argument sets the same environment value.
struct WatchDebugTextSize: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-WatchTextSize"), i + 1 < args.count {
            switch args[i + 1] {
            case "xxxLarge": return AnyView(content.dynamicTypeSize(.xxxLarge))
            case "accessibility3": return AnyView(content.dynamicTypeSize(.accessibility3))
            default: break
            }
        }
        #endif
        return AnyView(content)
    }
}
