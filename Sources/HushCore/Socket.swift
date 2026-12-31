import Foundation

/// A numeric DNS server address such as "8.8.8.8", "fe80::1%en0", or "127.0.0.1#5300" for tests.
public struct Upstream: Equatable, Sendable {
    public let text: String
    let bytes: [UInt8]
    let family: Int32

    public init?(_ text: String) {
        let parts = text.split(separator: "#", maxSplits: 1).map(String.init)
        guard let host = parts.first else { return nil }
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, parts.count > 1 ? parts[1] : "53", &hints, &result) == 0, let info = result else { return nil }
        defer { freeaddrinfo(result) }
        self.text = text
        family = info.pointee.ai_family
        bytes = [UInt8](UnsafeRawBufferPointer(start: info.pointee.ai_addr, count: Int(info.pointee.ai_addrlen)))
    }

    /// Opens a socket connected to the server, so the system drops packets from anyone else.
    func open(type: Int32, timeout: Double) -> Int32? {
        let fd = socket(family, type, 0)
        guard fd >= 0 else { return nil }
        setTimeout(fd, timeout)
        let status = bytes.withUnsafeBytes {
            connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(bytes.count))
        }
        guard status == 0 else { close(fd); return nil }
        return fd
    }
}

func setTimeout(_ fd: Int32, _ seconds: Double) {
    var time = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
}

func readExactly(_ fd: Int32, _ count: Int) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
        let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + done, count - done, 0) }
        if n <= 0 { return nil }
        done += n
    }
    return buffer
}

/// Sends a DNS message with the two-byte length used over TCP.
func writeFramed(_ fd: Int32, _ message: [UInt8]) -> Bool {
    let framed = [UInt8(message.count >> 8), UInt8(message.count & 0xFF)] + message
    var done = 0
    while done < framed.count {
        let n = framed.withUnsafeBytes { send(fd, $0.baseAddress! + done, framed.count - done, 0) }
        if n <= 0 { return false }
        done += n
    }
    return true
}

func readFramed(_ fd: Int32) -> [UInt8]? {
    guard let header = readExactly(fd, 2) else { return nil }
    return readExactly(fd, Int(header[0]) << 8 | Int(header[1]))
}
