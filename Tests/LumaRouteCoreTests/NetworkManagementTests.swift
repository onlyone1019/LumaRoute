import Foundation
import XCTest
@testable import LumaRouteCore

final class NetworkManagementTests: XCTestCase {
    func testDomainBoundaryAndShadow() {
        let suffix = CustomRule(payload:"Example.COM")
        let exact = CustomRule(type:"DOMAIN",payload:"api.example.com")
        XCTAssertEqual(RouteAnalysis.match(suffix,host:"api.example.com.",process:""),.yes)
        XCTAssertEqual(RouteAnalysis.match(suffix,host:"notexample.com",process:""),.no)
        XCTAssertEqual(RouteAnalysis.shadowed([suffix,exact])[exact.id],1)
        XCTAssertTrue(RouteAnalysis.shadowed([exact,suffix]).isEmpty)
        var disabled = suffix
        disabled.enabled = false
        XCTAssertTrue(RouteAnalysis.shadowed([disabled,exact]).isEmpty)
    }
    func testCIDRAndProcess() {
        let v4 = CustomRule(type:"IP-CIDR",payload:"192.168.1.128/25")
        let v6 = CustomRule(type:"IP-CIDR6",payload:"2001:db8::/32")
        XCTAssertEqual(RouteAnalysis.match(v4,host:"192.168.1.127",process:""),.no)
        XCTAssertEqual(RouteAnalysis.match(v4,host:"192.168.1.128",process:""),.yes)
        XCTAssertEqual(RouteAnalysis.match(v6,host:"2001:db8:1::1",process:""),.yes)
        XCTAssertEqual(RouteAnalysis.match(v6,host:"192.0.2.1",process:""),.no)
        XCTAssertEqual(RouteAnalysis.match(v4,host:"2001:db8::1",process:""),.no)
        XCTAssertEqual(RouteAnalysis.match(v6,host:"example.com",process:""),.unknown)
        let app = CustomRule(type:"PROCESS-NAME",payload:"Codex")
        XCTAssertEqual(RouteAnalysis.match(app,host:"",process:"/Applications/Codex"),.yes)
        XCTAssertEqual(RouteAnalysis.match(app,host:"",process:""),.unknown)
    }
    func testProcessOnlyPreviewRespectsMissingDomainAndCase() throws {
        let app = CustomRule(type:"PROCESS-NAME",payload:"Codex")
        let path = CustomRule(type:"PROCESS-PATH",payload:"/Applications/Codex")
        for type in ["DOMAIN","DOMAIN-SUFFIX","DOMAIN-KEYWORD"] {
            let domain = CustomRule(type:type,payload:"example.com")
            XCTAssertEqual(RouteAnalysis.match(domain,host:" ",process:"codex"),.unknown)
            guard case .needs = try CompositionRouting.preview(rules:[domain,app],host:"",process:"codex") else {
                return XCTFail("Earlier domain match is unresolved")
            }
        }
        for rule in [app,path] {
            XCTAssertEqual(RouteAnalysis.match(rule,host:"",process:" /applications/CODEX "),.yes)
            guard case .matched = try CompositionRouting.preview(rules:[rule],host:"",process:" /applications/CODEX ") else {
                return XCTFail("Process preview mismatch")
            }
            let duplicate = CustomRule(type:rule.type,payload:rule.payload.uppercased())
            XCTAssertEqual(RouteAnalysis.shadowed([rule,duplicate])[duplicate.id],1)
        }
        XCTAssertEqual(RouteAnalysis.match(CustomRule(type:"DOMAIN-KEYWORD",payload:"192"),host:"192.0.2.1",process:""),.no)
    }
    func testThirdConsecutiveFailureProposesBackup() {
        var exit = StableExit("A",now:.distantPast)
        XCTAssertNil(exit.record(.network,backup:"B"))
        XCTAssertNil(exit.record(.restricted,backup:"B"))
        XCTAssertTrue(exit.shouldProbeBackups(after:.network))
        XCTAssertEqual(exit.record(.network,backup:"B")?.current,"B")
        XCTAssertEqual(exit.current,"A")
        XCTAssertEqual(exit.failures,3)
    }
    func testStableExitOnlySwitchesAfterFreshFailures() {
        let now = Date()
        var choice = StableExit("A",now:now)
        for status in [ServiceCheck.Status.limited,.challenge,.unconfirmed,.authentication,.reachable] {
            XCTAssertNil(choice.record(.network,backup:"B",now:now))
            XCTAssertNil(choice.record(status,backup:"B",now:now))
            XCTAssertEqual(choice.failures,0)
        }
        for _ in 1...3 { XCTAssertNil(choice.record(.network,backup:"B",now:now)) }
        let later = now.addingTimeInterval(301)
        XCTAssertNil(choice.record(.restricted,backup:nil,now:later))
        let proposed = choice.record(.network,backup:"B",now:later)
        XCTAssertEqual(choice.failures,5)
        XCTAssertEqual(choice.current,"A")
        XCTAssertEqual(proposed?.current,"B")
        XCTAssertEqual(proposed?.failures,0)
    }
    func testStatisticsBaselineAndCounterReset() throws {
        var meter = UsageMeter(), day = UsageDay(Date())
        func record(_ bytes: Int64) throws {
            let json = """
            {"uploadTotal":\(bytes),"downloadTotal":0,"connections":[{"id":"1","metadata":{"process":"Demo","host":"private.example"},"upload":\(bytes),"download":0,"chains":["DIRECT"]}]}
            """
            meter.record(try JSONDecoder().decode(ConnectionsResponse.self,from:Data(json.utf8)),into:&day,profile:"Local")
        }
        for total: Int64 in [100,120,120,1,5] { try record(total) }
        XCTAssertEqual(day.upload,24)
        XCTAssertEqual(day.ranking["app"]?["Demo"],24)
        XCTAssertEqual(day.ranking["route"]?["DIRECT"],24)
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(day),as:UTF8.self).contains("private.example"))
    }
    func testQualityIgnoresFailedLatency() {
        let result = NodeQuality([QualitySample(20),QualitySample(0),QualitySample(40)])
        XCTAssertEqual(result.percent,66)
        XCTAssertEqual(result.latency,30)
        XCTAssertEqual(result.jitter,20)
        XCTAssertNil(NodeQuality([]).latency)
    }
    @MainActor func testLocalHistoryRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let history = NetworkHistory(root:dir)
        let sample = UsageDay(Date(timeIntervalSince1970:10000))
        try await history.save([sample],key:"days")
        let days = try await NetworkHistory(root:dir).load([UsageDay].self,key:"days")
        XCTAssertEqual(days,[sample])
    }
}
