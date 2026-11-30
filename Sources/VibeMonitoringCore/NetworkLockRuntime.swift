import Foundation
import Darwin

/// The interface binding is runtime-only. Saved utun names cannot be trusted after a reboot or provider restart.
/// A binding is also a lease: the live provider renews it every few seconds. If our provider stops or crashes while
/// protection stays requested, the utun name it used can be reassigned to another tunnel; an expired lease ensures
/// that name is no longer allowed wholesale.
public final class NetworkLockRuntime: @unchecked Sendable {
    public static let defaultLease: UInt64 = 15_000_000_000

    private let lock = NSLock()
    private var rules = NetworkLockRules(try! NetworkLockPolicy(mode: .paused))
    private var active = false
    private var valid = false
    private var preservedPolicyReloads = 0
    private var expiredBindings = 0
    private var boundUntil: UInt64 = 0
    private var boundIndex: UInt32?
    private let lease: UInt64
    private let clock: @Sendable () -> UInt64
    private let lookupInterfaceIndex: @Sendable (String) -> UInt32

    public init(lease: UInt64 = NetworkLockRuntime.defaultLease,
                clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
                interfaceIndex: @escaping @Sendable (String) -> UInt32 = { if_nametoindex($0) }) {
        self.lease = lease
        self.clock = clock
        self.lookupInterfaceIndex = interfaceIndex
    }

    public func install(_ policy: NetworkLockPolicy?, active: Bool) {
        lock.lock(); defer { lock.unlock() }
        expireBindingIfNeeded()
        let previous = rules.policy
        let sameSavedPolicy = policy?.tunnelInterface == nil && policy?.revision == previous.revision
            && policy?.nodeID == previous.nodeID && policy?.endpoints == previous.endpoints
            && policy?.directEgress == previous.directEgress
        // A repeated saved policy has no interface; keep its already authenticated runtime binding.
        let preserve = active && self.active && valid && policy?.mode == .protected && previous.mode == .protected
            && (policy?.tunnelInterface == previous.tunnelInterface || sameSavedPolicy)
        if preserve && sameSavedPolicy && previous.tunnelInterface != nil { preservedPolicyReloads += 1 }
        let current = policy.flatMap { try? $0.binding(preserve ? rules.policy.tunnelInterface : nil) }
        rules = NetworkLockRules(current ?? (try! NetworkLockPolicy(mode: .paused)))
        if rules.policy.tunnelInterface == nil { boundUntil = 0; boundIndex = nil }
        self.active = active; valid = current != nil
    }

    public func allows(interface: String, interfaceIndex: UInt32, outbound: Bool, packet: UnsafeRawBufferPointer,
                       linkLayer: NetworkLockLinkLayer) -> Bool {
        lock.lock(); defer { lock.unlock() }
        // Physical traffic must close on expiry even if no utun packet or health poll follows a crash.
        expireBindingIfNeeded()
        if interface == rules.policy.tunnelInterface {
            // A reused utun name must not inherit permission before its lease expires.
            if boundIndex != interfaceIndex { discardBinding() }
        }
        return rules.allows(interface: interface, outbound: outbound, bytes: packet, linkLayer: linkLayer)
    }

    /// Binds or renews the live tunnel interface for the selected node.
    @discardableResult
    public func bind(_ binding: NetworkLockBinding) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active, valid, let policy = try? binding.applying(to: rules.policy) else { return false }
        rules = NetworkLockRules(policy)
        boundIndex = binding.interfaceIndex
        boundUntil = clock() &+ lease
        return true
    }

    public func health() -> NetworkLockHealth {
        lock.lock(); defer { lock.unlock() }
        expireBindingIfNeeded()
        var health = NetworkLockHealth(active: active, policy: valid ? rules.policy : nil, validPolicy: valid)
        health.preservedPolicyReloads = preservedPolicyReloads
        health.expiredBindings = expiredBindings
        return health
    }

    /// Caller holds `lock`.
    private func expireBindingIfNeeded() {
        let policy = rules.policy
        if policy.directEgress, let name = policy.tunnelInterface, lookupInterfaceIndex(name) != boundIndex {
            discardBinding()
            return
        }
        guard policy.tunnelInterface != nil, clock() >= boundUntil else { return }
        discardBinding()
        expiredBindings += 1
    }

    private func discardBinding() {
        let policy = rules.policy
        guard let unbound = try? policy.binding(nil) else { return }
        rules = NetworkLockRules(unbound)
        boundUntil = 0
        boundIndex = nil
    }
}
