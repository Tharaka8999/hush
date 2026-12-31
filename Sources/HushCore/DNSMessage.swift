import Foundation

/// The parts of a DNS query the filter needs. Everything else is forwarded untouched.
public struct DNSQuery {
    public let id: UInt16
    public let name: String   // lowercase, no trailing dot
    public let type: UInt16
    let questionEnd: Int      // offset just past the first question

    public enum ParseError: Error { case ignore, malformed }

    public init(_ data: [UInt8]) throws {
        guard data.count >= 12, data[2] & 0x80 == 0 else { throw ParseError.ignore }
        id = UInt16(data[0]) << 8 | UInt16(data[1])
        guard data[4] == 0, data[5] == 1,
              let (name, end) = DNSQuery.readName(data, at: 12), end + 4 <= data.count
        else { throw ParseError.malformed }
        self.name = name
        type = UInt16(data[end]) << 8 | UInt16(data[end + 1])
        questionEnd = end + 4
    }

    /// Reads an uncompressed name. Questions never need compression pointers, so they are rejected.
    static func readName(_ data: [UInt8], at start: Int) -> (String, Int)? {
        var i = start
        var out: [UInt8] = []
        while i < data.count {
            let length = Int(data[i])
            i += 1
            if length == 0 { return (String(decoding: out, as: UTF8.self), i) }
            guard length <= 63, i + length <= data.count, i + length - start <= 254 else { return nil }
            if !out.isEmpty { out.append(UInt8(ascii: ".")) }
            for byte in data[i..<(i + length)] {
                out.append((65...90).contains(byte) ? byte + 32 : byte)
            }
            i += length
        }
        return nil
    }
}

public enum DNSReply {
    static let noError: UInt8 = 0, formatError: UInt8 = 1, serverFailure: UInt8 = 2, noSuchName: UInt8 = 3

    /// Builds a reply with no answers.
    static func empty(to data: [UInt8], query: DNSQuery?, code: UInt8) -> [UInt8] {
        let recursionDesired = data[2] & 0x01
        let opcode = data[2] & 0x78
        var reply: [UInt8] = [data[0], data[1], 0x80 | opcode | recursionDesired, 0x80 | code,
                              0, query == nil ? 0 : 1, 0, 0, 0, 0, 0, 0]
        if let query { reply += data[12..<query.questionEnd] }
        return reply
    }

    /// Answers A and AAAA queries with a fixed address; other types get an empty answer.
    static func address(to data: [UInt8], query: DNSQuery, v4: [UInt8], v6: [UInt8]?, ttl: UInt8) -> [UInt8] {
        var reply = empty(to: data, query: query, code: noError)
        let address: [UInt8]
        switch query.type {
        case 1: address = v4
        case 28: guard let v6 else { return reply }; address = v6
        default: return reply
        }
        reply[7] = 1
        reply += [0xC0, 0x0C, data[query.questionEnd - 4], data[query.questionEnd - 3], 0, 1,
                  0, 0, 0, ttl, 0, UInt8(address.count)]
        return reply + address
    }

    /// The short lifetime lets an "Allow" click take effect within seconds.
    static func blocked(to data: [UInt8], query: DNSQuery) -> [UInt8] {
        address(to: data, query: query, v4: [0, 0, 0, 0], v6: [UInt8](repeating: 0, count: 16), ttl: 10)
    }
}
