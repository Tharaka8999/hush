import Foundation
import HushCore

/// The only code that runs as administrator: adding and removing one temporary DNS entry.
enum Privileged {
    enum Failure: LocalizedError {
        case cancelled, failed(String)
        var errorDescription: String? {
            switch self {
            case .cancelled: return "Hush needs administrator approval to filter DNS."
            case .failed(let message): return "macOS couldn't change the DNS settings: \(message)"
            }
        }
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Points DNS at Hush, then leaves a small root process watching. It removes the entry when
    /// the flag file disappears, Hush quits or crashes, or the Mac shuts down.
    static func enableScript(flag: URL, pid: Int32) -> String {
        let key = SystemDNS.overrideKey
        let watcher = """
        restore() { echo "remove \(key)" | /usr/sbin/scutil; exit 0; }
        trap restore TERM INT HUP
        while kill -0 \(pid) && [ -e "$0" ]; do sleep 1; done
        restore
        """
        return """
        /usr/sbin/scutil >/dev/null <<'END'
        d.init
        d.add ServerAddresses * 127.0.0.1
        d.add SupplementalMatchDomains * ""
        d.add SupplementalMatchOrders * # 1
        set \(key)
        END
        /bin/sh -c \(quote(watcher)) \(quote(flag.path)) >/dev/null 2>&1 </dev/null &
        """
    }

    static func enable(flag: URL) async throws {
        try await run(enableScript(flag: flag, pid: getpid()),
                      prompt: "Hush wants to filter ads by handling this Mac's DNS lookups.")
    }

    static func remove() async throws {
        try await run("echo 'remove \(SystemDNS.overrideKey)' | /usr/sbin/scutil",
                      prompt: "Hush wants to restore this Mac's normal DNS settings.")
    }

    private static func run(_ script: String, prompt: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "on run argv",
                             "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                             "-e", "end run", script, prompt]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status != 0 else { return }
        let message = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)
        throw message.contains("-128") ? Failure.cancelled : Failure.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
