import Foundation

/// Answers DNS queries from this Mac: blocked names locally, everything else via the network's own servers.
public final class DNSServer: @unchecked Sendable {
    public struct Event: Sendable {
        public let name: String
        public let blocked: Bool
        public init(name: String, blocked: Bool) { self.name = name; self.blocked = blocked }
    }

    public enum StartError: LocalizedError {
        case portInUse(UInt16), system(String)
        public var errorDescription: String? {
            switch self {
            case .portInUse(let port): return "Another app is already using port \(port). Internet Sharing, dnsmasq and other DNS tools do this."
            case .system(let message): return "The filter couldn't start: \(message)"
            }
        }
    }

    public var onEvent: (@Sendable (Event) -> Void)?

    private let policy: Policy
    private let port: UInt16
    private let lock = NSLock()
    private var upstreams: [Upstream] = []
    private var preferred = 0
    private var active = 0
    private var sources: [DispatchSourceRead] = []
    private let listenQueue = DispatchQueue(label: "hush.listen")
    private let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 64
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private static let maxPending = 1000, maxConnections = 32
    private static let udpTimeout = 1.5, tcpTimeout = 4.0

    public init(policy: Policy, port: UInt16 = 53) {
        self.policy = policy
        self.port = port
    }

    public func setUpstreams(_ servers: [Upstream]) {
        lock.withLock {
            guard servers != upstreams else { return }
            upstreams = servers
            preferred = 0
        }
    }

    public func start() throws {
        let udp = try listen(SOCK_DGRAM)
        let tcp: Int32
        do { tcp = try listen(SOCK_STREAM) } catch { close(udp); throw error }
        sources = [source(udp) { [weak self] in self?.receiveUDP(udp) },
                   source(tcp) { [weak self] in self?.acceptTCP(tcp) }]
    }

    public func stop() {
        sources.forEach { $0.cancel() }
        sources = []
    }

    // MARK: Listening

    /// macOS lets ordinary apps use port 53 only on the wildcard address, so the socket is
    /// tied to the loopback interface instead. Other devices on the network can't reach it.
    private func listen(_ type: Int32) throws -> Int32 {
        let fd = socket(AF_INET, type, 0)
        guard fd >= 0 else { throw StartError.system(String(cString: strerror(errno))) }
        func fail() -> StartError {
            let code = errno
            close(fd)
            return code == EADDRINUSE ? .portInUse(port) : .system(String(cString: strerror(code)))
        }
        var loopback = if_nametoindex("lo0")
        guard loopback != 0,
              setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &loopback, socklen_t(MemoryLayout<UInt32>.size)) == 0
        else { throw fail() }
        if type == SOCK_STREAM {
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard status == 0, type == SOCK_DGRAM || Darwin.listen(fd, 64) == 0 else { throw fail() }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    private func source(_ fd: Int32, handler: @escaping () -> Void) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: listenQueue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private static func isLoopback(_ address: sockaddr_in) -> Bool {
        UInt32(bigEndian: address.sin_addr.s_addr) >> 24 == 127
    }

    private func receiveUDP(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
            }
            guard n >= 0 else { return }
            guard Self.isLoopback(peer) else { continue }
            let message = Array(buffer[0..<n])
            let client = peer
            // Local answers go straight back; only forwarding needs a worker.
            switch decide(message) {
            case .drop: continue
            case .reply(let reply): sendUDP(fd, reply, to: client)
            case .forward(let query):
                guard workers.operationCount < Self.maxPending else {
                    sendUDP(fd, DNSReply.empty(to: message, query: query, code: DNSReply.serverFailure), to: client)
                    continue
                }
                workers.addOperation { [weak self] in
                    guard let self else { return }
                    let reply = self.forward(message, query, over: SOCK_DGRAM)
                    self.listenQueue.async {
                        // Skipped after stop(), when the descriptor may belong to something else.
                        if !self.sources.isEmpty { self.sendUDP(fd, reply, to: client) }
                    }
                }
            }
        }
    }

    private func sendUDP(_ fd: Int32, _ message: [UInt8], to client: sockaddr_in) {
        var client = client
        _ = withUnsafePointer(to: &client) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private func acceptTCP(_ fd: Int32) {
        while true {
            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let connection = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &length) }
            }
            guard connection >= 0 else { return }
            let admitted = Self.isLoopback(peer) && lock.withLock { () -> Bool in
                guard active < Self.maxConnections else { return false }
                active += 1
                return true
            }
            guard admitted else { close(connection); continue }
            _ = fcntl(connection, F_SETFL, fcntl(connection, F_GETFL) & ~O_NONBLOCK)
            setTimeout(connection, Self.tcpTimeout)
            Thread.detachNewThread { [weak self] in
                defer {
                    close(connection)
                    self?.lock.withLock { self?.active -= 1 }
                }
                while let self, let message = readFramed(connection) {
                    let reply: [UInt8]
                    switch self.decide(message) {
                    case .drop: return
                    case .reply(let answer): reply = answer
                    case .forward(let query): reply = self.forward(message, query, over: SOCK_STREAM)
                    }
                    guard writeFramed(connection, reply) else { return }
                }
            }
        }
    }

    // MARK: Answering

    private enum Action { case drop, reply([UInt8]), forward(DNSQuery) }

    private func decide(_ message: [UInt8]) -> Action {
        let query: DNSQuery
        do { query = try DNSQuery(message) }
        catch DNSQuery.ParseError.malformed {
            return .reply(DNSReply.empty(to: message, query: nil, code: DNSReply.formatError))
        } catch { return .drop }

        switch policy.verdict(for: query.name) {
        case .selfCheck:
            return .reply(DNSReply.address(to: message, query: query, v4: [127, 0, 0, 1], v6: nil, ttl: 0))
        case .noSuchName:
            return .reply(DNSReply.empty(to: message, query: query, code: DNSReply.noSuchName))
        case .block:
            onEvent?(Event(name: query.name, blocked: true))
            return .reply(DNSReply.blocked(to: message, query: query))
        case .allow:
            onEvent?(Event(name: query.name, blocked: false))
            return .forward(query)
        }
    }

    /// Tries each server in turn, starting with the one that last worked.
    private func forward(_ message: [UInt8], _ query: DNSQuery, over type: Int32) -> [UInt8] {
        let (servers, first) = lock.withLock { (upstreams, preferred) }
        for offset in servers.indices {
            let index = (first + offset) % servers.count
            var outgoing = message
            let id = UInt16.random(in: .min ... .max)
            outgoing[0] = UInt8(id >> 8)
            outgoing[1] = UInt8(id & 0xFF)
            guard var reply = exchange(outgoing, query, with: servers[index], type) else { continue }
            if offset != 0 { lock.withLock { if upstreams == servers { preferred = index } } }
            reply[0] = message[0]
            reply[1] = message[1]
            return reply
        }
        return DNSReply.empty(to: message, query: query, code: DNSReply.serverFailure)
    }

    private func exchange(_ message: [UInt8], _ query: DNSQuery, with server: Upstream, _ type: Int32) -> [UInt8]? {
        let timeout = type == SOCK_DGRAM ? Self.udpTimeout : Self.tcpTimeout
        guard let fd = server.open(type: type, timeout: timeout) else { return nil }
        defer { close(fd) }

        if type == SOCK_STREAM {
            guard writeFramed(fd, message), let reply = readFramed(fd), Self.answers(reply, message, query) else { return nil }
            return reply
        }
        guard send(fd, message, message.count, 0) == message.count else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 65535)
        while Date() < deadline {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 { return nil }
            let reply = Array(buffer[0..<n])
            if Self.answers(reply, message, query) { return reply }
        }
        return nil
    }

    /// Checks that a reply belongs to the query, so stray or forged packets are ignored.
    private static func answers(_ reply: [UInt8], _ message: [UInt8], _ query: DNSQuery) -> Bool {
        guard reply.count >= 12, reply[0] == message[0], reply[1] == message[1], reply[2] & 0x80 != 0 else { return false }
        if reply[4] == 0, reply[5] == 0 { return reply[3] & 0x0F != 0 } // some errors omit the question
        guard let (name, end) = DNSQuery.readName(reply, at: 12), end + 2 <= reply.count else { return false }
        return name == query.name && UInt16(reply[end]) << 8 | UInt16(reply[end + 1]) == query.type
    }
}
