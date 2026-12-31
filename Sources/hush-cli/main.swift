// Runs the filter in a terminal for testing. It never changes the Mac's DNS settings.
import Foundation
import HushCore

setvbuf(stdout, nil, _IOLBF, 0)
var port: UInt16 = 5300
var upstreams: [Upstream] = []
var list = Blocklist(text: starterList)
var allowed: Set<String> = [], blocked: Set<String> = []
var args = CommandLine.arguments.dropFirst().makeIterator()

while let flag = args.next() {
    guard let value = args.next() else { fatalError("\(flag) needs a value") }
    switch flag {
    case "--port": port = UInt16(value)!
    case "--upstream": upstreams.append(Upstream(value)!)
    case "--list":
        let began = Date()
        list.merge(Blocklist(text: try! String(contentsOfFile: value, encoding: .utf8)))
        print("loaded \(list.count) in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
    case "--allow": allowed.insert(Blocklist.normalize(value)!)
    case "--block": blocked.insert(Blocklist.normalize(value)!)
    default: fatalError("unknown option \(flag)")
    }
}

let policy = Policy()
policy.setBlocklist(list)
policy.setRules(allowed: allowed, blocked: blocked)
let system = SystemDNS {}
let server = DNSServer(policy: policy, port: port)
server.setUpstreams(upstreams.isEmpty ? system.servers() : upstreams)
server.onEvent = { print($0.blocked ? "BLOCK" : "allow", $0.name) }
do { try server.start() } catch { print("error: \(error.localizedDescription)"); exit(1) }
print("listening on \(port), forwarding to \((upstreams.isEmpty ? system.servers() : upstreams).map(\.text))")
dispatchMain()
