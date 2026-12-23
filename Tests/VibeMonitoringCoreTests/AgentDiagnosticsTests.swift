import Foundation
import XCTest
@testable import VibeMonitoringCore

private final class DiagnosticProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://status.openai.com/api/v2/summary.json",
              request.httpMethod == "GET", request.httpBody == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let data = Data(#"{"components":[{"name":"Responses","status":"operational"}]}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class AgentDiagnosticsTests: XCTestCase {
    func testOnlyFixedPublicHostsAndNoGuessedMultiProviderRoute() throws {
        for target in AgentEndpoint.allCases {
            let url = try XCTUnwrap(URL(string: target.probeURL))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, target.rawValue)
            XCTAssertNil(url.query)
            XCTAssertNil(url.user)
        }
        XCTAssertEqual(AgentEndpoint.suggested(for: .codex), .chatGPT)
        XCTAssertEqual(AgentEndpoint.suggested(for: .claude), .claude)
        XCTAssertEqual(AgentEndpoint.suggested(for: .cursor), .cursor)
        XCTAssertNil(AgentEndpoint.suggested(for: .opencode))
        XCTAssertNil(AgentEndpoint.suggested(for: .cline))
        XCTAssertNil(AgentEndpoint.suggested(for: .qwen))
    }

    func testAnonymousStatusRequestAndManualFallback() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiagnosticProtocol.self]
        let result = await AgentProbe.status(.openAI, configuration: config)
        XCTAssertEqual(result, .operational)
        let manual = await AgentProbe.status(.cursor, configuration: config)
        XCTAssertEqual(manual, .manual)
        let metrics = ProbeMetrics()
        let session = VPNConnectivityCheck.probeSession(config, metrics: metrics)
        defer { session.invalidateAndCancel() }
        XCTAssertNil(session.configuration.urlCredentialStorage)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        let url = URL(string: "https://example.com/")!
        metrics.urlSession(session, task: session.dataTask(with: url),
                           willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!,
                           newRequest: URLRequest(url: url)) { request in XCTAssertNil(request) }
    }

    func testAnonymousHTTPResponsesSeparateTransportFromAccess() {
        typealias Outcome = AgentProbe.HTTPOutcome
        for code in [200, 204, 404, 405] { XCTAssertEqual(Outcome(status: code), .reached) }
        for code in [401, 403, 407, 451] { XCTAssertEqual(Outcome(status: code), .restricted) }
        XCTAssertEqual(Outcome(status: 429), .throttled)
        XCTAssertEqual(Outcome(status: 503), .serverError)
        XCTAssertEqual(Outcome(status: 302), .redirected)
        XCTAssertEqual(Outcome(status: 421), .otherResponse)
        XCTAssertEqual(Outcome(status: nil), .noResponse)
    }

    func testProviderRequiresMatchingComponentsAndHandlesDegradedAndUnknown() throws {
        func signal(_ values: [String: String], _ endpoint: AgentEndpoint = .claude) throws -> ProviderSignal {
            let data = try JSONSerialization.data(withJSONObject: ["components": values.map { ["name": $0.key, "status": $0.value] }])
            return ProviderSignal.parse(data, endpoint: endpoint)
        }
        let api = "Claude API (api.anthropic.com)"
        XCTAssertEqual(try signal(["Claude Code": "operational", api: "operational", "Other": "major_outage"]), .operational)
        XCTAssertEqual(try signal(["Claude Code": "operational"]), .unknown)
        XCTAssertEqual(try signal(["Claude Code": "under_maintenance"]), .maintenance("Claude Code"))
        XCTAssertEqual(try signal([api: "degraded_performance"]), .disrupted(api))
        XCTAssertEqual(try signal(["Codex API": "partial_outage"], .chatGPT), .disrupted("Codex API"))
        XCTAssertEqual(try signal(["Responses": "new_status"], .openAI), .unknown)
        XCTAssertEqual(ProviderSignal.parse(Data("not JSON".utf8), endpoint: .chatGPT), .unknown)
    }

    func testQuotaSkipsExpiredAndInvalidWindows() {
        let now = Date()
        let expired = UsageWindow(usedPercent: 100, minutes: 300, resetsAt: now)
        let current = UsageWindow(usedPercent: 42, minutes: 10_080, resetsAt: now.addingTimeInterval(600))
        let invalid = UsageWindow(usedPercent: .nan, minutes: nil, resetsAt: nil)
        var report = AgentLimitReport(agent: .claude, windows: [expired, invalid], observedAt: now)
        XCTAssertEqual(DiagnosticQuota.evaluate(report, at: now), .reset)
        report.windows.append(current)
        XCTAssertEqual(DiagnosticQuota.evaluate(report, at: now), .reported(used: 42, label: "Weekly window", reset: current.resetsAt))
        XCTAssertEqual(DiagnosticQuota.evaluate(report, at: now.addingTimeInterval(901)), .stale)
        XCTAssertEqual(DiagnosticQuota.evaluate(report, at: now.addingTimeInterval(-1)), .stale)
        XCTAssertEqual(DiagnosticQuota.evaluate(nil, at: now), .unknown)
    }
}
