import Darwin
import Foundation
import XCTest
@testable import VibeMonitoringCore

final class VPNPacketBridgeTests: XCTestCase {
    private final class Flow: @unchecked Sendable {
        let lock = NSLock()
        var pending: (@Sendable ([Data], [NSNumber]) -> Void)?
        var reads = 0
        var onWrite: (@Sendable ([Data], [NSNumber]) -> Bool)?
        func read(_ callback: @escaping @Sendable ([Data], [NSNumber]) -> Void) {
            lock.lock(); pending = callback; reads += 1; lock.unlock()
        }
        func push(_ packets: [Data], _ protocols: [NSNumber]) {
            lock.lock(); let next = pending; pending = nil; lock.unlock()
            next?(packets, protocols)
        }
        func write(_ packets: [Data], _ protocols: [NSNumber]) -> Bool { onWrite?(packets, protocols) ?? true }
    }
    private func packet(_ version: UInt8, size: Int = 0) -> Data {
        var data = Data(repeating: 0, count: max(size, version == 4 ? 20 : 40))
        data[0] = version << 4
        return data
    }
    private func receive(_ fd: Int32) throws -> Data {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 1_000) == 1 else { throw VPNError.providerUnavailable }
        var buffer = [UInt8](repeating: 0, count: 65_540)
        let size = recv(fd, &buffer, buffer.count, 0)
        guard size > 0 else { throw VPNError.providerUnavailable }
        return Data(buffer.prefix(size))
    }
    private func send(_ frame: Data, _ fd: Int32) {
        let size = frame.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        XCTAssertEqual(size, frame.count)
    }

    func testIPv4AndIPv6CrossBothDirectionsWithoutChangingPacketBytes() throws {
        let flow = Flow(), v4 = packet(4), v6 = packet(6)
        let done = expectation(description: "Both packets returned")
        done.expectedFulfillmentCount = 2
        flow.onWrite = { packets, protocols in
            for (p, proto) in zip(packets, protocols) {
                XCTAssertEqual(p, proto.int32Value == AF_INET ? v4 : v6)
                done.fulfill()
            }
            return true
        }
        let bridge = try VPNPacketBridge(read: flow.read, write: flow.write)
        defer { bridge.stop() }
        bridge.start(); bridge.start()
        flow.push([v4, v6], [NSNumber(value: AF_INET), NSNumber(value: AF_INET6)])
        let first = try receive(bridge.descriptor), second = try receive(bridge.descriptor)
        XCTAssertEqual(first, Data([0, 0, 0, 2]) + v4)
        XCTAssertEqual(second, Data([0, 0, 0, 30]) + v6)
        send(first, bridge.descriptor); send(second, bridge.descriptor)
        wait(for: [done], timeout: 2)
        let counts = bridge.counters()
        XCTAssertEqual(counts.fromSystem, 2); XCTAssertEqual(counts.toCore, 2)
        XCTAssertEqual(counts.fromCore, 2); XCTAssertEqual(counts.toSystem, 2)
        XCTAssertEqual(counts.dropped, 0)
    }

    func testBadPacketsAndFamilyMismatchesNeverReachCore() throws {
        let flow = Flow(), bridge = try VPNPacketBridge(read: flow.read, write: flow.write)
        defer { bridge.stop() }; bridge.start()
        flow.push([Data(), packet(4), packet(6)], [2, 30, 2])
        XCTAssertEqual(bridge.counters().dropped, 3)
        flow.push([packet(4)], [])
        let counts = bridge.counters()
        XCTAssertEqual(counts.fromSystem, 4); XCTAssertEqual(counts.dropped, 4); XCTAssertEqual(counts.toCore, 0)
    }

    func testMalformedCoreFramesAndSystemWriteFailuresAreCounted() throws {
        let flow = Flow(), called = expectation(description: "Public packet writer called")
        flow.onWrite = { _, _ in called.fulfill(); return false }
        let bridge = try VPNPacketBridge(read: flow.read, write: flow.write)
        defer { bridge.stop() }; bridge.start()
        send(Data([0, 0, 0, 30]) + packet(4), bridge.descriptor)
        send(Data([1, 0, 0, 2]) + packet(4), bridge.descriptor)
        send(Data([0, 0, 0, 2]) + packet(4), bridge.descriptor)
        wait(for: [called], timeout: 2)
        let counts = bridge.counters()
        XCTAssertEqual(counts.fromCore, 3); XCTAssertEqual(counts.toSystem, 0); XCTAssertEqual(counts.dropped, 3)
    }

    func testStopIgnoresPendingCallbacksAndDoesNotReadAgain() throws {
        let flow = Flow(), bridge = try VPNPacketBridge(read: flow.read, write: flow.write)
        bridge.start(); bridge.stop(); bridge.stop()
        flow.push([packet(4)], [2]); bridge.start()
        XCTAssertEqual(bridge.counters().fromSystem, 0)
        flow.lock.lock(); let reads = flow.reads; flow.lock.unlock()
        XCTAssertEqual(reads, 1)
    }

    func testCongestedCoreDropsPacketsInsteadOfBuildingAnUnboundedQueue() throws {
        let flow = Flow(), bridge = try VPNPacketBridge(read: flow.read, write: flow.write)
        defer { bridge.stop() }; bridge.start()
        flow.push(Array(repeating: packet(4, size: 1_400), count: 2_000), Array(repeating: 2, count: 2_000))
        let counts = bridge.counters()
        XCTAssertEqual(counts.fromSystem, 2_000)
        XCTAssertEqual(counts.toCore + counts.dropped, 2_000)
        XCTAssertGreaterThan(counts.dropped, 0)
    }
}
