import XCTest
@testable import VibeMonitoringCore

final class NetworkLockRuntimeTests: XCTestCase {
    private let node = String(repeating: "a", count: 64)
    private func permits(_ runtime: NetworkLockRuntime, interface: String = "utun7", index: UInt32 = 7) -> Bool {
        Data().withUnsafeBytes { runtime.allows(interface: interface, interfaceIndex: index, outbound: true, packet: $0, linkLayer: .ip) }
    }
    func testRestartDoesNotTrustSavedTunnelNameAndNeedsMatchingLiveBinding() throws {
        let policy = try NetworkLockPolicy(mode: .protected, tunnelInterface: "utun7", nodeID: node)
        let runtime = NetworkLockRuntime()
        runtime.install(policy, active: true)
        XCTAssertTrue(runtime.health().confirms(policy))
        XCTAssertNil(runtime.health().tunnelInterface)
        XCTAssertFalse(permits(runtime))
        XCTAssertFalse(runtime.bind(try .init(nodeID: String(repeating: "b", count: 64), interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(permits(runtime))
        XCTAssertFalse(permits(runtime, interface: "utun8"))
        runtime.install(nil, active: false)
        runtime.install(policy, active: true)
        XCTAssertFalse(permits(runtime))
    }
    func testPauseAndInvalidPolicyDiscardBindingAndNeverPermitDirectTraffic() throws {
        let runtime = NetworkLockRuntime()
        runtime.install(try .init(mode: .directAllowed), active: true)
        XCTAssertTrue(permits(runtime, interface: "en0"))
        let paused = try NetworkLockPolicy(mode: .paused)
        runtime.install(paused, active: true)
        XCTAssertTrue(runtime.health().confirms(paused))
        XCTAssertFalse(permits(runtime))
        XCTAssertFalse(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        runtime.install(nil, active: true)
        XCTAssertFalse(runtime.health().validPolicy)
        XCTAssertFalse(runtime.health().confirms(paused))
        XCTAssertFalse(permits(runtime, interface: "en0"))
    }
    func testTransitionKeepsOnlyExistingLiveInterfaceAndChangesAllowedNode() throws {
        let runtime = NetworkLockRuntime()
        runtime.install(try .init(mode: .protected, nodeID: node), active: true)
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        let next = String(repeating: "b", count: 64)
        let policy = try NetworkLockPolicy(mode: .protected, tunnelInterface: "utun7", nodeID: next)
        runtime.install(policy, active: true)
        XCTAssertTrue(permits(runtime))
        XCTAssertFalse(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(runtime.bind(try .init(nodeID: next, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(runtime.health().confirms(policy))
        XCTAssertFalse(runtime.health().confirms(try .init(mode: .protected, nodeID: next)))
        runtime.install(try .init(mode: .protected, tunnelInterface: "utun8", nodeID: next), active: true)
        XCTAssertFalse(permits(runtime, interface: "utun8"))
    }

    func testReloadOfSameUnboundSavedPolicyKeepsAuthenticatedLiveBinding() throws {
        let policy = try NetworkLockPolicy(mode: .protected,
                                          endpoints: [.init(ip: "192.0.2.1", port: 443)], nodeID: node)
        let runtime = NetworkLockRuntime()
        runtime.install(policy, active: true)
        XCTAssertNil(runtime.health().tunnelInterface)
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))

        let reloaded = try NetworkLockPolicy.decode(policy.encoded())
        runtime.install(reloaded, active: true)
        XCTAssertTrue(runtime.health().confirms(policy))
        XCTAssertEqual(runtime.health().tunnelInterface, "utun7")
        XCTAssertTrue(permits(runtime))
        XCTAssertFalse(permits(runtime, interface: "utun8"))
        XCTAssertFalse(permits(runtime, interface: "en0"))
        XCTAssertEqual(runtime.health().preservedPolicyReloads, 1)
        let health = try JSONDecoder().decode(NetworkLockHealth.self, from: JSONEncoder().encode(runtime.health()))
        XCTAssertEqual(health.preservedPolicyReloads, 1)

        runtime.install(nil, active: false)
        runtime.install(reloaded, active: true)
        XCTAssertNil(runtime.health().tunnelInterface)
        XCTAssertFalse(permits(runtime))
    }

    func testChangedOrInactiveSavedPolicyCannotReuseImplicitBinding() throws {
        let endpoint = try NetworkLockEndpoint(ip: "192.0.2.1", port: 443)
        let original = try NetworkLockPolicy(mode: .protected, endpoints: [endpoint], nodeID: node)
        let cases: [(NetworkLockPolicy, Bool)] = [
            (try .init(mode: .protected, endpoints: [endpoint], nodeID: node), true),
            (try .init(mode: .protected, endpoints: [endpoint], revision: original.revision,
                       nodeID: String(repeating: "b", count: 64)), true),
            (try .init(mode: .protected, endpoints: [.init(ip: "192.0.2.2", port: 443)],
                       revision: original.revision, nodeID: node), true),
            (try .init(mode: .protected, endpoints: [endpoint], tunnelInterface: "utun8",
                       revision: original.revision, nodeID: node), true),
            (original, false),
            (try .init(mode: .protected, endpoints: [endpoint], tunnelInterface: "utun7",
                       revision: original.revision, nodeID: node), false),
        ]
        for (policy, active) in cases {
            let runtime = NetworkLockRuntime()
            runtime.install(original, active: true)
            XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
            runtime.install(policy, active: active)
            XCTAssertNil(runtime.health().tunnelInterface)
            XCTAssertFalse(permits(runtime))
            XCTAssertFalse(permits(runtime, interface: "utun8"))
            XCTAssertFalse(permits(runtime, interface: "en0"))
        }
    }

    func testBindingLeaseExpiresWhenProviderStopsRenewing() throws {
        let clock = TestClock()
        let runtime = NetworkLockRuntime(lease: 10, clock: { clock.now })
        let policy = try NetworkLockPolicy(mode: .protected, endpoints: [.init(ip: "192.0.2.1", port: 443)], nodeID: node)
        runtime.install(policy, active: true)
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        clock.now = 9
        XCTAssertTrue(permits(runtime))
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7))) // Renewal extends the lease.
        clock.now = 18
        XCTAssertTrue(permits(runtime))
        XCTAssertEqual(runtime.health().tunnelInterface, "utun7")
        // Our provider is gone; the reused utun name must not stay allowed wholesale.
        clock.now = 19
        XCTAssertFalse(permits(runtime))
        XCTAssertNil(runtime.health().tunnelInterface)
        XCTAssertTrue(runtime.health().confirms(policy))
        XCTAssertEqual(runtime.health().expiredBindings, 1)
        XCTAssertFalse(permits(runtime, interface: "en0"))
        // An explicit saved interface cannot revive an expired binding.
        runtime.install(try .init(mode: .protected, endpoints: policy.endpoints, tunnelInterface: "utun7",
                                  revision: policy.revision, nodeID: node), active: true)
        XCTAssertFalse(permits(runtime))
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(permits(runtime))
    }

    func testResolverEgressClosesWhenTheLeaseExpires() throws {
        let clock = TestClock()
        let runtime = NetworkLockRuntime(lease: 10, clock: { clock.now })
        runtime.install(try NetworkLockPolicy(mode: .protected, endpoints: [.init(ip: "192.0.2.1", port: 443)], nodeID: node), active: true)
        var https = [UInt8](repeating: 0, count: 40)
        https[0] = 0x45; https[3] = 40; https[9] = 6; https[32] = 0x50
        https.replaceSubrange(16..<20, with: [1, 1, 1, 1]); https[22] = 1; https[23] = 187 // port 443
        func resolver() -> Bool {
            https.withUnsafeBytes { runtime.allows(interface: "en0", interfaceIndex: 4, outbound: true, packet: $0, linkLayer: .ip) }
        }
        XCTAssertFalse(resolver())
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(resolver())
        clock.now = 11
        XCTAssertFalse(resolver())
    }

    func testPreservedInterfaceDuringServerChangeKeepsExistingLease() throws {
        let clock = TestClock()
        let runtime = NetworkLockRuntime(lease: 10, clock: { clock.now })
        runtime.install(try .init(mode: .protected, nodeID: node), active: true)
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        let next = String(repeating: "b", count: 64)
        clock.now = 5
        runtime.install(try .init(mode: .protected, tunnelInterface: "utun7", nodeID: next), active: true)
        XCTAssertTrue(permits(runtime))
        clock.now = 10 // A policy change is not a provider renewal.
        XCTAssertFalse(permits(runtime))
        XCTAssertTrue(runtime.bind(try .init(nodeID: next, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(permits(runtime))
    }

    func testReusedInterfaceNameCannotInheritLiveLeaseWithAnotherIndex() throws {
        let clock = TestClock()
        let runtime = NetworkLockRuntime(lease: 10, clock: { clock.now })
        let policy = try NetworkLockPolicy(mode: .protected, nodeID: node)
        runtime.install(policy, active: true)
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(permits(runtime))
        clock.now = 1 // The old lease is still valid, but the kernel interface is a different one.
        XCTAssertFalse(permits(runtime, index: 8))
        XCTAssertNil(runtime.health().tunnelInterface)
        runtime.install(policy, active: true)
        XCTAssertFalse(permits(runtime, index: 8))
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 8)))
        XCTAssertTrue(permits(runtime, index: 8))
    }

    func testPolicyReloadRetainsTheAuthenticatedInterfaceIndex() throws {
        let runtime = NetworkLockRuntime()
        let policy = try NetworkLockPolicy(mode: .protected, nodeID: node)
        runtime.install(policy, active: true)
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        runtime.install(policy, active: true)
        XCTAssertTrue(permits(runtime))
        XCTAssertFalse(permits(runtime, index: 8))
    }

    func testDirectEgressOpensPhysicalInterfaceOnlyWhileTunnelLeaseIsLive() throws {
        final class Clock: @unchecked Sendable { var now: UInt64 = 1 }
        let clock = Clock()
        let runtime = NetworkLockRuntime(lease: 10, clock: { clock.now }, interfaceIndex: { _ in 7 })
        let policy = try NetworkLockPolicy(mode: .protected, endpoints: [.init(ip: "192.0.2.1", port: 443)],
                                           nodeID: node, directEgress: true)
        runtime.install(policy, active: true)
        XCTAssertTrue(runtime.health().confirms(policy))
        XCTAssertFalse(permits(runtime, interface: "en0"), "no live tunnel: kill switch stays closed")
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertTrue(permits(runtime, interface: "en0"))
        clock.now += 11
        XCTAssertFalse(permits(runtime, interface: "en0"), "physical packets alone must expire the lease, without a health poll or utun packet")
        XCTAssertFalse(permits(runtime, interface: "utun7"))
        XCTAssertFalse(permits(runtime, interface: "en0"), "expired lease closes direct egress")
        // The flag survives a binding and is part of confirmation.
        XCTAssertTrue(runtime.bind(try .init(nodeID: node, interface: "utun7", interfaceIndex: 7)))
        XCTAssertEqual(runtime.health().directEgress, true)
        XCTAssertFalse(runtime.health().confirms(try policy.binding(nil).withoutEgress()))
        // Older filters report no flag and never confirm a policy that needs direct egress.
        var old = runtime.health(); old.directEgress = nil
        XCTAssertFalse(old.confirms(policy))
        XCTAssertFalse(try NetworkLockPolicy(mode: .paused, directEgress: true).directEgress)
        let decoded = try NetworkLockPolicy.decode(Data(#"{"revision":"\#(UUID().uuidString)","mode":"protected","endpoints":[]}"#.utf8))
        XCTAssertFalse(decoded.directEgress)
        XCTAssertTrue(try NetworkLockPolicy.decode(policy.encoded()).directEgress)
    }
}

private final class TestClock: @unchecked Sendable { var now: UInt64 = 0}

private extension NetworkLockPolicy {
    func withoutEgress() throws -> NetworkLockPolicy {
        try NetworkLockPolicy(mode: mode, endpoints: endpoints, tunnelInterface: tunnelInterface, revision: revision, nodeID: nodeID)
    }
}
