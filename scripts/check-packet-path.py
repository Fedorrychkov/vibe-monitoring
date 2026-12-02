#!/usr/bin/env python3
"""Exercise the pinned Darwin TUN stack using AF_UNIX sockets and loopback DNS/HTTP fixtures.

Never creates a utun, changes routes/DNS/filter policies, or connects to an external server.
An intentionally invalid interface name prevents a missing FD from opening a real interface.
"""
import json, socket, struct, subprocess, threading, select, tempfile, hashlib
from pathlib import Path

def checksum(b):
    if len(b) % 2:
        b += b'\x00'
    s = sum(struct.unpack('!%dH' % (len(b) // 2), b))
    while s >> 16:
        s = (s & 65535) + (s >> 16)
    return ~s & 65535

def ipv4(payload, proto, src='198.18.0.1', dst='1.1.1.1'):
    h = struct.pack('!BBHHHBBH4s4s', 69, 0, 20 + len(payload), 1, 0, 64, proto, 0, socket.inet_aton(src), socket.inet_aton(dst))
    return b'\x00\x00\x00\x02' + h[:10] + struct.pack('!H', checksum(h)) + h[12:] + payload

def invoke(p, method, config=None):
    payload = {} if config is None else {'xrayJson': json.dumps(config)}
    p.stdin.write(json.dumps({'apiVersion': 3, 'method': method, 'payload': payload}) + '\n')
    p.stdin.flush()
    if not select.select([p.stdout], [], [], 5)[0]:
        raise AssertionError('Core reply timeout')
    r = json.loads(p.stdout.readline())
    assert r.get('success'), r
    return r.get('data')
core = Path(__file__).resolve().parent.parent / 'Vendor/LibXray.xcframework/macos-arm64_x86_64/libXray.a'
if not core.is_file():
    raise RuntimeError('Build the VPN candidate first to fetch the pinned core')
if hashlib.sha256(core.read_bytes()).hexdigest() != '45cb0779449eab82a57de6452b5a6ec8a6d216f6d8d86b8e2f730ea6a590caf9':
    raise RuntimeError('Offline test requires the reviewed pinned libXray binary')
with tempfile.TemporaryDirectory(prefix='vibe-packet-test-') as stage:
    bridge = Path(stage) / 'bridge'
    cfile = Path(stage) / 'bridge.c'
    cfile.write_text('#include <stdio.h>\n#include <stdlib.h>\nextern char* CGoInvoke(char*);\nextern void CGoFree(char*);\nint main(void) {\n char line[262144];\n while (fgets(line,sizeof(line),stdin)) {\n  char *result=CGoInvoke(line);\n  if (!result) return 2;\n  puts(result);fflush(stdout);CGoFree(result);\n }\n return 0;\n}\n')
    subprocess.run(['clang', str(cfile), str(core), '-framework', 'Security', '-framework', 'CoreFoundation', '-lresolv', '-o', str(bridge)], check=True)
    left, right = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    left.settimeout(3)
    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    udp.bind(('127.0.0.1', 0))
    udp.settimeout(4)
    tcpserver = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    tcpserver.bind(('127.0.0.1', udp.getsockname()[1]))
    tcpserver.listen(1)
    tcpserver.settimeout(4)

    def httpserver():
        try:
            c, _ = tcpserver.accept()
            c.settimeout(3)
            with c:
                data = b''
                while b'\r\n\r\n' not in data:
                    chunk = c.recv(4096)
                    if not chunk:
                        raise AssertionError('Fixture connection closed before request headers')
                    data += chunk
                c.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK')
        except TimeoutError:
            pass
    threading.Thread(target=httpserver, daemon=True).start()
    seen = []

    def server():
        try:
            for _ in range(2):
                data, addr = udp.recvfrom(4096)
                seen.append(data)
                udp.sendto(data[:2] + b'\x81\x83' + data[4:], addr)
        except TimeoutError:
            pass
    threading.Thread(target=server, daemon=True).start()
    # Missing FD handling must fail before any real interface can be created.
    config = {'env': {'xray.tun.fd': str(right.fileno())}, 'log': {'loglevel': 'none'}, 'inbounds': [{'tag': 'vibe-tun', 'protocol': 'tun', 'port': 0, 'settings': {'name': 'offline-socket-fixture', 'mtu': 1400}}], 'outbounds': [{'tag': 'proxy', 'protocol': 'freedom', 'settings': {'redirect': f'127.0.0.1:{udp.getsockname()[1]}'}}], 'routing': {'domainStrategy': 'AsIs', 'rules': [{'type': 'field', 'inboundTag': ['vibe-tun'], 'outboundTag': 'proxy'}]}}
    p = subprocess.Popen([str(bridge)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, pass_fds=(right.fileno(),))
    try:
        print('start:', invoke(p, 'runXray', config))
        query = b'\x124\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x07example\x07invalid\x00\x00\x01\x00\x01'
        left.send(ipv4(struct.pack('!HHHH', 53001, 53, len(query) + 8, 0) + query, 17))
        reply = left.recv(65536)
        assert reply[:4] == b'\x00\x00\x00\x02'
        h = (reply[4] & 15) * 4
        udp_reply = reply[4 + h:]
        assert struct.unpack('!HH', udp_reply[:4]) == (53, 53001), udp_reply[:8]
        assert udp_reply[8:12] == b'\x124\x81\x83', udp_reply[8:12]
        assert seen == [query]
        print('PASS: IPv4 UDP/DNS packet reached the loopback fixture and returned through the supplied descriptor.')
        src6 = socket.inet_pton(socket.AF_INET6, 'fd74:7662:6500::1')
        dst6 = socket.inet_pton(socket.AF_INET6, '2606:4700:4700::1111')
        u = struct.pack('!HHHH', 53002, 53, len(query) + 8, 0) + query
        check = checksum(src6 + dst6 + struct.pack('!I3xB', len(u), 17) + u) or 65535
        u = u[:6] + struct.pack('!H', check) + u[8:]
        left.send(b'\x00\x00\x00\x1e' + struct.pack('!IHBB', 1610612736, len(u), 17, 64) + src6 + dst6 + u)
        reply = left.recv(65536)
        assert reply[:4] == b'\x00\x00\x00\x1e' and reply[4] >> 4 == 6
        assert reply[12:28] == dst6 and reply[28:44] == src6
        assert reply[52:56] == b'\x124\x81\x83'
        assert seen == [query, query]
        print('PASS: IPv6 UDP/DNS request and response crossed the synthetic TUN descriptor.')

        def tcp(seq, ack, flags, data=b''):
            h = struct.pack('!HHIIBBHHH', 53002, 443, seq, ack, 5 << 4, flags, 65535, 0, 0)
            pseudo = socket.inet_aton('198.18.0.1') + socket.inet_aton('1.1.1.1') + struct.pack('!BBH', 0, 6, len(h) + len(data))
            h = h[:16] + struct.pack('!H', checksum(pseudo + h + data)) + h[18:]
            return ipv4(h + data, 6)
        left.send(tcp(1000, 0, 2))
        reply = left.recv(65536)
        t = reply[4 + (reply[4] & 15) * 4:]
        assert t[13] & 18 == 18, t[:20]
        seq, ack = struct.unpack('!II', t[4:12])
        assert ack == 1001
        request = b'GET /offline HTTP/1.1\r\nHost: fixture.invalid\r\nConnection: close\r\n\r\n'
        left.send(tcp(1001, seq + 1, 16))
        left.send(tcp(1001, seq + 1, 24, request))
        content = b''
        for _ in range(10):
            reply = left.recv(65536)
            t = reply[4 + (reply[4] & 15) * 4:]
            payload = t[(t[12] >> 4) * 4:]
            if payload:
                content += payload
                rseq = struct.unpack('!I', t[4:8])[0]
                left.send(tcp(1001 + len(request), rseq + len(payload) + (1 if t[13] & 1 else 0), 16))
            if b'\r\n\r\nOK' in content:
                break
        assert content.startswith(b'HTTP/1.1 200 OK') and content.endswith(b'OK'), content
        print('PASS: IPv4 TCP handshake, HTTP request and HTTP response crossed the synthetic TUN descriptor.')
        print('stop:', invoke(p, 'stopXray'))
    finally:
        p.terminate()
        try:
            p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
        for s in [left, right, udp, tcpserver]:
            s.close()
