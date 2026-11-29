import Foundation
import Network
import VibeMonitoringCore

/// One HTTP exchange with the core's loopback probe inbound.
enum TunnelProbeRunner {
    static func run(_ probe: VPNTunnelProbe, timeout: Double, completion: @escaping @Sendable (Bool) -> Void) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(probe.port)) else { completion(false); return }
        let queue = DispatchQueue(label: "dev.vibemonitoring.tunnel-probe")
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        let exchange = ProbeExchange(connection, completion)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: probe.request, completion: .contentProcessed { error in
                    if error != nil { exchange.finish(false) } else { exchange.receive() }
                })
            case .failed, .cancelled: exchange.finish(false)
            default: break
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) { exchange.finish(false) }
        connection.start(queue: queue)
    }
}

private final class ProbeExchange: @unchecked Sendable {
    private let connection: NWConnection
    private let completion: @Sendable (Bool) -> Void
    private let lock = NSLock()
    private var done = false
    private var buffer = Data()

    init(_ connection: NWConnection, _ completion: @escaping @Sendable (Bool) -> Void) {
        self.connection = connection; self.completion = completion
    }

    func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [self] data, _, complete, error in
            lock.lock(); if let data { buffer.append(data) }; let headers = buffer.range(of: Data("\r\n\r\n".utf8)) != nil
            let snapshot = buffer; lock.unlock()
            if headers || complete || error != nil || snapshot.count >= 4_096 { finish(VPNTunnelProbe.passed(snapshot)) }
            else { receive() }
        }
    }

    func finish(_ passed: Bool) {
        lock.lock(); let first = !done; done = true; lock.unlock()
        guard first else { return }
        connection.cancel()
        completion(passed)
    }
}
