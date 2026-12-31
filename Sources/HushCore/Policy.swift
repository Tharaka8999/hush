import Foundation

/// Decides what happens to each name. Shared between network threads and the interface.
public final class Policy: @unchecked Sendable {
    public enum Verdict { case allow, block, noSuchName, selfCheck }

    /// Names under this suffix prove that the Mac is really using the filter.
    public static let selfCheckSuffix = ".selfcheck.hush.internal"

    private let lock = NSLock()
    private var blocklist = Blocklist()
    private var allowed: Set<String> = []
    private var blocked: Set<String> = []
    private var paused = false
    private var seenChecks: Set<String> = []

    public init() {}

    public func setBlocklist(_ list: Blocklist) { lock.withLock { blocklist = list } }
    public func setPaused(_ value: Bool) { lock.withLock { paused = value } }
    public func setRules(allowed: Set<String>, blocked: Set<String>) {
        lock.withLock { self.allowed = allowed; self.blocked = blocked }
    }

    public func verdict(for name: String) -> Verdict {
        lock.withLock {
            if name.hasSuffix(Self.selfCheckSuffix) { seenChecks.insert(name); return .selfCheck }
            if paused { return .allow }
            // Tells Firefox to use the system's DNS instead of its own encrypted service.
            if name == "use-application-dns.net" { return .noSuchName }
            if Blocklist.matches(name, in: allowed) { return .allow }
            if Blocklist.matches(name, in: blocked) || blocklist.contains(name) { return .block }
            return .allow
        }
    }

    public func consumeCheck(_ name: String) -> Bool { lock.withLock { seenChecks.remove(name) != nil } }
}
