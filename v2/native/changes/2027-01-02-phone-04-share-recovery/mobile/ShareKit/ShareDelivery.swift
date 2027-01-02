import CryptoKit
import Darwin
import Foundation

/// Only the prompt, never the socket ticket, sign-in or local attachment grant.
nonisolated struct ShareDelivery: Codable, Sendable {
    let account: String
    let login: String
    let profile: String
    let target: String
    let main: Bool
    let at: Date
    let params: Data
    // A selected transcript segment can resume on a different logical owner.
    var selected: String? = nil
    var route: String { selected ?? target }

    /// How long a send nobody confirmed may go out again by itself, in the share sheet and in the app. It counts from the
    /// first press of Send, on this device's clock. The time is saved with the send, so closing the app doesn't restart it.
    static let resendLimit: TimeInterval = 3600
    static func mayResend(_ at: Date) -> Bool { (0..<resendLimit).contains(Date().timeIntervalSince(at)) }
    /// How long a gateway recognizes a request it already took. Only the person's own Send Again relies on it.
    static let retention: TimeInterval = 7 * 86_400
    static let skew: TimeInterval = 60
    var withinWindow: Bool { Self.mayResend(at) }

    func accepted(_ answer: [String: Any], input: String) -> Bool {
        guard let ref = answer["ref"] as? [String: Any], ref["session_id"] as? String == target,
              ref["profile_id"] == nil || ref["profile_id"] as? String == profile,
              answer["input_id"] == nil || answer["input_id"] as? String == input,
              let admission = answer["admission_id"] as? String, !admission.isEmpty else { return false }
        switch answer["status"] as? String {
        case "queued", "started": return true
        case "terminal":
            guard let outcome = answer["outcome"] as? String else { return false }
            if outcome == "interrupted", let steer = answer["steer_evidence"] as? String, steer != "consumed" { return false }
            return ["completed", "failed", "interrupted", "steered"].contains(outcome)
        default: return false
        }
    }
}

/// The immutable file is also the cross-process lock. Never steal it on a timer: only its
/// holder lets go, at close, before this process is suspended, or by dying.
nonisolated final class ShareLease: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private let released = DispatchSemaphore(value: 0)
    private var handle: FileHandle?

    typealias Hold = @Sendable (@escaping @Sendable (_ expired: Bool) -> Void) -> Void
    // iOS kills a process suspended while it locks a file in the shared container (0xdead10cc).
    static let suspension: Hold = { ProcessInfo.processInfo.performExpiringActivity(withReason: "Settling a share", using: $0) }

    init?(taking file: URL, create: Bool = false, hold: Hold = ShareLease.suspension) {
        let flags = O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | (create ? O_CREAT | O_EXCL | O_RDWR : O_RDONLY)
        let fd = open(file.path, flags, 0o600)
        guard fd >= 0 else { return nil }
        self.file = file
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        hold { [weak self, released] expired in
            if expired { self?.release(); released.signal() } else { released.wait() }
        }
    }

    // Dropped without `release` (the handle closes itself): the activity still has to end.
    deinit { released.signal() }

    var current: Bool { lock.withLock { linked } }
    private var linked: Bool {
        guard let handle else { return false }
        var info = stat()
        return fstat(handle.fileDescriptor, &info) == 0 && info.st_nlink == 1
    }

    func save(_ delivery: ShareDelivery) throws {
        let data = try JSONEncoder().encode(delivery)
        try lock.withLock {
            guard let handle else { throw CocoaError(.fileWriteUnknown) }
            try handle.write(contentsOf: data)
            try handle.synchronize()
        }
    }

    /// The bytes of a record that is still there; nil when they can't be read now.
    func data() -> Data? {
        lock.withLock {
            guard linked, let handle, (try? handle.seek(toOffset: 0)) != nil else { return nil }
            return try? handle.readToEnd() ?? Data()
        }
    }

    func record() -> ShareDelivery? { data().flatMap { try? JSONDecoder().decode(ShareDelivery.self, from: $0) } }

    func remove() { lock.withLock { if linked { try? FileManager.default.removeItem(at: file) } } }

    func release() {
        lock.withLock {
            guard let open = handle else { return }
            try? open.close()
            handle = nil
            released.signal()
        }
    }
}

/// The person pressed Cancel: their unsettled request goes with it. A sheet the system tears
/// down keeps it, like a killed one.
nonisolated final class ShareStop: @unchecked Sendable {
    private let lock = NSLock()
    private var owner: ShareLease?
    func hold(_ lease: ShareLease?) { lock.withLock { owner = lease } }
    func stop() { lock.withLock { owner }?.remove() }
}

nonisolated extension ShareStore {
    private func deliveryFolder(_ account: String) -> URL {
        let key = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "deliveries/" + key, directoryHint: .isDirectory)
    }

    func begin(_ record: ShareDelivery) throws -> ShareLease {
        var directory = deliveryFolder(record.account)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        let file = directory.appendingPathComponent(UUID().uuidString)
        guard let owner = ShareLease(taking: file, create: true) else { throw CocoaError(.fileWriteUnknown) }
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
            try owner.save(record)
            return owner
        } catch { owner.remove(); owner.release(); throw error }
    }

    func deliveryFiles(account: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: deliveryFolder(account), includingPropertiesForKeys: nil)) ?? []
    }

    func purgeDeliveries(account: String) { try? FileManager.default.removeItem(at: deliveryFolder(account)) }
}
