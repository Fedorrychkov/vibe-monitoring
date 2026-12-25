import XCTest
@testable import VibeMonitoringCore

final class DeveloperToolsTests: XCTestCase {
    func testNeverConstructRemoteLinksOrConfuseSiblingProjects() {
        let data = Data("p72\0cnode\0\ntIPv4\0n127.0.0.1:3100\0n192.0.2.1:80\0\ntIPv6\0n*:8000\0n[::1]:65536\0".utf8)
        let items = LocalListener.parse(data) { _ in "/dev/api2/web" }
        XCTAssertEqual(items.map(\.host), ["127.0.0.1", "[::1]"])
        XCTAssertEqual(items.map(\.wildcard), [false, true])
        XCTAssertEqual(items.first?.project(in: ["/dev", "/dev/api", "/dev/api2"]), "/dev/api2")
        XCTAssertNil(items.first?.project(in: ["/dev/api"]))
    }

    func testToolNamesOnly() {
        XCTAssertEqual(LocalTools.servers(Data("[mcp_servers.\"eleven-labs\"]\n[mcp_servers.foo.env]\nkey='secret'".utf8), toml: true), ["eleven-labs"])
        XCTAssertEqual(LocalTools.servers(Data(#"{"mcpServers":{"local":{"env":{"token":"secret"}}}}"#.utf8), toml: false), ["local"])
        XCTAssertEqual(LocalTools.nodeVersion("v22.1\n"), "22.1")
        XCTAssertNil(LocalTools.nodeVersion("$(node)"))
    }
}
