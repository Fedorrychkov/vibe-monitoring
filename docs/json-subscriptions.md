# JSON subscriptions: next development stage

Requested after the XHTTP integration. **Not implemented in 0.3.15.** The current importer accepts plain/Base64 share links. A provider may expose an additional JSON subscription without changing the existing link-list endpoint.

## Import boundary

- Recognize individual Xray profiles, arrays of Xray profiles, and an explicit documented subscription envelope. Detect unsupported formats and keep the saved subscription unchanged on failure.
- Extract supported proxy nodes and safe display metadata. Never pass the provider's full JSON to `runXray` or `testXray`; generate the app's own tunnel configuration from validated nodes.
- Keep local Direct rules, lock enforcement, DNS policy, protected local probes and recovery. Do not copy imported inbounds, DNS, routing, logs, file paths, executables, API listeners or direct fallbacks.
- Apply the same node security checks and bounded input/node limits as link imports. Report skipped nodes and reasons without logging credentials or subscription URLs.
- Treat sing-box and Clash as separate schemas. Accepting Xray JSON does not imply compatibility with either.

## Auto pools and descriptions

An imported balancer is not automatically equivalent to the app's current failover. Map only a documented subset into local named pools with explicit members and selection behavior. Show unsupported strategies rather than silently changing them. Keep ordinary and BS pools distinct; do not blend personal work routes into a shared pool. Preserve reviewed descriptions/announcements as plain text with length limits.

The current lock binds one selected node. Multi-node parallel balancing and downloads through another host require a separate lock/design review; JSON import must not widen the lock's allowlist implicitly.

## Acceptance checks

Use fictional profiles: supported protocols, mixed/empty lists, arrays/envelopes, invalid JSON, oversized/deep input, duplicate nodes, unsafe TLS, nested XHTTP downloads, file-reading settings, arbitrary inbound/routing/DNS/API entries and missing pool members. Verify save-on-success only, unchanged local routing, and bounded work. Validate generated configurations with the pinned core without starting a tunnel. Then test switching/recovery and packet-level leaks on a device before enabling automatic pools.
