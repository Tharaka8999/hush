#!/usr/bin/env python3
"""End-to-end tests for the DNS filter. Uses fake upstream servers on this Mac; needs no internet or admin rights.
Usage: python3 Tests/engine_test.py   (after: swift build --product hush-cli)"""
import os, random, socket, struct, subprocess, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor

CLI = os.path.join(os.path.dirname(__file__), "..", ".build", "debug", "hush-cli")
PORT, GOOD, SPOOF, DEAD = 5391, 5392, 5393, 5394
failures = []

def check(label, ok, detail=""):
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f"  {detail}"))
    if not ok: failures.append(label)

def query(name, qtype=1, qid=None):
    qid = random.randrange(65536) if qid is None else qid
    q = b"".join(bytes([len(l)]) + l.encode() for l in name.split(".")) + b"\0"
    return struct.pack(">HHHHHH", qid, 0x0100, 1, 0, 0, 0) + q + struct.pack(">HH", qtype, 1)

def answer(msg, ip="9.9.9.9", qid=None):
    head = struct.pack(">HHHHHH", struct.unpack(">H", msg[:2])[0] if qid is None else qid, 0x8180, 1, 1, 0, 0)
    return head + msg[12:] + b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 60, 4) + socket.inet_aton(ip)

seen = []
def upstream(port, spoof=False):
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(("127.0.0.1", port))
    def udp():
        while True:
            m, a = u.recvfrom(4096); seen.append(m)
            if spoof:  # a forged reply first, then the genuine one
                u.sendto(answer(m, "6.6.6.6", (struct.unpack(">H", m[:2])[0] + 1) % 65536), a)
            u.sendto(answer(m), a)
    threading.Thread(target=udp, daemon=True).start()
    t = socket.socket(); t.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); t.bind(("127.0.0.1", port)); t.listen()
    def tcp():
        while True:
            c, _ = t.accept()
            m = c.recv(4096)[2:]; r = answer(m); c.sendall(struct.pack(">H", len(r)) + r); c.close()
    threading.Thread(target=tcp, daemon=True).start()

def ask(msg, port=PORT, host="127.0.0.1", timeout=4):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(timeout); s.connect((host, port))
    try: s.send(msg); return s.recv(4096)
    except OSError: return None
    finally: s.close()

def ask_tcp(msgs, port=PORT):
    s = socket.create_connection(("127.0.0.1", port), 5); out = []
    for m in msgs:
        s.sendall(struct.pack(">H", len(m)) + m); n = struct.unpack(">H", s.recv(2, socket.MSG_WAITALL))[0]
        out.append(s.recv(n, socket.MSG_WAITALL))
    s.close(); return out

def rcode(r): return r[3] & 15
def answers(r): return struct.unpack(">H", r[6:8])[0]
def ip(r): return socket.inet_ntoa(r[-4:])

def run(*args):
    p = subprocess.Popen([CLI, *args], stdout=subprocess.PIPE, text=True)
    lines = []
    while True:
        line = p.stdout.readline()
        if not line: raise SystemExit("filter exited: " + "".join(lines))
        lines.append(line)
        if line.startswith("listening"): break
    threading.Thread(target=lambda: [None for _ in p.stdout], daemon=True).start()
    return p, lines

upstream(GOOD); upstream(SPOOF, spoof=True)
hosts = tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False)
hosts.write("# comment\n127.0.0.1 localhost\n0.0.0.0 exact.example # note\r\n||rule.example^\n<html>\n1.2.3.4 notblocked.example\n")
hosts.writelines(f"0.0.0.0 host{i}.bulk.example\n" for i in range(150000)); hosts.close()

p, lines = run("--port", str(PORT), "--list", hosts.name, "--allow", "good.doubleclick.net", "--block", "mine.example",
               "--upstream", f"127.0.0.1#{GOOD}")
print("     " + lines[0].strip())
try:
    r = ask(query("ad.doubleclick.net")); check("blocks ad domain", r and ip(r) == "0.0.0.0" and answers(r) == 1, r)
    r = ask(query("AD.DoubleClick.NET", qid=77)); check("ignores letter case, keeps ID", r and ip(r) == "0.0.0.0" and r[:2] == b"\0\x4d", r)
    r = ask(query("ad.doubleclick.net", 28)); check("blocks IPv6 lookups", r and r[-16:] == bytes(16) and answers(r) == 1, r)
    r = ask(query("ad.doubleclick.net", 65)); check("blocks HTTPS records", r and answers(r) == 0 and rcode(r) == 0, r)
    check("blocked names never leave the Mac", not any(b"\x0bdoubleclick" in m.lower() for m in seen))
    r = ask(query("x.good.doubleclick.net")); check("allow rule wins", r and ip(r) == "9.9.9.9", r)
    r = ask(query("a.mine.example")); check("custom block rule", r and ip(r) == "0.0.0.0", r)
    r = ask(query("notdoubleclick.net")); check("similar names not blocked", r and ip(r) == "9.9.9.9", r)
    r = ask(query("exact.example")); check("hosts entry blocked", r and ip(r) == "0.0.0.0", r)
    r = ask(query("sub.exact.example")); check("hosts entry is exact", r and ip(r) == "9.9.9.9", r)
    r = ask(query("sub.rule.example")); check("adblock-style rule", r and ip(r) == "0.0.0.0", r)
    r = ask(query("notblocked.example")); check("other hosts addresses ignored", r and ip(r) == "9.9.9.9", r)
    r = ask(query("host149999.bulk.example")); check("end of large list blocked", r and ip(r) == "0.0.0.0", r)
    r = ask(query("site.example", qid=4242)); check("forwards normal names, restores ID", r and ip(r) == "9.9.9.9" and r[:2] == struct.pack(">H", 4242), r)
    r = ask(query("use-application-dns.net")); check("Firefox signal", r and rcode(r) == 3, r)
    r = ask(query("n1.selfcheck.hush.internal")); check("self-check name", r and ip(r) == "127.0.0.1", r)
    bad = query("x.example")[:12] + b"\xc0\x0c\0\1\0\1"
    r = ask(bad); check("malformed query gets an error", r and rcode(r) == 1, r)
    for junk in (b"", b"\0", os.urandom(11), b"\xff" * 512, query("a.example")[:-3]): ask(junk, timeout=.1)
    check("survives junk", p.poll() is None and ask(query("ok.example")) is not None)
    rs = ask_tcp([query("ad.doubleclick.net"), query("site.example")]); check("TCP: block and forward on one connection", ip(rs[0]) == "0.0.0.0" and ip(rs[1]) == "9.9.9.9", rs)
    lan = next((a for a in [subprocess.run(["ipconfig", "getifaddr", i], capture_output=True, text=True).stdout.strip() for i in ("en0", "en1")] if a), None)
    if lan: check("not reachable on the network address", ask(query("site.example"), host=lan, timeout=.7) is None)
    started = time.time()
    with ThreadPoolExecutor(100) as pool:
        got = list(pool.map(lambda i: ask(query(f"n{i}.example" if i % 2 else f"n{i}.doubleclick.net")), range(2000)))
    ok = sum(r is not None and ip(r) == ("9.9.9.9" if i % 2 else "0.0.0.0") for i, r in enumerate(got))
    check(f"2000 lookups from 100 clients in {time.time() - started:.2f}s", ok == 2000, f"{ok} correct")
finally: p.kill(); p.wait(); os.unlink(hosts.name)

p, _ = run("--port", str(PORT), "--upstream", f"127.0.0.1#{SPOOF}")
r = ask(query("bank.example")); check("ignores forged reply", r and ip(r) == "9.9.9.9", r); p.kill(); p.wait()

silent = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); silent.bind(("127.0.0.1", DEAD))
p, _ = run("--port", str(PORT), "--upstream", f"127.0.0.1#{DEAD}", "--upstream", f"127.0.0.1#{GOOD}")
r = ask(query("a.example")); check("fails over to the next server", r and ip(r) == "9.9.9.9", r)
t = time.time(); r = ask(query("b.example")); check("remembers the working server", r and time.time() - t < .5, time.time() - t)
q = subprocess.run([CLI, "--port", str(PORT)], capture_output=True, text=True, timeout=10)
check("reports a busy port", q.returncode == 1 and "already using port" in q.stdout, q.stdout); p.kill(); p.wait()

p, _ = run("--port", str(PORT), "--upstream", f"127.0.0.1#{DEAD}")
r = ask(query("c.example")); check("reports failure when no server answers", r and rcode(r) == 2, r); p.kill(); p.wait()

print(f"\n{len(failures)} failed" if failures else "\nAll passed"); sys.exit(bool(failures))
