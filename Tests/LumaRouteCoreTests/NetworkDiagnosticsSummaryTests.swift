import XCTest
@testable import LumaRouteCore

final class NetworkDiagnosticsSummaryTests: XCTestCase {
    func testSummarizesHealthyActiveTakeover() {
        let checks = [
            DiagnosticCheck("代理内核", .passed, "ok"),
            DiagnosticCheck("代理监听配置", .passed, "ok"),
            DiagnosticCheck("系统代理", .passed, "ok"),
            DiagnosticCheck("TUN 接管", .warning, "off"),
            DiagnosticCheck("DNS 解析", .passed, "ok"),
            DiagnosticCheck("实际出口访问", .passed, "ok")
        ]
        let summary = NetworkDiagnostics.summarize(checks)
        XCTAssertEqual(summary.state, .passed)
        XCTAssertNil(summary.action)
    }

    func testSummarizesExitFailureSuggestingNodeSwitch() {
        let checks = [
            DiagnosticCheck("代理内核", .passed, "ok"),
            DiagnosticCheck("代理监听配置", .passed, "ok"),
            DiagnosticCheck("系统代理", .passed, "ok"),
            DiagnosticCheck("TUN 接管", .warning, "off"),
            DiagnosticCheck("DNS 解析", .passed, "ok"),
            DiagnosticCheck("实际出口访问", .failed, "timeout")
        ]
        let summary = NetworkDiagnostics.summarize(checks)
        XCTAssertEqual(summary.state, .failed)
        XCTAssertEqual(summary.action, .switchNode)
    }

    func testSummarizesNoTakeoverEnabled() {
        let checks = [
            DiagnosticCheck("代理内核", .passed, "ok"),
            DiagnosticCheck("代理监听配置", .passed, "ok"),
            DiagnosticCheck("系统代理", .warning, "off"),
            DiagnosticCheck("TUN 接管", .warning, "off"),
            DiagnosticCheck("DNS 解析", .passed, "ok"),
            DiagnosticCheck("实际出口访问", .passed, "ok")
        ]
        let summary = NetworkDiagnostics.summarize(checks)
        XCTAssertEqual(summary.state, .warning)
        XCTAssertEqual(summary.action, .openNetworkSettings)
    }

    func testEmptyOrDuplicateChecksDoNotCrashOrMisreportHealthy() {
        let empty = NetworkDiagnostics.summarize([])
        XCTAssertEqual(empty.state, .failed)
        XCTAssertEqual(empty.action, .openNetworkSettings)

        let duplicates = NetworkDiagnostics.summarize([
            DiagnosticCheck("代理内核", .passed, "old"),
            DiagnosticCheck("代理内核", .failed, "new")
        ])
        XCTAssertEqual(duplicates.state, .failed)
    }
}
