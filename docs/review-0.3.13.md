# Local routing candidate review (0.3.13 / 18)

Reviewed the seven local `vpn-routing` commits through `6880998` on top of main `6a2ced9`.
This is an experimental local build, not a published or device-certified release.
The user's active Happ VPN must remain connected. Do not activate/replace the tunnel or filter,
enable protection, alter routing settings, or perform crash/failover tests during preparation.

## Corrections

- **Direct-egress expiry:** evaluate the binding lease on every packet, including physical-interface
  packets. The original new test first sent a utun packet, which masked a physical-only stale lease.
  With direct egress enabled, also check the bound interface's current kernel index. A disappeared
  or reassigned interface closes physical egress without waiting for the lease or UI polling.
- **Health transport:** force the fixed probe destination `1.1.1.1` through the proxy ahead of user
  rules. A hostname/SNI-only exception is insufficient when routing defaults to direct and a name
  cannot be sniffed. The probe uses an unauthenticated HEAD request to
  `https://1.1.1.1/cdn-cgi/trace`; redirects are not followed. TLS-valid 2xx/3xx responses establish
  endpoint reachability. The body is not recorded. This measures reachability via one endpoint,
  not the speed or availability of every site. Cloudflare documents its diagnostic endpoint at
  <https://developers.cloudflare.com/fundamentals/reference/cdn-cgi-endpoint/>.
- **Routing acknowledgements:** require running provider health with the exact canonical settings
  fingerprint. Old/mismatched/stopped providers cannot acknowledge a successful update. Failure
  attempts to close direct egress and leaves an unconfirmed state. Cancelled pending edits stop
  waiting instead of spinning on a cancelled sleep.
- **Failover:** only consider candidates with a successful check in the last 15 minutes; untested,
  stale and recently failed candidates are not called healthy. Switch attempts, confirmations and
  failures are distinct history events. A notification no longer claims success before confirmation.
  A delayed check cannot trigger a switch after protection is disabled or rules/server change.
- **Bounds and privacy:** include all 200 supported related domains plus the main domain in engine
  rules; reject oversized Unicode labels before Punycode work; normalize canonically equivalent
  Unicode spellings. Do not save malformed/oversized edits. Expired history can be pruned even
  when every event is old. Disabling observation discards a pending browser read. Close the FIFO's
  idle writer on stop/observation shutdown, terminate on EOF, and release its reader descriptor.
- **UI:** related-domain suggestions are labelled as temporal observations requiring review,
  rather than proof that a page loaded a domain. History reports switch attempts accurately.
- **Packaging:** all three bundles use version 0.3.13/build 18 and versioned .18 Mach services.

## Validation

- 124 Swift tests, including the physical-first expiry regression, interface disappearance/reuse,
  exact provider acknowledgement, fixed health routing, boundary domain and failover cases.
- 7 Python build-script tests.
- Monitoring and VPN release builds, including VibeTunnel and VibeLock.
- Pinned Xray constructor validation for four fictional protocol samples and three routing modes;
  no `runXray`, listener or TUN was started by the fixture utility.
- Routing/history demos rendered from synthetic data. They do not read live browser tabs or journals.

The remaining non-disruptive packaging checks are signing/notarization and installed metadata checks.
Actual device crash, restart, network change, domain/sniffing and failover acceptance are outstanding.
No continuous leak-free or instantaneous kill-switch guarantee follows from unit tests or signing.

## Known practical limits

Domain routes require an observable name; ECH/unsniffable connections follow the configured default.
Suggestions correlate timing, not browser request ownership. Application-based routing is not implemented.
Failover can only choose a recently tested node. The existing in-place switch path needs a responsive
provider and endpoint resolution; a hung core or failed DNS through the old server may still require
manual recovery. There is no implicit direct-DNS escape to work around this.

Direct egress remains an experimental extension of the independent lock: live binding/lease and
the OS include-all policy must be tested together on-device. The original automatic failover and
browser permissions need a separately approved test window; preparation while Happ is active
does not test them.
