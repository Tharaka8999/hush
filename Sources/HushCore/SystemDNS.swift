import Foundation
import SystemConfiguration

/// Reads the DNS servers the current network provides, and notices when they change.
public final class SystemDNS: @unchecked Sendable {
    /// Hush's own entry in the system's temporary network settings. A restart clears it.
    public static let overrideKey = "State:/Network/Service/app.hush.filter/DNS"

    private var store: SCDynamicStore?
    private let onChange: @Sendable () -> Void

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        store = SCDynamicStoreCreate(nil, "Hush" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<SystemDNS>.fromOpaque(info).takeUnretainedValue().onChange()
        }, &context)
        guard let store else { return }
        SCDynamicStoreSetNotificationKeys(store, ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] as CFArray,
                                          ["(State|Setup):/Network/Service/[^/]+/DNS"] as CFArray)
        SCDynamicStoreSetDispatchQueue(store, .main)
    }

    deinit { if let store { SCDynamicStoreSetDispatchQueue(store, nil) } }

    /// Read from the active network service, never from the merged settings that include Hush itself.
    public func servers() -> [Upstream] {
        for family in ["IPv4", "IPv6"] {
            guard let service = value("State:/Network/Global/\(family)")?["PrimaryService"] as? String else { continue }
            for domain in ["Setup", "State"] { // manual settings win over the router's
                let found = (value("\(domain):/Network/Service/\(service)/DNS")?["ServerAddresses"] as? [String] ?? [])
                    .filter { !$0.hasPrefix("127.") && $0 != "::1" && $0 != "0.0.0.0" }
                    .compactMap(Upstream.init)
                if !found.isEmpty { return found }
            }
        }
        return []
    }

    public var overrideActive: Bool { value(Self.overrideKey) != nil }

    private func value(_ key: String) -> [String: Any]? {
        guard let store else { return nil }
        return SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
    }
}
