# Packet-flow investigation and 0.3.16 candidate

## Evidence from the failed 0.3.15 attempt

On 1 December, 23:58–23:59 Moscow time, the tunnel started and the lock renewed its binding. Two provider-side HTTPS probes through the selected Xray outbound completed with validated TLS, HTTP 302 (redirect not followed), in 362 and 276 ms. The menu application's requests stalled during DNS; a check to a numeric IPv4 address also retransmitted TCP SYN without establishing a connection. Therefore DNS alone cannot explain the outage. The app requested reconnect after failed checks.

This establishes that the outbound could relay provider-originated HTTPS. It does not establish that system packets reached Xray or that reply packets returned to applications. There were no packet-path counters in that build, so the exact failing boundary cannot be proved from those logs.

## Candidate change

Use the public `NEPacketTunnelFlow` packet API instead of reading and writing the system utun descriptor directly. `VPNPacketBridge` moves batches between this API and a private nonblocking AF_UNIX datagram pair. Xray receives the peer descriptor and handles Darwin's four-byte address-family framing. Xray duplicates that descriptor; the bridge owns the original. The same bridge survives in-place core restarts. Stop shuts down the core first, then the bridge; late callbacks cannot restart packet reads.

Queues are bounded by socket buffers; congestion and malformed frames are dropped and counted. No packet content, DNS names, browsing destinations or credentials are recorded. The dashboard, provider status and fixed-format health logs expose aggregate counts: packets read from the system, sent to Xray, received from Xray, accepted by the system writer, and dropped. Successful writePackets means macOS accepted the batch, not that an application consumed it.

Lock policies, resolver addresses and routing rules are unchanged. Identifying the utun name is still necessary to bind the lock; ambiguous names fail closed. No direct Internet fallback is added.

## Verification

- Bridge tests cover IPv4/IPv6 framing in both directions, malformed data, rejected writes, bounded congestion, idempotent start/stop and late callbacks.
- `python3 scripts/check-packet-path.py` verifies the pinned core's binary hash, then starts that core in a separate process with a supplied AF_UNIX descriptor. IPv4/IPv6 UDP DNS fixtures and an IPv4 TCP handshake/HTTP exchange use loopback servers only. An invalid interface name prevents accidental native utun creation if FD handling breaks. No subscription or real server is used; no routes, DNS, Network Extension policies or filter settings are changed.
- Existing configuration and security tests remain required.

The offline checks exercise the local bridge and native stack separately. They do not prove packet-flow delivery by macOS, real-server UDP support, recovery or absence of leaks. Device validation remains required before calling this an outage fix.

## Next device check (after explicit installation approval)

While an alternative connection is available, install/update the candidate components. Test our VPN alone on the same node; record server-probe and packet-counter results alongside DNS/HTTPS checks. No system-to-core packets points to capture; system-to-core without core-to-system points to native processing/upstream; core replies rejected by the system writer points to delivery. Do not remove the lock to mask the symptom. Stop after a bounded failed check and restore access through Allow direct Internet before enabling the other VPN.

Primary references: [NEPacketTunnelFlow](https://developer.apple.com/documentation/networkextension/nepackettunnelflow), [pinned Darwin TUN implementation](https://github.com/XTLS/Xray-core/blob/676eaf66f8f0/proxy/tun/tun_darwin.go).
