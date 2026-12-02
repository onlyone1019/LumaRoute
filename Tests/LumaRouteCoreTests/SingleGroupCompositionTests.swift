import XCTest
@testable import LumaRouteCore

final class SingleGroupCompositionTests: XCTestCase {
    func testDefaultModeAndModeRoundTrip() throws {
        XCTAssertEqual(try JSONDecoder().decode(SubscriptionComposition.self,from:Data("{}".utf8)).mode,.rules)
        var composition = SubscriptionComposition()
        composition.mode = .singleGroup
        XCTAssertEqual(try JSONDecoder().decode(SubscriptionComposition.self,from:JSONEncoder().encode(composition)),composition)
    }

    func testOneGroupKeepsDistinctTransportAndChainedOutlets() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition()
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
        let documents = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: primary, type: http, server: example.test, port: 8080}
              - {name: landing, type: socks5, server: example.test, port: 1080, username: u, password: one}
            proxy-groups: [{name: old-group, type: select, proxies: [primary]}]
            dns:
              nameserver: ['https://1.1.1.1/dns-query#old-group', 'https://1.1.1.1/dns-query#primary', 'https://1.1.1.1/dns-query#missing', 'https://8.8.8.8/dns-query#h3=true']
              nameserver-policy:
                'Rule-Set:old': '1.1.1.1'
                'geosite:cn,rule-set:old': '8.8.8.8'
            rule-providers: {old: {type: inline, behavior: classical, payload: []}}
            rules: ['MATCH,old-group']
            """),
            b.id: try ConfigComposer.parse("""
            proxies:
              - {name: renamed, type: http, server: EXAMPLE.test, port: '8080'}
              - {name: other-auth, type: socks5, server: example.test, port: 1080, username: u, password: two}
            """)
        ]
        var chain = ProxyChain()
        chain.name = "Test"; chain.upstream = "[A] primary"; chain.landing = "[A] landing"
        let source = try SingleGroupComposer.compose(composition,profiles:[a,b],documents:documents,chains:[chain],selected:nil)
        let config = try ConfigComposer.parse(source)
        let members = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        XCTAssertEqual(members.count,1)
        XCTAssertEqual(members.first?["proxies"] as? [String],["REJECT","[A] primary","[A] landing","[B] other-auth","链式 · Test"])
        XCTAssertEqual(members.first?["default-selected"] as? String,"REJECT")
        let dns = config["dns"] as? [String:Any]
        XCTAssertEqual(dns?["nameserver"] as? [String],["https://8.8.8.8/dns-query#h3=true"])
        XCTAssertEqual(dns?["nameserver-policy"] as? [String:String],["geosite:cn":"8.8.8.8"])
        XCTAssertNil(config["rule-providers"])
        let nodes = try XCTUnwrap(config["proxies"] as? [[String:Any]])
        XCTAssertEqual(nodes.last?["dialer-proxy"] as? String,"[A] primary")
        let ids = try XCTUnwrap(config[SingleGroupComposer.manifestKey] as? [String:String])
        XCTAssertNotEqual(ids["[A] landing"],ids["链式 · Test"])
        var options = NetworkSettings(); options.mode = .direct
        let built = try ConfigComposer.composeDocument(source:source,settings:options,
            rules:[CustomRule(type:"DOMAIN",payload:"local.example",target:"DIRECT")],secret:"test",
            strategies:[GroupStrategy(profileID:a.id,group:SingleGroupComposer.group,mode:.lowestLatency)],singleGroup:true)
        XCTAssertEqual(built.configuration["mode"] as? String,"rule")
        XCTAssertEqual((built.configuration["profile"] as? [String:Bool])?["store-selected"],false)
        XCTAssertEqual(built.configuration["rules"] as? [String],["MATCH,聚合节点"])
        XCTAssertEqual(built.metadata.groupOrder,["聚合节点"])
    }

    func testNamedChainsRemainSelectableWhenOrdinaryAndChainConnectionsCoincide() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition()
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
        let parsed = try ConfigComposer.parse("""
        proxies:
          - {name: front, type: http, server: 127.0.0.1, port: 21001}
          - {name: exit, type: http, server: 127.0.0.1, port: 21002}
          - {name: existing, type: http, server: 127.0.0.1, port: 21002, dialer-proxy: front}
        """)
        var first = ProxyChain(); first.name = "First"; first.upstream = "[A] front"; first.landing = "[A] exit"
        var second = first; second.id = UUID(); second.name = "Second"
        let source = try SingleGroupComposer.compose(composition,profiles:[a,b],documents:[a.id:parsed,b.id:[:]],chains:[first,second],selected:nil)
        let config = try ConfigComposer.parse(source)
        let identities = try XCTUnwrap(config[SingleGroupComposer.manifestKey] as? [String:String])
        let selections = try [first.groupName,second.groupName,"[A] existing"].map { try XCTUnwrap(identities[$0]) }
        XCTAssertEqual(Set(selections).count,3)
        XCTAssertEqual(config[SingleGroupComposer.missingChainsKey] as? [String],[])
    }

    func testBaseNetworkSettingsDropRuleSetReferences() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition()
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
        let document = try ConfigComposer.parse("""
        proxies: []
        dns:
          enable: true
          enhanced-mode: fake-ip
          nameserver: [1.1.1.1]
          fake-ip-filter: ['+.lan', 'Rule-Set:local']
        sniffer:
          enable: true
          skip-domain: ['+.skip.example', 'rule-set:local']
          force-domain: ['rule-set:local', '+.force.example']
          skip-src-address: ['192.0.2.0/24', 'rule-set:net']
          skip-dst-address: ['rule-set:net', '198.51.100.0/24']
        hosts:
          local.example: '192.0.2.1'
          'Rule-Set:local': '192.0.2.2'
        rule-providers:
          local: {type: inline, behavior: domain, payload: ['+.lan']}
          net: {type: inline, behavior: ipcidr, payload: ['192.0.2.0/24']}
        """)
        func compose(_ base: [String:Any]) throws -> [String:Any] {
            let result = try SingleGroupComposer.compose(composition,profiles:[a,b],documents:[a.id:base,b.id:[:]],chains:[],selected:nil)
            return try ConfigComposer.parse(result)
        }
        let config = try compose(document)
        let dns = try XCTUnwrap(config["dns"] as? [String:Any])
        XCTAssertEqual(dns["fake-ip-filter"] as? [String],["+.lan"])
        XCTAssertEqual(dns["nameserver"] as? [String],["1.1.1.1"])
        let sniffer = try XCTUnwrap(config["sniffer"] as? [String:Any])
        XCTAssertEqual(sniffer["skip-domain"] as? [String],["+.skip.example"])
        XCTAssertEqual(sniffer["force-domain"] as? [String],["+.force.example"])
        XCTAssertEqual(sniffer["skip-src-address"] as? [String],["192.0.2.0/24"])
        XCTAssertEqual(sniffer["skip-dst-address"] as? [String],["198.51.100.0/24"])
        XCTAssertEqual(config["hosts"] as? [String:String],["local.example":"192.0.2.1"])
        XCTAssertNil(config["rule-providers"])

        var ruleMode = document
        var ruleDNS = dns
        ruleDNS["fake-ip-filter-mode"] = "rule"
        ruleDNS["fake-ip-filter"] = ["rule-set,local,real-ip","DOMAIN-SUFFIX,lan,real-ip","MATCH,fake-ip"]
        ruleMode["dns"] = ruleDNS
        let rules = try compose(ruleMode)["dns"] as? [String:Any]
        XCTAssertEqual(rules?["fake-ip-filter-mode"] as? String,"rule")
        XCTAssertEqual(rules?["fake-ip-filter"] as? [String],["DOMAIN-SUFFIX,lan,real-ip","MATCH,fake-ip"])
    }

    func testCredentialedRedirectAcceptsSameHostUpgradeButRejectsDowngradeAndCrossHost() throws {
        let insecure = try XCTUnwrap(URL(string:"http://source.example/nodes"))
        let secure = try XCTUnwrap(URL(string:"https://source.example/nodes"))
        let different = try XCTUnwrap(URL(string:"https://other.example/nodes"))
        let otherPort = try XCTUnwrap(URL(string:"https://source.example:444/nodes"))
        XCTAssertTrue(SubscriptionTransport.allowsCredentialedRedirect(from:insecure,to:secure))
        XCTAssertFalse(SubscriptionTransport.allowsCredentialedRedirect(from:secure,to:insecure))
        XCTAssertFalse(SubscriptionTransport.allowsCredentialedRedirect(from:insecure,to:different))
        XCTAssertFalse(SubscriptionTransport.allowsCredentialedRedirect(from:insecure,to:otherPort))
    }

    func testSelectionAndPinnedChainSurviveRenameAndMovingSources() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition()
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
        func node(_ name: String,_ port: Int) -> [String:Any] { ["name":name,"type":"http","server":"127.0.0.1","port":port] }
        func compose(_ aNodes: [[String:Any]],_ bNodes: [[String:Any]],chain: ProxyChain? = nil,selected: String? = nil) throws -> [String:Any] {
            try ConfigComposer.parse(SingleGroupComposer.compose(composition,profiles:[a,b],
                documents:[a.id:["proxies":aNodes],b.id:["proxies":bNodes]],chains:chain.map { [$0] } ?? [],selected:selected))
        }
        let baseline = try compose([node("upstream",20001)],[node("landing",20002)])
        let ids = try XCTUnwrap(baseline[SingleGroupComposer.manifestKey] as? [String:String])
        var chain = ProxyChain(); chain.name = "Test"; chain.upstream = "[A] upstream"; chain.landing = "[B] landing"
        chain.upstreamIdentity = try XCTUnwrap(ids[chain.upstream]); chain.landingIdentity = try XCTUnwrap(ids[chain.landing])
        let moved = try compose([node("new landing",20002)],[node("new upstream",20001)],chain:chain,selected:chain.upstreamIdentity)
        XCTAssertEqual((moved["proxy-groups"] as? [[String:Any]])?.first?["default-selected"] as? String,"[B] new upstream")
        XCTAssertEqual((moved["proxies"] as? [[String:Any]])?.last?["dialer-proxy"] as? String,"[B] new upstream")
        let removed = try compose([node("new landing",20002)],[],chain:chain,selected:chain.upstreamIdentity)
        XCTAssertEqual((removed["proxy-groups"] as? [[String:Any]])?.first?["default-selected"] as? String,"REJECT")
        XCTAssertEqual(removed[SingleGroupComposer.missingChainsKey] as? [String],[chain.id.uuidString])
    }
}
