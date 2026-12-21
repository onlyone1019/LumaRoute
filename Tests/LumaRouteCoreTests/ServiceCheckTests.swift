import Foundation
import XCTest
@testable import LumaRouteCore

final class ServiceCheckTests: XCTestCase {
    func testCatalog() {
        XCTAssertEqual(ServiceCheck.allCases.count,16)
        XCTAssertEqual(Set(ServiceCheck.allCases.map(\.url)).count,16)
        for service in ServiceCheck.allCases {
            XCTAssertEqual(service.url.scheme,"https")
            XCTAssertNil(service.url.user)
            XCTAssertNil(service.url.password)
            XCTAssertEqual(service.classify(http:200,body:"OK").status,.unknown)
            XCTAssertEqual(service.classify(http:403,body:"Forbidden").status,.unknown)
            XCTAssertEqual(service.classify(http:403,body:"<title>Just a moment...</title>").status,.challenge)
            XCTAssertEqual(service.classify(http:429,body:"").status,.limited)
            XCTAssertEqual(service.classify(http:502,body:"").status,.network)
            XCTAssertEqual(service.classify(http:401,body:"").status,.authentication)
        }
    }

    func testPageSignalsDoNotProveAccountOrPlaybackRights() {
        for (service,title) in [(ServiceCheck.chatgpt,"ChatGPT"),(.claude,"Claude"),(.gemini,"Gemini"),(.muse,"Muse.ai"),
                              (.studio,"Google AI Studio"),(.netflix,"Netflix"),(.disney,"Disney+"),(.prime,"Prime Video"),
                              (.youtube,"YouTube Premium"),(.spotify,"Spotify"),(.tiktok,"TikTok"),(.bahamut,"動畫瘋")] {
            let html = "<html lang=\"en-US\"><title>\(title)</title></html>"
            let response = service.classify(http:200,body:html)
            XCTAssertEqual(response.status,.reachable)
            XCTAssertNil(response.region)
            XCTAssertEqual(service.classify(http:200,body:html,challenge:true).status,.challenge)
            XCTAssertEqual(service.classify(http:302,body:"",location:"/login").status,.authentication)
        }
        XCTAssertEqual(ServiceCheck.claude.classify(http:302,body:"",location:"https://claude.com/app-unavailable-in-region").status,.restricted)
        XCTAssertEqual(ServiceCheck.claude.classify(http:302,body:"",location:"/redirect?to=/login").status,.unknown)
        let page = #"<html>Netflix {"detectedCountry":"JP"}"#
        XCTAssertEqual(ServiceCheck.netflix.classify(http:200,body:page).region,"JP")
        XCTAssertNil(ServiceCheck.netflix.classify(http:200,body:page + #"{"detectedCountry":"US"}"#).region)
        XCTAssertEqual(ServiceCheck.disney.classify(http:302,body:"",location:"/geographic-restriction").status,.restricted)
        XCTAssertEqual(ServiceCheck.youtube.classify(http:200,body:"<html>YouTube Premium is not available in your country").status,.restricted)
        let translations = #"<html><title>Disney+</title><script>window.messages={"unavailable":"Not available in your region","captcha":"Verify you are human"}</script>"#
        XCTAssertEqual(ServiceCheck.disney.classify(http:200,body:translations).status,.reachable)
        XCTAssertEqual(ServiceCheck.disney.classify(http:200,body:translations+"Not available in your region").status,.restricted)
        XCTAssertEqual(ServiceCheck.disney.classify(http:200,body:"<html><script>let brand='Disney+'</script>").status,.unknown)
        for api in [ServiceCheck.openai,.anthropic] {
            XCTAssertEqual(api.classify(http:403,body:#"{"error":{"code":"unsupported_country_region_territory"}}"#).status,.restricted)
            XCTAssertEqual(api.classify(http:200,body:#"{"data":[]}"#).status,.reachable)
        }
    }

    func testCountrySignalsAreScopedToVisitor() {
        let other = #"<html><title>TikTok</title><script>{"author":{"region":"JP"}}</script>"#
        XCTAssertNil(ServiceCheck.tiktok.classify(http:200,body:other).region)
        let visitor = #"<html><title>TikTok</title><script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">{"__DEFAULT_SCOPE__":{"webapp.app-context":{"region":"SG"},"author":{"region":"JP"}}}</script>"#
        XCTAssertEqual(ServiceCheck.tiktok.classify(http:200,body:visitor).region,"SG")
        let item = #"<html>Netflix<script>{"title":{"countryCode":"JP"}}</script>"#
        XCTAssertNil(ServiceCheck.netflix.classify(http:200,body:item).region)
        XCTAssertNil(ServiceCheck.disney.classify(http:200,body:"<html>Disney+ "+item).region)
    }

    func testSampleAndAccessDenial() {
        for item in [ServiceCheck.mainland,.regional] {
            XCTAssertEqual(item.classify(http:200,body:#"{"code":0,"result":{"dash":{"video":[{}]}}}"#).status,.sample)
            XCTAssertEqual(item.classify(http:200,body:#"{"code":0}"#).status,.unknown)
            XCTAssertEqual(item.classify(http:200,body:#"{"code":-10403}"#).status,.unknown)
            XCTAssertEqual(item.classify(http:200,body:#"{"code":-10403,"message":"地区限制"}"#).status,.restricted)
            XCTAssertEqual(item.classify(http:200,body:#"{"code":-10403,"message":"抱歉您所在地区不可观看！"}"#).status,.restricted)
            XCTAssertEqual(item.classify(http:200,body:#"{"code":-412}"#).status,.challenge)
        }
    }

    func testConnectionCorrelation() throws {
        func link(_ id:String,_ port:String) throws -> LiveConnection {
            let json = #"{"id":"\#(id)","metadata":{"host":"claude.ai","sourcePort":"\#(port)","sourceIP":"127.0.0.1"},"upload":1,"download":0}"#
            return try JSONDecoder().decode(LiveConnection.self,from:Data(json.utf8))
        }
        let a = try link("a","5181"),b = try link("b","5182"),c = try link("c","5181")
        XCTAssertEqual(ProbeHTTP.match([a,b,a],host:"claude.ai",port:"5181")?.id,"a")
        XCTAssertNil(ProbeHTTP.match([a,c],host:"claude.ai",port:"5181"))
        XCTAssertNil(ProbeHTTP.match([a],host:"chatgpt.com",port:"5181"))
    }

    func testNodeResolutionUsesMainDefaultsAndExplicitPolicies() {
        let policy = ["hop.fixture.test":["127.0.0.1:15353"]]
        let dns = ConfigComposer.probeDNS(["listen":"0.0.0.0:53","enhanced-mode":"fake-ip",
                                           "proxy-server-nameserver-policy":policy,"use-hosts":false],ipv6:false)
        XCTAssertEqual(dns["proxy-server-nameserver-policy"] as? [String:[String]],policy)
        XCTAssertEqual(dns["use-hosts"] as? Bool,false)
        XCTAssertNotNil(dns["proxy-server-nameserver"])
        XCTAssertNil(dns["listen"])
        XCTAssertNil(dns["enhanced-mode"])
    }

    func testProviderNamesAndHiddenLandings() throws {
        var chain = ProxyChain(); chain.name = "Tokyo"
        let json = #"{"name":"Tokyo","type":"Http"}"#
        let node = try JSONDecoder().decode(ProxyNode.self,from:Data(json.utf8))
        var hidden = node; hidden.name = chain.nodePrefix+node.name
        var group = node; group.name = chain.groupName; group.all = [hidden.name]
        XCTAssertNil(ProbeTarget.candidate(hidden,chains:[chain]))
        XCTAssertEqual(ProbeTarget.candidate(group,chains:[chain]),ProbeTarget(chain.groupName,chain:true))
        var missing = group; missing.all = ["REJECT"]
        XCTAssertNil(ProbeTarget.candidate(missing,chains:[chain]))
        var clone = node; clone.name = chain.groupName
        XCTAssertEqual(ProbeTarget.candidate(clone,chains:[chain]),ProbeTarget(chain.groupName,chain:true))
        chain.enabled = false
        XCTAssertNil(ProbeTarget.candidate(group,chains:[chain]))
        chain.enabled = true
        let a = Provider(name:"a",vehicleType:"HTTP",proxies:[node]), b = Provider(name:"b",vehicleType:"HTTP",proxies:[node])
        let targets = ProbeTarget.candidates(nodes:[hidden.name:hidden,group.name:group],providers:["a":a,"b":b],chains:[chain])
        XCTAssertEqual(Set(targets),[ProbeTarget("Tokyo",provider:"a"),ProbeTarget("Tokyo",provider:"b"),ProbeTarget(chain.groupName,chain:true)])
    }

    /// Explicit opt-in only. No user profile, cookies, credentials, or account operations.
    func testAnonymousPublicEndpoints() async throws {
        guard ProcessInfo.processInfo.environment["LUMAROUTE_CHECK_PUBLIC"] == "1" else { throw XCTSkip("External checks are opt-in") }
        let smoke = ProcessInfo.processInfo.environment["LUMAROUTE_CHECK_SMOKE"] == "1"
        let services: [ServiceCheck] = smoke ? [.chatgpt,.netflix] : ServiceCheck.allCases
        let binary = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Core/mihomo-arm64")
        var settings = NetworkSettings()
        settings.mixedPort = try CoreRunner.availableLoopbackPort()
        settings.controllerPort = try CoreRunner.availableLoopbackPort()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let secret = UUID().uuidString; let core = CoreRunner(binary:binary,home:root,secret:secret)
        let config = try ConfigComposer.compose(source:"rules: ['MATCH,DIRECT']",settings:settings,rules:[],secret:secret)
        try await core.start(yaml:config,settings:settings)
        let endpoint = ProbeEndpoint(port:settings.mixedPort,api:MihomoAPI(port:settings.controllerPort,secret:secret))
        do {
            try await withThrowingTaskGroup(of:Void.self) { group in
                for (index,item) in services.enumerated() {
                    if index >= 3 { try await group.next() }
                    group.addTask {
                        let value = try await item.probe(via:endpoint)
                        print("PUBLIC",item.rawValue,value.http ?? 0,value.verdict.status.rawValue,value.verdict.region ?? "-",value.verdict.evidence,value.path)
                    }
                }
                try await group.waitForAll()
            }
        } catch { await core.stop(); throw error }
        let stopped = await core.stop()
        XCTAssertTrue(stopped)
    }
}
