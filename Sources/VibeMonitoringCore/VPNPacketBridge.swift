import Darwin
import Foundation

/// Adapts the public packet-flow API to Xray's Darwin FD interface. Only local datagram sockets are created.
public final class VPNPacketBridge: @unchecked Sendable {
    public struct Counters: Codable, Equatable, Sendable {
        public var fromSystem = 0
        public var toCore = 0
        public var fromCore = 0
        public var toSystem = 0
        public var dropped = 0
    }

    public typealias Read = @Sendable (@escaping @Sendable ([Data], [NSNumber]) -> Void) -> Void
    public typealias Write = @Sendable ([Data], [NSNumber]) -> Bool
    /// Xray duplicates this FD; the bridge owns the original until stop().
    public let descriptor: Int32
    private let socket: Int32
    private let queue = DispatchQueue(label: "dev.vibemonitoring.packet-flow")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let read: Read
    private let write: Write
    private var source: DispatchSourceRead?
    private var started = false
    private var stopped = false
    private var counts = Counters()

    public init(read: @escaping Read, write: @escaping Write) throws {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &sockets) == 0 else { throw VPNError.providerUnavailable }
        for fd in sockets {
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0,
                  fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
                sockets.forEach { Darwin.close($0) }; throw VPNError.providerUnavailable
            }
            var size: Int32 = 1_048_576
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout.size(ofValue: size)))
        }
        socket = sockets[0]; descriptor = sockets[1]
        self.read = read; self.write = write
        queue.setSpecific(key: queueKey, value: 1)
    }

    public func start() {
        onQueue {
            guard !started, !stopped else { return }
            started = true
            let fd = socket
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.receive() }
            // Close only after any running read handler has finished, so FD reuse cannot affect another socket.
            source.setCancelHandler { Darwin.close(fd) }
            self.source = source
            source.resume()
            readNext()
        }
    }

    /// Call after stopping the core. Late packet-flow callbacks are ignored and never scheduled again.
    public func stop() {
        onQueue {
            guard !stopped else { return }
            stopped = true
            if let source { source.cancel(); self.source = nil }
            else { Darwin.close(socket) }
            Darwin.close(descriptor)
        }
    }

    public func counters() -> Counters { onQueue { counts } }

    deinit { stop() }

    private func onQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return body() }
        return queue.sync(execute: body)
    }

    private func readNext() {
        guard !stopped else { return }
        read { [weak self] packets, protocols in
            self?.queue.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.send(packets, protocols: protocols)
                self.readNext()
            }
        }
    }

    private func send(_ packets: [Data], protocols: [NSNumber]) {
        counts.fromSystem += packets.count
        guard protocols.count == packets.count else { counts.dropped += packets.count; return }
        for (packet, proto) in zip(packets, protocols) {
            let family = proto.intValue
            guard Self.valid(packet, family: family) else { counts.dropped += 1; continue }
            var frame = Data([0, 0, 0, UInt8(family)])
            frame.append(packet)
            let sent = frame.withUnsafeBytes { bytes in Darwin.send(socket, bytes.baseAddress, bytes.count, 0) }
            if sent == frame.count { counts.toCore += 1 }
            else { counts.dropped += 1 } // Bounded kernel queues: a congested core cannot grow app memory without limit.
        }
    }

    private func receive() {
        guard !stopped else { return }
        var buffer = [UInt8](repeating: 0, count: 65_540)
        var packets: [Data] = [], protocols: [NSNumber] = []
        for _ in 0..<64 {
            let length = Darwin.recv(socket, &buffer, buffer.count, 0)
            if length < 0 {
                if errno == EINTR { continue }
                break
            }
            counts.fromCore += 1
            guard length > 4, buffer[0...2].allSatisfy({ $0 == 0 }) else { counts.dropped += 1; continue }
            let family = Int(buffer[3]), packet = Data(buffer[4..<length])
            guard Self.valid(packet, family: family) else { counts.dropped += 1; continue }
            packets.append(packet); protocols.append(NSNumber(value: family))
        }
        guard !packets.isEmpty else { return }
        if write(packets, protocols) { counts.toSystem += packets.count }
        else { counts.dropped += packets.count }
    }

    private static func valid(_ packet: Data, family: Int) -> Bool {
        guard packet.count <= 65_535, let first = packet.first else { return false }
        return family == AF_INET && first >> 4 == 4 && packet.count >= 20
            || family == AF_INET6 && first >> 4 == 6 && packet.count >= 40
    }
}
