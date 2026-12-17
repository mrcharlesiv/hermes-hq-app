// [1158] The device a message is sent from. Compiled into the app and the Share extension;
// kept out of ShareKit, which must not import UIKit (ShareKeychainTests).
import Foundation
#if canImport(UIKit)
import UIKit
#endif

extension MessageOrigin {
    @MainActor static func current() -> MessageOrigin {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return MessageOrigin(kind: .mac, name: computerName())
        #elseif canImport(UIKit)
        if ProcessInfo.processInfo.isiOSAppOnMac {
            return MessageOrigin(kind: .mac, name: computerName())
        }
        // Generic ("iPhone") on iOS 16+ without Apple's user-assigned-device-name entitlement: kind only then.
        let device = UIDevice.current
        return MessageOrigin(kind: device.userInterfaceIdiom == .pad ? .iPad : .iPhone,
                             name: device.name, model: device.model)
        #elseif os(watchOS)
        // Future Watch outbox must capture on the Watch and carry this snapshot through the phone relay.
        return MessageOrigin(kind: .watch)
        #else
        return MessageOrigin(kind: .mac)
        #endif
    }

    /// Catalyst marks the C declaration unavailable; look it up at run time.
    /// The user-assigned Sharing name, never a DNS host name masquerading as that name.
    private static func computerName() -> String? {
        guard let framework = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY) else { return nil }
        defer { dlclose(framework) }
        typealias CopyName = @convention(c) (CFTypeRef?, UnsafeMutablePointer<UInt32>?) -> Unmanaged<CFString>?
        guard let symbol = dlsym(framework, "SCDynamicStoreCopyComputerName") else { return nil }
        return unsafeBitCast(symbol, to: CopyName.self)(nil, nil)?.takeRetainedValue() as String?
    }
}
