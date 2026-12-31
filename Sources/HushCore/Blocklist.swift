import Foundation

/// A set of blocked domains. Hosts files name exact hosts; domain lists also cover subdomains.
public struct Blocklist {
    public private(set) var exact: Set<String> = []
    public private(set) var suffixes: Set<String> = []
    public var count: Int { exact.count + suffixes.count }

    public init() {}

    /// Accepts hosts files ("0.0.0.0 ads.example"), plain domains, and "||ads.example^" rules.
    public init(text: String) {
        for rawLine in text.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            let line = rawLine.prefix { $0 != UInt8(ascii: "#") }
            let fields = line.split(whereSeparator: { $0 == 32 || $0 == 9 })
            guard let first = fields.first else { continue }
            if fields.count >= 2 {
                guard let address = String(first), ["0.0.0.0", "127.0.0.1", "::", "::1"].contains(address) else { continue }
                for field in fields.dropFirst() {
                    if let name = String(field).flatMap(Self.normalize) { exact.insert(name) }
                }
            } else if var token = String(first) {
                if token.hasPrefix("||"), token.hasSuffix("^") { token = String(token.dropFirst(2).dropLast()) }
                if let name = Self.normalize(token) { suffixes.insert(name) }
            }
        }
    }

    public mutating func merge(_ other: Blocklist) {
        exact.formUnion(other.exact)
        suffixes.formUnion(other.suffixes)
    }

    public func contains(_ name: String) -> Bool {
        exact.contains(name) || Self.matches(name, in: suffixes)
    }

    /// True when the name or any parent domain is in the set.
    public static func matches(_ name: String, in set: Set<String>) -> Bool {
        if set.isEmpty { return false }
        var rest = Substring(name)
        while true {
            if set.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of: ".") else { return false }
            rest = rest[rest.index(after: dot)...]
        }
    }

    /// Cleans up a domain typed by a person or read from a list. Returns nil if it isn't one.
    public static func normalize(_ input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = name.range(of: "://") { name = String(name[scheme.upperBound...]) }
        if let end = name.firstIndex(where: { $0 == "/" || $0 == ":" }) { name = String(name[..<end]) }
        if name.hasPrefix("*.") { name.removeFirst(2) }
        if name.hasSuffix(".") { name.removeLast() }
        guard name.utf8.count <= 253 else { return nil }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.last?.contains(where: { !$0.isNumber }) == true else { return nil }
        for label in labels {
            guard (1...63).contains(label.utf8.count),
                  label.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
            else { return nil }
        }
        return name
    }
}
