import XCTest
@testable import LumaRouteCore

final class SingleGroupCompositionTests: XCTestCase {
    func testSingleVisibleGroupBuiltInCNRulesAndCustomRules() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [a.id,b.id]
        let documents = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: primary, type: http, server: example.test, port: 8080}
              - {name: landing, type: socks5, server: example.test, port: 1080, username: u, password: one}
            proxy-groups: [{name: old-group, type: select, proxies: [primary]}]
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
        chain.name = "Test"; chain.upstreamMode = .manual; chain.upstream = "[A] primary"; chain.landing = "[A] landing"
        let source = try CompositionComposer.compose(composition,profiles:[a,b],documents:documents,chains:[chain])
        let config = try ConfigComposer.parse(source)
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        let visibleGroups = groups.filter { $0["hidden"] as? Bool != true }
        XCTAssertEqual(visibleGroups.count,1)
        XCTAssertEqual(visibleGroups.first?["name"] as? String,SubscriptionComposition.mainGroup)
        XCTAssertEqual(visibleGroups.first?["proxies"] as? [String],[
            SubscriptionComposition.fallbackGroup,
            SubscriptionComposition.automaticGroup,
            "[A] primary","[A] landing","[B] other-auth","链式 · Test"
        ])
        let globalGroup = try XCTUnwrap(groups.first { $0["name"] as? String == "GLOBAL" })
        XCTAssertEqual(globalGroup["type"] as? String,"select")
        XCTAssertEqual(globalGroup["hidden"] as? Bool,true)
        XCTAssertEqual(globalGroup["proxies"] as? [String],[SubscriptionComposition.mainGroup])
        let fallback = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.fallbackGroup })
        let automatic = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.automaticGroup })
        XCTAssertEqual(fallback["hidden"] as? Bool,true)
        XCTAssertEqual(fallback["type"] as? String,"fallback")
        XCTAssertEqual(automatic["hidden"] as? Bool,true)
        XCTAssertEqual(automatic["type"] as? String,"url-test")
        XCTAssertFalse(groups.contains { ($0["name"] as? String)?.contains("old-group") == true })
        XCTAssertNil(config["rule-providers"])
        XCTAssertEqual(config["rules"] as? [String],[
            "GEOIP,LAN,DIRECT,no-resolve",
            "GEOSITE,cn,DIRECT",
            "GEOIP,CN,DIRECT,no-resolve",
            "MATCH,"+SubscriptionComposition.mainGroup
        ])
        let nodes = try XCTUnwrap(config["proxies"] as? [[String:Any]])
        XCTAssertEqual(nodes.last?["name"] as? String,"链式 · Test")
        XCTAssertEqual(nodes.last?["dialer-proxy"] as? String,"[A] primary")
        let ids = try XCTUnwrap(config[CompositionComposer.manifestKey] as? [String:String])
        XCTAssertNotEqual(ids["[A] landing"],ids["链式 · Test"])
        XCTAssertEqual(config[CompositionComposer.missingChainsKey] as? [String],[])

        let customRules = [
            CustomRule(type:"DOMAIN-SUFFIX",payload:"claude.ai",target:"链式 · Test"),
            CustomRule(type:"GEOIP",payload:"HK",target:"DIRECT"),
            CustomRule(type:"GEOSITE",payload:"private",target:"DIRECT")
        ]
        let built = try ConfigComposer.composeDocument(source:source,settings:NetworkSettings(),rules:customRules,secret:"test")
        XCTAssertEqual((built.configuration["profile"] as? [String:Bool])?["store-selected"],false)
        XCTAssertEqual(built.configuration["rules"] as? [String],[
            "DOMAIN-SUFFIX,claude.ai,链式 · Test",
            "GEOIP,HK,DIRECT,no-resolve",
            "GEOSITE,private,DIRECT",
            "GEOIP,LAN,DIRECT,no-resolve",
            "GEOSITE,cn,DIRECT",
            "GEOIP,CN,DIRECT,no-resolve",
            "MATCH,"+SubscriptionComposition.mainGroup
        ])
        XCTAssertEqual(built.metadata.groupOrder,[SubscriptionComposition.mainGroup])
        XCTAssertEqual(built.metadata.ruleTargetGroups,[SubscriptionComposition.mainGroup])
        let ruleTargets = try ConfigComposer.ruleTargets(source:source)
        XCTAssertFalse(ruleTargets.contains("GLOBAL"))
        XCTAssertTrue(ruleTargets.contains(SubscriptionComposition.mainGroup))
        XCTAssertTrue(ruleTargets.contains("链式 · Test"))
        XCTAssertNil(built.configuration[CompositionComposer.manifestKey])
        XCTAssertNil(built.configuration[CompositionComposer.missingChainsKey])
    }

    func testInfoNodesExcludedFromAutoPoolsAndSortedLastInManualList() throws {
        XCTAssertTrue(NodeFilter.isInfoNode("网站: https://example.org"))
        XCTAssertTrue(NodeFilter.isInfoNode("剩余流量: 100GB"))
        XCTAssertTrue(NodeFilter.isInfoNode("套餐到期: 2026-12-31"))
        XCTAssertFalse(NodeFilter.isInfoNode("[机场] 香港 01"))

        let airport = Profile(name:"机场",isRemote:true),vps = Profile(name:"美国VPS",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [airport.id,vps.id]
        let documents: [UUID:[String:Any]] = [
            airport.id: try ConfigComposer.parse("""
            proxies:
              - {name: '网站: https://example.org', type: http, server: info1.example, port: 80}
              - {name: '剩余流量: 100GB', type: http, server: info2.example, port: 80}
              - {name: 'HK 01', type: http, server: hk.example, port: 443}
              - {name: '套餐到期: 2026-12-31', type: http, server: info3.example, port: 80}
              - {name: 'JP 01', type: http, server: jp.example, port: 443}
            """),
            vps.id: try ConfigComposer.parse("proxies: [{name: 'US-VPS', type: http, server: vps.example, port: 443}]")
        ]
        var chain = ProxyChain(); chain.name = "美区VPS"; chain.landing = "[美国VPS] US-VPS"
        let config = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[airport,vps],documents:documents,chains:[chain]))
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        let main = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        let fallback = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.fallbackGroup })
        let automatic = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.automaticGroup })
        let sharedAuto = try XCTUnwrap(groups.first { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup })
        XCTAssertEqual(fallback["proxies"] as? [String],["[机场] HK 01","[机场] JP 01","[美国VPS] US-VPS"])
        XCTAssertEqual(automatic["proxies"] as? [String],["[机场] HK 01","[机场] JP 01","[美国VPS] US-VPS"])
        XCTAssertEqual(sharedAuto["proxies"] as? [String],["[机场] HK 01","[机场] JP 01"])
        XCTAssertEqual(main["proxies"] as? [String],[
            SubscriptionComposition.fallbackGroup,
            SubscriptionComposition.automaticGroup,
            "[机场] HK 01",
            "[机场] JP 01",
            "[美国VPS] US-VPS",
            chain.groupName,
            "[机场] 网站: https://example.org",
            "[机场] 剩余流量: 100GB",
            "[机场] 套餐到期: 2026-12-31"
        ])
    }

    func testChainUpstreamModesAutoFallbackSubscriptionAndManual() throws {
        let airport = Profile(name:"机场",isRemote:true)
        let backup = Profile(name:"备用机场",isRemote:true)
        let vps = Profile(name:"美国VPS",isRemote:false)
        let res = Profile(name:"住宅IP",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [airport.id,backup.id,vps.id,res.id]
        let documents: [UUID:[String:Any]] = [
            airport.id: try ConfigComposer.parse("""
            proxies:
              - {name: '剩余流量: 80GB', type: http, server: info.example, port: 80}
              - {name: HK-01, type: http, server: hk1.example, port: 443}
              - {name: JP-01, type: http, server: jp1.example, port: 443}
            """),
            backup.id: try ConfigComposer.parse("proxies: [{name: SG-01, type: http, server: sg1.example, port: 443}]"),
            vps.id: try ConfigComposer.parse("proxies: [{name: US-VPS, type: http, server: vps.example, port: 443}]"),
            res.id: try ConfigComposer.parse("proxies: [{name: US-Res, type: socks5, server: res.example, port: 1080}]")
        ]
        var autoVPS = ProxyChain(); autoVPS.name = "自动VPS"; autoVPS.landing = "[美国VPS] US-VPS"
        var autoRes = ProxyChain(); autoRes.name = "自动住宅"; autoRes.landing = "[住宅IP] US-Res"
        var subChain = ProxyChain()
        subChain.name = "备用中转"; subChain.upstreamMode = .subscription; subChain.upstreamProfileID = backup.id; subChain.landing = "[美国VPS] US-VPS"
        var manualChain = ProxyChain()
        manualChain.name = "手动中转"; manualChain.upstreamMode = .manual; manualChain.upstream = "[机场] HK-01"; manualChain.landing = "[住宅IP] US-Res"

        let config = try ConfigComposer.parse(CompositionComposer.compose(
            composition,profiles:[airport,backup,vps,res],documents:documents,chains:[autoVPS,autoRes,subChain,manualChain]))
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        let sharedAuto = try XCTUnwrap(groups.first { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup })
        XCTAssertEqual(sharedAuto["hidden"] as? Bool,true)
        XCTAssertEqual(sharedAuto["proxies"] as? [String],["[机场] HK-01","[机场] JP-01","[备用机场] SG-01"])

        let scopedAuto = try XCTUnwrap(groups.first { $0["name"] as? String == subChain.autoUpstreamGroupName })
        XCTAssertEqual(scopedAuto["hidden"] as? Bool,true)
        XCTAssertEqual(scopedAuto["type"] as? String,"fallback")
        XCTAssertEqual(scopedAuto["proxies"] as? [String],["[备用机场] SG-01"])

        let nodes = try XCTUnwrap(config["proxies"] as? [[String:Any]])
        let byName = Dictionary(uniqueKeysWithValues:nodes.compactMap { node in (node["name"] as? String).map { ($0,node) } })
        XCTAssertEqual(byName[autoVPS.groupName]?["dialer-proxy"] as? String,ProxyChain.sharedAutoUpstreamGroup)
        XCTAssertEqual(byName[autoRes.groupName]?["dialer-proxy"] as? String,ProxyChain.sharedAutoUpstreamGroup)
        XCTAssertEqual(byName[subChain.groupName]?["dialer-proxy"] as? String,subChain.autoUpstreamGroupName)
        XCTAssertEqual(byName[manualChain.groupName]?["dialer-proxy"] as? String,"[机场] HK-01")
    }

    func testMissingChainCreatesHiddenFailClosedPlaceholder() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let documents: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("proxies: [{name: hk, type: http, server: hk.example, port: 443}]"),
            b.id: ["proxies":[]]
        ]
        var missing = ProxyChain(); missing.name = "已失效链路"; missing.landing = "[B] gone"
        let source = try CompositionComposer.compose(composition,profiles:[a,b],documents:documents,chains:[missing])
        let config = try ConfigComposer.parse(source)
        XCTAssertEqual(config[CompositionComposer.missingChainsKey] as? [String],[missing.id.uuidString])
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        let placeholder = try XCTUnwrap(groups.first { $0["name"] as? String == missing.groupName })
        XCTAssertEqual(placeholder["hidden"] as? Bool,true)
        XCTAssertEqual(placeholder["type"] as? String,"select")
        XCTAssertEqual(placeholder["proxies"] as? [String],["REJECT"])
        XCTAssertEqual(placeholder["empty-fallback"] as? String,"REJECT")
        let main = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        XCTAssertTrue((main["proxies"] as? [String] ?? []).contains(missing.groupName))
        let manifest = try XCTUnwrap(config[CompositionComposer.manifestKey] as? [String:String])
        XCTAssertEqual(manifest[missing.groupName],"chain/"+missing.id.uuidString)
        let built = try ConfigComposer.composeDocument(source:source,settings:NetworkSettings(),
            rules:[CustomRule(type:"DOMAIN",payload:"blocked.example",target:missing.groupName)],secret:"test")
        XCTAssertEqual(built.metadata.groupOrder,[SubscriptionComposition.mainGroup])
        XCTAssertEqual(built.metadata.missingChains,[missing.id.uuidString])
    }

    func testNamedChainsRemainSelectableWhenOrdinaryAndChainConnectionsCoincide() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [a.id,b.id]
        let parsed = try ConfigComposer.parse("""
        proxies:
          - {name: front, type: http, server: 127.0.0.1, port: 21001}
          - {name: exit, type: http, server: 127.0.0.1, port: 21002}
          - {name: existing, type: http, server: 127.0.0.1, port: 21002, dialer-proxy: front}
        """)
        var first = ProxyChain(); first.name = "First"; first.upstreamMode = .manual; first.upstream = "[A] front"; first.landing = "[A] exit"
        var second = first; second.id = UUID(); second.name = "Second"
        let source = try CompositionComposer.compose(composition,profiles:[a,b],documents:[a.id:parsed,b.id:[:]],chains:[first,second])
        let config = try ConfigComposer.parse(source)
        let identities = try XCTUnwrap(config[CompositionComposer.manifestKey] as? [String:String])
        let selections = try [first.groupName,second.groupName,"[A] existing"].map { try XCTUnwrap(identities[$0]) }
        XCTAssertEqual(Set(selections).count,3)
        XCTAssertEqual(config[CompositionComposer.missingChainsKey] as? [String],[])
    }

    func testIndependentDNSStripsGroupFragmentsAndRuleSetsWhileMergingMemberPolicies() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let documents: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: primary, type: http, server: a.example, port: 443}
              - {name: fallback-node, type: http, server: fallback.example, port: 443}
            dns:
              nameserver: ['https://custom-a.example/dns-query']
              proxy-server-nameserver:
                - 'https://1.1.1.1/dns-query#old-group'
                - 'https://8.8.8.8/dns-query#h3=true'
              proxy-server-nameserver-policy:
                'Rule-Set:old': ['1.1.1.1']
                'a.example,rule-set:old': ['9.9.9.9']
            """),
            b.id: try ConfigComposer.parse("""
            proxies:
              - {name: remote, type: http, server: b.example, port: 443}
            dns:
              proxy-server-nameserver: ['udp://127.0.0.1:10053']
            """)
        ]
        let config = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:documents))
        let dns = try XCTUnwrap(config["dns"] as? [String:Any])
        XCTAssertEqual(dns["nameserver"] as? [String],["https://dns.alidns.com/dns-query","https://doh.pub/dns-query"])
        XCTAssertEqual(dns["proxy-server-nameserver"] as? [String],["https://dns.alidns.com/dns-query","https://doh.pub/dns-query"])
        let policy = try XCTUnwrap(dns["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(policy["a.example"],["9.9.9.9"])
        XCTAssertEqual(policy["fallback.example"],["https://8.8.8.8/dns-query#h3=true"])
        XCTAssertEqual(policy["b.example"],["udp://127.0.0.1:10053"])
        XCTAssertNil(policy["Rule-Set:old"])
        XCTAssertNil(config["rule-providers"])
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

    func testPinnedChainSurvivesRenameAndMovingSources() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        func node(_ name: String,_ port: Int) -> [String:Any] { ["name":name,"type":"http","server":"127.0.0.1","port":port] }
        func compose(_ aNodes: [[String:Any]],_ bNodes: [[String:Any]],chain: ProxyChain? = nil) throws -> [String:Any] {
            try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],
                documents:[a.id:["proxies":aNodes],b.id:["proxies":bNodes]],chains:chain.map { [$0] } ?? []))
        }
        let baseline = try compose([node("upstream",20001)],[node("landing",20002)])
        let ids = try XCTUnwrap(baseline[CompositionComposer.manifestKey] as? [String:String])
        var chain = ProxyChain(); chain.name = "Test"; chain.upstreamMode = .manual; chain.upstream = "[A] upstream"; chain.landing = "[B] landing"
        chain.upstreamIdentity = try XCTUnwrap(ids[chain.upstream]); chain.landingIdentity = try XCTUnwrap(ids[chain.landing])
        let moved = try compose([node("new landing",20002)],[node("new upstream",20001)],chain:chain)
        XCTAssertEqual((moved["proxies"] as? [[String:Any]])?.last?["dialer-proxy"] as? String,"[B] new upstream")
        XCTAssertEqual(moved[CompositionComposer.missingChainsKey] as? [String],[])
        let removed = try compose([node("new landing",20002)],[],chain:chain)
        XCTAssertEqual(removed[CompositionComposer.missingChainsKey] as? [String],[chain.id.uuidString])
        let placeholder = try XCTUnwrap((removed["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == chain.groupName })
        XCTAssertEqual(placeholder["hidden"] as? Bool,true)
        XCTAssertEqual(placeholder["proxies"] as? [String],["REJECT"])
    }

    func testRecordedIdentityMismatchFailsClosedInsteadOfFallingBackToName() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        func node(_ name: String,server: String = "127.0.0.1",port: Int,password: String) -> [String:Any] {
            ["name":name,"type":"socks5","server":server,"port":port,"username":"u","password":password]
        }
        func compose(_ aNodes: [[String:Any]],_ bNodes: [[String:Any]],chains: [ProxyChain] = []) throws -> [String:Any] {
            try ConfigComposer.parse(CompositionComposer.compose(
                composition,profiles:[a,b],
                documents:[a.id:["proxies":aNodes],b.id:["proxies":bNodes]],
                chains:chains))
        }
        let baseline = try compose([node("upstream",port:20001,password:"up-1")],[node("landing",port:20002,password:"land-1")])
        let ids = try XCTUnwrap(baseline[CompositionComposer.manifestKey] as? [String:String])

        var pinned = ProxyChain()
        pinned.name = "Pinned"; pinned.upstreamMode = .manual
        pinned.upstream = "[A] upstream"; pinned.landing = "[B] landing"
        pinned.upstreamIdentity = try XCTUnwrap(ids["[A] upstream"])
        pinned.landingIdentity = try XCTUnwrap(ids["[B] landing"])

        // Landing keeps its name "[B] landing" but changes port/credentials -> must fail closed, never silently fall back to name.
        let landingReplaced = try compose(
            [node("upstream",port:20001,password:"up-1")],
            [node("landing",server:"203.0.113.9",port:29999,password:"land-2")],
            chains:[pinned])
        XCTAssertEqual(landingReplaced[CompositionComposer.missingChainsKey] as? [String],[pinned.id.uuidString])
        let landingReplacedProxies = try XCTUnwrap(landingReplaced["proxies"] as? [[String:Any]])
        XCTAssertFalse(landingReplacedProxies.contains { $0["name"] as? String == pinned.groupName })
        let landingPlaceholder = try XCTUnwrap((landingReplaced["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == pinned.groupName })
        XCTAssertEqual(landingPlaceholder["hidden"] as? Bool,true)
        XCTAssertEqual(landingPlaceholder["proxies"] as? [String],["REJECT"])
        let landingMain = try XCTUnwrap((landingReplaced["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        XCTAssertTrue((landingMain["proxies"] as? [String] ?? []).contains(pinned.groupName))
        XCTAssertEqual((landingReplaced[CompositionComposer.manifestKey] as? [String:String])?[pinned.groupName],"chain/"+pinned.id.uuidString)

        // Manual upstream keeps its name "[A] upstream" but changes credentials/port -> must also fail closed.
        let upstreamReplaced = try compose(
            [node("upstream",port:20001,password:"up-changed")],
            [node("landing",port:20002,password:"land-1")],
            chains:[pinned])
        XCTAssertEqual(upstreamReplaced[CompositionComposer.missingChainsKey] as? [String],[pinned.id.uuidString])
        let upstreamReplacedProxies = try XCTUnwrap(upstreamReplaced["proxies"] as? [[String:Any]])
        XCTAssertFalse(upstreamReplacedProxies.contains { $0["name"] as? String == pinned.groupName })
        let upstreamPlaceholder = try XCTUnwrap((upstreamReplaced["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == pinned.groupName })
        XCTAssertEqual(upstreamPlaceholder["hidden"] as? Bool,true)
        XCTAssertEqual(upstreamPlaceholder["proxies"] as? [String],["REJECT"])

        // When no identity was recorded (nil), matching by name still works.
        var unpinned = ProxyChain()
        unpinned.name = "Unpinned"; unpinned.upstreamMode = .manual
        unpinned.upstream = "[A] upstream"; unpinned.landing = "[B] landing"
        let matchedByName = try compose(
            [node("upstream",port:20011,password:"up-changed")],
            [node("landing",port:20012,password:"land-changed")],
            chains:[unpinned])
        XCTAssertEqual(matchedByName[CompositionComposer.missingChainsKey] as? [String],[])
        let matchedProxies = try XCTUnwrap(matchedByName["proxies"] as? [[String:Any]])
        let chainNode = try XCTUnwrap(matchedProxies.first { $0["name"] as? String == unpinned.groupName })
        XCTAssertEqual(chainNode["dialer-proxy"] as? String,"[A] upstream")
    }

    func testPerCompositionChoiceIsolationStoreSelectedAndIdentityRestoration() throws {
        let compAProfile = Profile(name:"组合A",isRemote:false)
        let compBProfile = Profile(name:"组合B",isRemote:false)
        let sub1 = Profile(name:"S1",isRemote:false),sub2 = Profile(name:"S2",isRemote:false)
        var compA = SubscriptionComposition(); compA.profileIDs = [sub1.id,sub2.id]
        var compB = SubscriptionComposition(); compB.profileIDs = [sub1.id,sub2.id]

        XCTAssertEqual(SubscriptionComposition.choiceKey(compAProfile.id),"composition/"+compAProfile.id.uuidString)
        XCTAssertEqual(SubscriptionComposition.encodeChoice(SubscriptionComposition.fallbackGroup,identities:[:]),"strategy:"+SubscriptionComposition.fallbackGroup)
        XCTAssertEqual(SubscriptionComposition.decodeChoice("strategy:"+SubscriptionComposition.automaticGroup,identities:[:]),SubscriptionComposition.automaticGroup)
        XCTAssertEqual(SubscriptionComposition.encodeChoice("unknown-node",identities:[:]),"name:unknown-node")
        XCTAssertEqual(SubscriptionComposition.decodeChoice("name:unknown-node",identities:[:]),"unknown-node")
        XCTAssertNil(SubscriptionComposition.decodeChoice(nil,identities:[:]))
        XCTAssertNil(SubscriptionComposition.decodeChoice("",identities:[:]))
        XCTAssertNil(SubscriptionComposition.decodeChoice("legacy-raw",identities:[:]))

        let docsInitial: [UUID:[String:Any]] = [
            sub1.id: try ConfigComposer.parse("proxies: [{name: HK-1, type: http, server: hk1.example, port: 443}]"),
            sub2.id: try ConfigComposer.parse("proxies: [{name: US-VPS, type: http, server: vps.example, port: 443}]")
        ]
        var chainB = ProxyChain(); chainB.name = "美区链路"; chainB.landing = "[S2] US-VPS"

        let sourceA = try CompositionComposer.compose(compA,profiles:[sub1,sub2],documents:docsInitial)
        let sourceB = try CompositionComposer.compose(compB,profiles:[sub1,sub2],documents:docsInitial,chains:[chainB])
        let builtA = try ConfigComposer.composeDocument(source:sourceA,settings:NetworkSettings(),rules:[],secret:"test")
        let builtB = try ConfigComposer.composeDocument(source:sourceB,settings:NetworkSettings(),rules:[],secret:"test")
        let singleBuilt = try ConfigComposer.composeDocument(
            source:"proxies: [{name: HK, type: http, server: hk.example, port: 443}]\nproxy-groups: [{name: Manual, type: select, proxies: [HK]}]\nrules: ['MATCH,Manual']",
            settings:NetworkSettings(),rules:[],secret:"test")

        XCTAssertEqual((builtA.configuration["profile"] as? [String:Bool])?["store-selected"],false)
        XCTAssertEqual((builtB.configuration["profile"] as? [String:Bool])?["store-selected"],false)
        XCTAssertEqual((singleBuilt.configuration["profile"] as? [String:Bool])?["store-selected"],true)
        XCTAssertTrue(builtA.metadata.isComposition)
        XCTAssertFalse(singleBuilt.metadata.isComposition)

        // Save distinct choices for composition A (ordinary node) and composition B (named chain) in the same savedChoices map.
        var savedChoices: [String:String] = [:]
        savedChoices[SubscriptionComposition.choiceKey(compAProfile.id)] =
            SubscriptionComposition.encodeChoice("[S1] HK-1",identities:builtA.metadata.nodeIdentities)
        savedChoices[SubscriptionComposition.choiceKey(compBProfile.id)] =
            SubscriptionComposition.encodeChoice(chainB.groupName,identities:builtB.metadata.nodeIdentities)

        // GLOBAL is always hidden and locked to 主代理 in composition mode so Global mode never exposes a second group or diverges.
        let selectionsA = builtA.metadata.selections(savedChoices:savedChoices,profileID:compAProfile.id)
        let selectionsB = builtB.metadata.selections(savedChoices:savedChoices,profileID:compBProfile.id)
        XCTAssertEqual(selectionsA.first { $0.group == SubscriptionComposition.mainGroup }?.node,"[S1] HK-1")
        XCTAssertEqual(selectionsB.first { $0.group == SubscriptionComposition.mainGroup }?.node,chainB.groupName)
        let defaultGlobalA = try XCTUnwrap(selectionsA.first { $0.group == "GLOBAL" })
        XCTAssertEqual(defaultGlobalA.kind,"Selector")
        XCTAssertEqual(defaultGlobalA.node,SubscriptionComposition.mainGroup)
        let defaultGlobalB = try XCTUnwrap(selectionsB.first { $0.group == "GLOBAL" })
        XCTAssertEqual(defaultGlobalB.kind,"Selector")
        XCTAssertEqual(defaultGlobalB.node,SubscriptionComposition.mainGroup)

        // ConfigComposer.compose embeds default-selected on 主代理 and keeps hidden GLOBAL locked to 主代理.
        let composedAYAML = try ConfigComposer.compose(source:sourceA,settings:NetworkSettings(),rules:[],secret:"test",selections:selectionsA)
        let composedAConfig = try ConfigComposer.parse(composedAYAML)
        let composedAGroups = try XCTUnwrap(composedAConfig["proxy-groups"] as? [[String:Any]])
        let composedAMain = try XCTUnwrap(composedAGroups.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        let composedAGlobal = try XCTUnwrap(composedAGroups.first { $0["name"] as? String == "GLOBAL" })
        XCTAssertEqual(composedAMain["default-selected"] as? String,"[S1] HK-1")
        XCTAssertEqual(composedAGlobal["hidden"] as? Bool,true)
        XCTAssertEqual(composedAGlobal["proxies"] as? [String],[SubscriptionComposition.mainGroup])
        XCTAssertEqual(composedAGlobal["default-selected"] as? String,SubscriptionComposition.mainGroup)

        // Even if stale savedChoices contain a separate GLOBAL key, composition GLOBAL stays pinned to 主代理.
        let globalKeyA = SubscriptionComposition.choiceKey(compAProfile.id,group:"GLOBAL")
        savedChoices[globalKeyA] = SubscriptionComposition.encodeChoice("[S1] HK-1",identities:builtA.metadata.nodeIdentities)
        XCTAssertEqual(builtA.metadata.selections(savedChoices:savedChoices,profileID:compAProfile.id).first { $0.group == "GLOBAL" }?.node,SubscriptionComposition.mainGroup)
        XCTAssertEqual(builtB.metadata.selections(savedChoices:savedChoices,profileID:compBProfile.id).first { $0.group == "GLOBAL" }?.node,SubscriptionComposition.mainGroup)

        // Rename HK-1 -> HK-Renamed (same connection identity) -> composition A resolves 主代理 to the new name without bleeding into B.
        let docsRenamed: [UUID:[String:Any]] = [
            sub1.id: try ConfigComposer.parse("proxies: [{name: HK-Renamed, type: http, server: hk1.example, port: 443}]"),
            sub2.id: try ConfigComposer.parse("proxies: [{name: US-VPS, type: http, server: vps.example, port: 443}]")
        ]
        let builtARenamed = try ConfigComposer.composeDocument(
            source:try CompositionComposer.compose(compA,profiles:[sub1,sub2],documents:docsRenamed),
            settings:NetworkSettings(),rules:[],secret:"test")
        let renamedSelectionsA = builtARenamed.metadata.selections(savedChoices:savedChoices,profileID:compAProfile.id)
        XCTAssertEqual(renamedSelectionsA.first { $0.group == SubscriptionComposition.mainGroup }?.node,"[S1] HK-Renamed")
        XCTAssertEqual(renamedSelectionsA.first { $0.group == "GLOBAL" }?.node,SubscriptionComposition.mainGroup)
        let builtBRenamed = try ConfigComposer.composeDocument(
            source:try CompositionComposer.compose(compB,profiles:[sub1,sub2],documents:docsRenamed,chains:[chainB]),
            settings:NetworkSettings(),rules:[],secret:"test")
        XCTAssertEqual(builtBRenamed.metadata.selections(savedChoices:savedChoices,profileID:compBProfile.id).first { $0.group == "GLOBAL" }?.node,SubscriptionComposition.mainGroup)

        // Remove landing node in composition B -> missing chain retains "chain/<uuid>" identity and resolves back to its fail-closed REJECT placeholder name.
        let docsLandingGone: [UUID:[String:Any]] = [
            sub1.id: try ConfigComposer.parse("proxies: [{name: HK-1, type: http, server: hk1.example, port: 443}]"),
            sub2.id: ["proxies":[]]
        ]
        let sourceBMissing = try CompositionComposer.compose(compB,profiles:[sub1,sub2],documents:docsLandingGone,chains:[chainB])
        let builtBMissing = try ConfigComposer.composeDocument(source:sourceBMissing,settings:NetworkSettings(),rules:[],secret:"test")
        XCTAssertEqual(builtBMissing.metadata.missingChains,[chainB.id.uuidString])
        let missingSelectionsB = builtBMissing.metadata.selections(savedChoices:savedChoices,profileID:compBProfile.id)
        XCTAssertEqual(missingSelectionsB.first { $0.group == SubscriptionComposition.mainGroup }?.node,chainB.groupName)
        let placeholder = try XCTUnwrap((builtBMissing.configuration["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == chainB.groupName })
        XCTAssertEqual(placeholder["proxies"] as? [String],["REJECT"])
        let composedBMissingYAML = try ConfigComposer.compose(source:sourceBMissing,settings:NetworkSettings(),rules:[],secret:"test",selections:missingSelectionsB)
        let composedBMissingConfig = try ConfigComposer.parse(composedBMissingYAML)
        let composedBMissingMain = try XCTUnwrap((composedBMissingConfig["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        XCTAssertEqual(composedBMissingMain["default-selected"] as? String,chainB.groupName)
        let composedBMissingPlaceholder = try XCTUnwrap((composedBMissingConfig["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == chainB.groupName })
        XCTAssertEqual(composedBMissingPlaceholder["proxies"] as? [String],["REJECT"])
    }

    func testEmptyCompositionFailsClosedWithReject() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let documents: [UUID:[String:Any]] = [
            a.id: ["proxies":[["name":"pseudo","type":"direct"]]],
            b.id: ["proxies":[]]
        ]
        let source = try CompositionComposer.compose(composition,profiles:[a,b],documents:documents)
        let config = try ConfigComposer.parse(source)
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        XCTAssertEqual(groups.compactMap { $0["name"] as? String },[SubscriptionComposition.mainGroup,"GLOBAL"])
        XCTAssertEqual(groups.first?["name"] as? String,SubscriptionComposition.mainGroup)
        XCTAssertEqual(groups.first?["proxies"] as? [String],["REJECT"])
        XCTAssertEqual(groups.first?["empty-fallback"] as? String,"REJECT")
        let emptyGlobal = try XCTUnwrap(groups.first { $0["name"] as? String == "GLOBAL" })
        XCTAssertEqual(emptyGlobal["hidden"] as? Bool,true)
        XCTAssertEqual(emptyGlobal["proxies"] as? [String],[SubscriptionComposition.mainGroup])
        XCTAssertFalse(groups.contains { $0["name"] as? String == SubscriptionComposition.fallbackGroup })
        XCTAssertFalse(groups.contains { $0["name"] as? String == SubscriptionComposition.automaticGroup })

        let built = try ConfigComposer.composeDocument(source:source,settings:NetworkSettings(),rules:[],secret:"test")
        let builtMain = try XCTUnwrap((built.configuration["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        XCTAssertEqual(builtMain["proxies"] as? [String],["REJECT"])
    }

    func testRuleSubscriptionsRunBeforeBuiltInCNDirectInComposition() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let docs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("proxies: [{name: HK, type: http, server: hk.example, port: 443}]"),
            b.id: try ConfigComposer.parse("proxies: [{name: VPS, type: http, server: vps.example, port: 443}]")
        ]
        var chain = ProxyChain(); chain.name = "专线"; chain.landing = "[B] VPS"
        let compositionSource = try CompositionComposer.compose(composition,profiles:[a,b],documents:docs,chains:[chain])

        let ownerID = UUID()
        var overrideSub = RuleSubscription(profileID:ownerID,catalogID:"proxy",target:chain.groupName)
        overrideSub.priority = .override
        var supplementSub = RuleSubscription(profileID:ownerID,catalogID:"google",target:SubscriptionComposition.mainGroup)
        supplementSub.priority = .supplement
        var supplementCIDR = RuleSubscription(profileID:ownerID,catalogID:"telegramcidr",target:chain.groupName)
        supplementCIDR.priority = .supplement
        let snapshots = [
            RuleSubscriptionSnapshot(subscription:overrideSub,content:"payload:\n  - 'override.example'\n"),
            RuleSubscriptionSnapshot(subscription:supplementSub,content:"payload:\n  - 'google.com'\n"),
            RuleSubscriptionSnapshot(subscription:supplementCIDR,content:"payload:\n  - '91.108.56.0/22'\n")
        ]
        let customRule = CustomRule(type:"DOMAIN",payload:"custom.example",target:"DIRECT")
        let builtComposition = try ConfigComposer.composeDocument(
            source:compositionSource,settings:NetworkSettings(),rules:[customRule],secret:"test",ruleSubscriptions:snapshots)
        XCTAssertEqual(builtComposition.configuration["rules"] as? [String],[
            "DOMAIN,custom.example,DIRECT",
            "RULE-SET,lumaroute-rule-\(overrideSub.id.uuidString.lowercased()),\(chain.groupName)",
            "RULE-SET,lumaroute-rule-\(supplementSub.id.uuidString.lowercased()),\(SubscriptionComposition.mainGroup)",
            "RULE-SET,lumaroute-rule-\(supplementCIDR.id.uuidString.lowercased()),\(chain.groupName),no-resolve",
            "GEOIP,LAN,DIRECT,no-resolve",
            "GEOSITE,cn,DIRECT",
            "GEOIP,CN,DIRECT,no-resolve",
            "MATCH,"+SubscriptionComposition.mainGroup
        ])

        // Contrast: single-subscription configs keep .supplement right before MATCH (after airport rules).
        let singleSource = """
        proxies: [{name: HK, type: http, server: hk.example, port: 443}]
        proxy-groups: [{name: Manual, type: select, proxies: [HK]}]
        rules:
          - DOMAIN-SUFFIX,airport.example,Manual
          - MATCH,Manual
        """
        var singleOverride = RuleSubscription(profileID:ownerID,catalogID:"proxy",target:"Manual")
        singleOverride.priority = .override
        var singleSupplement = RuleSubscription(profileID:ownerID,catalogID:"google",target:"Manual")
        singleSupplement.priority = .supplement
        let builtSingle = try ConfigComposer.composeDocument(
            source:singleSource,settings:NetworkSettings(),rules:[customRule],secret:"test",
            ruleSubscriptions:[
                RuleSubscriptionSnapshot(subscription:singleOverride,content:"payload:\n  - 'override.example'\n"),
                RuleSubscriptionSnapshot(subscription:singleSupplement,content:"payload:\n  - 'google.com'\n")
            ])
        XCTAssertEqual(builtSingle.configuration["rules"] as? [String],[
            "DOMAIN,custom.example,DIRECT",
            "RULE-SET,lumaroute-rule-\(singleOverride.id.uuidString.lowercased()),Manual",
            "DOMAIN-SUFFIX,airport.example,Manual",
            "RULE-SET,lumaroute-rule-\(singleSupplement.id.uuidString.lowercased()),Manual",
            "MATCH,Manual"
        ])
    }

    func testOriginalNameInfoClassificationAndStrictAutoPoolExclusion() throws {
        // Subscription alias contains "客服" / "官网" — real node "HK-01" must NOT be classified as an info node.
        let aliasAirport = Profile(name:"官网客服机场",isRemote:true)
        let vps = Profile(name:"美国VPS",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [aliasAirport.id,vps.id]
        let aliasDocs: [UUID:[String:Any]] = [
            aliasAirport.id: try ConfigComposer.parse("""
            proxies:
              - {name: HK-01, type: http, server: hk1.example, port: 443}
              - {name: '剩余流量: 50GB', type: http, server: info.example, port: 80}
            """),
            vps.id: try ConfigComposer.parse("proxies: [{name: US-VPS, type: http, server: vps.example, port: 443}]")
        ]
        var chain = ProxyChain(); chain.name = "美区"; chain.landing = "[美国VPS] US-VPS"
        let aliasConfig = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[aliasAirport,vps],documents:aliasDocs,chains:[chain]))
        let aliasGroups = try XCTUnwrap(aliasConfig["proxy-groups"] as? [[String:Any]])
        let aliasFallback = try XCTUnwrap(aliasGroups.first { $0["name"] as? String == SubscriptionComposition.fallbackGroup })
        let aliasSharedAuto = try XCTUnwrap(aliasGroups.first { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup })
        let aliasMain = try XCTUnwrap(aliasGroups.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        XCTAssertEqual(aliasFallback["proxies"] as? [String],["[官网客服机场] HK-01","[美国VPS] US-VPS"])
        XCTAssertEqual(aliasSharedAuto["proxies"] as? [String],["[官网客服机场] HK-01"])
        XCTAssertEqual(aliasMain["proxies"] as? [String],[
            SubscriptionComposition.fallbackGroup,
            SubscriptionComposition.automaticGroup,
            "[官网客服机场] HK-01",
            "[美国VPS] US-VPS",
            chain.groupName,
            "[官网客服机场] 剩余流量: 50GB"
        ])

        // If non-landing subscription has ONLY info nodes, chain auto-fallback falls back to other real non-landing nodes, NEVER info nodes.
        let infoOnlyAirport = Profile(name:"公告订阅",isRemote:true)
        var infoComp = SubscriptionComposition(); infoComp.profileIDs = [infoOnlyAirport.id,vps.id]
        let fallbackToRealDocs: [UUID:[String:Any]] = [
            infoOnlyAirport.id: try ConfigComposer.parse("proxies: [{name: '套餐到期: 2026-12-31', type: http, server: info.example, port: 80}]"),
            vps.id: try ConfigComposer.parse("""
            proxies:
              - {name: US-VPS, type: http, server: vps.example, port: 443}
              - {name: US-Other, type: http, server: other.example, port: 443}
            """)
        ]
        let fallbackToRealConfig = try ConfigComposer.parse(CompositionComposer.compose(infoComp,profiles:[infoOnlyAirport,vps],documents:fallbackToRealDocs,chains:[chain]))
        let fallbackToRealShared = try XCTUnwrap((fallbackToRealConfig["proxy-groups"] as? [[String:Any]])?.first { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup })
        XCTAssertEqual(fallbackToRealShared["proxies"] as? [String],["[美国VPS] US-Other"])
        XCTAssertEqual(fallbackToRealConfig[CompositionComposer.missingChainsKey] as? [String],[])

        // If NO real non-landing nodes exist anywhere (only info nodes + landing), chain becomes missing (REJECT placeholder).
        let noRealUpstreamDocs: [UUID:[String:Any]] = [
            infoOnlyAirport.id: try ConfigComposer.parse("proxies: [{name: '套餐到期: 2026-12-31', type: http, server: info.example, port: 80}]"),
            vps.id: try ConfigComposer.parse("proxies: [{name: US-VPS, type: http, server: vps.example, port: 443}]")
        ]
        var subChain = ProxyChain()
        subChain.name = "公告前置"; subChain.upstreamMode = .subscription
        subChain.upstreamProfileID = infoOnlyAirport.id; subChain.landing = "[美国VPS] US-VPS"
        let noRealConfig = try ConfigComposer.parse(CompositionComposer.compose(infoComp,profiles:[infoOnlyAirport,vps],documents:noRealUpstreamDocs,chains:[chain,subChain]))
        XCTAssertEqual(noRealConfig[CompositionComposer.missingChainsKey] as? [String],[chain.id.uuidString,subChain.id.uuidString])
        let noRealGroups = try XCTUnwrap(noRealConfig["proxy-groups"] as? [[String:Any]])
        XCTAssertFalse(noRealGroups.contains { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup })
        for missingChain in [chain,subChain] {
            let placeholder = try XCTUnwrap(noRealGroups.first { $0["name"] as? String == missingChain.groupName })
            XCTAssertEqual(placeholder["hidden"] as? Bool,true)
            XCTAssertEqual(placeholder["proxies"] as? [String],["REJECT"])
        }
    }

    func testAutoUpstreamGroupNamesAreUniqueAndNeverCollide() throws {
        let a = Profile(name:"A",isRemote:true),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let docs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("proxies: [{name: HK-01, type: http, server: hk1.example, port: 443}]"),
            b.id: try ConfigComposer.parse("proxies: [{name: US-VPS, type: http, server: vps.example, port: 443}]")
        ]
        var autoChain = ProxyChain(); autoChain.name = "默认自动"; autoChain.upstreamMode = .autoFallback; autoChain.landing = "[B] US-VPS"
        var subChain = ProxyChain(); subChain.name = "自动故障转移"; subChain.upstreamMode = .subscription; subChain.upstreamProfileID = a.id; subChain.landing = "[B] US-VPS"
        XCTAssertEqual(subChain.autoUpstreamGroupName,"链路前置 · "+subChain.id.uuidString.lowercased())
        XCTAssertNotEqual(subChain.autoUpstreamGroupName,ProxyChain.sharedAutoUpstreamGroup)

        let config = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:docs,chains:[autoChain,subChain]))
        XCTAssertEqual(config[CompositionComposer.missingChainsKey] as? [String],[])
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        let sharedAuto = try XCTUnwrap(groups.first { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup })
        let scopedAuto = try XCTUnwrap(groups.first { $0["name"] as? String == subChain.autoUpstreamGroupName })
        XCTAssertEqual(sharedAuto["hidden"] as? Bool,true)
        XCTAssertEqual(scopedAuto["hidden"] as? Bool,true)
        let nodes = try XCTUnwrap(config["proxies"] as? [[String:Any]])
        let byName = Dictionary(uniqueKeysWithValues:nodes.compactMap { node in (node["name"] as? String).map { ($0,node) } })
        XCTAssertEqual(byName[autoChain.groupName]?["dialer-proxy"] as? String,ProxyChain.sharedAutoUpstreamGroup)
        XCTAssertEqual(byName[subChain.groupName]?["dialer-proxy"] as? String,subChain.autoUpstreamGroupName)
    }

    func testMultiDomainCommaSeparatedNodeDNSPoliciesApplyToAllMatchingNodes() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let docs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: node-a, type: http, server: node-a.internal, port: 443}
              - {name: node-b, type: http, server: node-b.internal, port: 443}
              - {name: node-c, type: http, server: node-c.internal, port: 443}
              - {name: node-wild, type: http, server: edge.wild.internal, port: 443}
            dns:
              proxy-server-nameserver: ['https://8.8.8.8/dns-query']
              proxy-server-nameserver-policy:
                'node-a.internal,node-b.internal': ['https://1.1.1.1/dns-query']
                '*.wild.internal,other.internal': ['https://9.9.9.9/dns-query']
            """),
            b.id: try ConfigComposer.parse("proxies: [{name: remote, type: http, server: b.example, port: 443}]")
        ]
        let config = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:docs))
        let dns = try XCTUnwrap(config["dns"] as? [String:Any])
        let policy = try XCTUnwrap(dns["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(policy["node-a.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(policy["node-b.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(policy["edge.wild.internal"],["https://9.9.9.9/dns-query"])
        XCTAssertEqual(policy["node-c.internal"],["https://8.8.8.8/dns-query"])
    }

    func testInfoOnlyCompositionDefaultsToRejectAndKeepsInfoNodesManuallyVisible() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let docs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("proxies: [{name: '网站: https://a.example', type: http, server: a.example, port: 80}]"),
            b.id: try ConfigComposer.parse("proxies: [{name: '剩余流量: 50GB', type: http, server: b.example, port: 80}]")
        ]
        let source = try CompositionComposer.compose(composition,profiles:[a,b],documents:docs)
        let config = try ConfigComposer.parse(source)
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String:Any]])
        XCTAssertEqual(groups.compactMap { $0["name"] as? String },[SubscriptionComposition.mainGroup,"GLOBAL"])
        let main = try XCTUnwrap(groups.first { $0["name"] as? String == SubscriptionComposition.mainGroup })
        XCTAssertEqual(main["proxies"] as? [String],[
            "REJECT",
            "[A] 网站: https://a.example",
            "[B] 剩余流量: 50GB"
        ])
        XCTAssertEqual(main["empty-fallback"] as? String,"REJECT")
        XCTAssertFalse(groups.contains { $0["name"] as? String == SubscriptionComposition.fallbackGroup })
        XCTAssertFalse(groups.contains { $0["name"] as? String == SubscriptionComposition.automaticGroup })
    }

    func testNodeDNSKeepsExplicitOverridesWhenDefaultStrippedAndMatchesWildcardLabels() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let docs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: exact, type: http, server: a.internal, port: 443}
              - {name: wild-one, type: http, server: one.wild.internal, port: 443}
              - {name: wild-two, type: http, server: two.one.wild.internal, port: 443}
              - {name: sub-deep, type: http, server: x.y.sub.internal, port: 443}
              - {name: sub-apex, type: http, server: sub.internal, port: 443}
              - {name: plus-apex, type: http, server: plus.internal, port: 443}
              - {name: plus-sub, type: http, server: z.plus.internal, port: 443}
            dns:
              proxy-server-nameserver:
                - 'https://dns.example/dns-query#机场组'
              proxy-server-nameserver-policy:
                'a.internal': ['https://1.1.1.1/dns-query']
                '*.wild.internal': ['https://8.8.8.8/dns-query']
                '.sub.internal': ['https://9.9.9.9/dns-query']
                '+.plus.internal': ['https://4.2.2.1/dns-query']
            """),
            b.id: try ConfigComposer.parse("proxies: [{name: remote, type: http, server: b.example, port: 443}]")
        ]
        let config = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:docs))
        let dns = try XCTUnwrap(config["dns"] as? [String:Any])
        let policy = try XCTUnwrap(dns["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(policy["a.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(policy["one.wild.internal"],["https://8.8.8.8/dns-query"])
        XCTAssertNil(policy["two.one.wild.internal"])
        XCTAssertEqual(policy["x.y.sub.internal"],["https://9.9.9.9/dns-query"])
        XCTAssertNil(policy["sub.internal"])
        XCTAssertEqual(policy["plus.internal"],["https://4.2.2.1/dns-query"])
        XCTAssertEqual(policy["z.plus.internal"],["https://4.2.2.1/dns-query"])
        XCTAssertNil(policy["b.example"])

        // Mid-domain single-label '*' wildcard matching and precedence: exact > mid-wildcard > broader wildcards.
        let midDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: mid-exact, type: http, server: api.exact.internal, port: 443}
              - {name: mid-match, type: http, server: api.edge.internal, port: 443}
              - {name: mid-too-deep, type: http, server: api.a.b.internal, port: 443}
              - {name: broad-three, type: http, server: svc.edge.internal, port: 443}
              - {name: broad-two, type: http, server: bare.internal, port: 443}
            dns:
              proxy-server-nameserver:
                - 'https://dns.example/dns-query#机场组'
              proxy-server-nameserver-policy:
                '*.internal': ['https://4.2.2.1/dns-query']
                '*.*.internal': ['https://9.9.9.9/dns-query']
                'api.*.internal': ['https://8.8.8.8/dns-query']
                'api.exact.internal': ['https://1.1.1.1/dns-query']
            """),
            b.id: try ConfigComposer.parse("""
            proxies:
              - {name: corp-exact, type: http, server: api.exact.corp, port: 443}
              - {name: corp-mid, type: http, server: api.edge.corp, port: 443}
              - {name: corp-deep, type: http, server: api.a.b.corp, port: 443}
            dns:
              proxy-server-nameserver-policy:
                '+.corp': ['https://9.9.9.9/dns-query']
                'api.*.corp': ['https://8.8.8.8/dns-query']
                'api.exact.corp': ['https://1.1.1.1/dns-query']
            """)
        ]
        let midConfig = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:midDocs))
        let midDNS = try XCTUnwrap(midConfig["dns"] as? [String:Any])
        let midPolicy = try XCTUnwrap(midDNS["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(midPolicy["api.exact.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(midPolicy["api.edge.internal"],["https://8.8.8.8/dns-query"])
        XCTAssertNil(midPolicy["api.a.b.internal"])
        XCTAssertEqual(midPolicy["svc.edge.internal"],["https://9.9.9.9/dns-query"])
        XCTAssertEqual(midPolicy["bare.internal"],["https://4.2.2.1/dns-query"])
        XCTAssertEqual(midPolicy["api.exact.corp"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(midPolicy["api.edge.corp"],["https://8.8.8.8/dns-query"])
        XCTAssertEqual(midPolicy["api.a.b.corp"],["https://9.9.9.9/dns-query"])

        // Overlapping wildcards follow Mihomo's right-to-left trie branch order: '*.hk.internal' beats 'api.*.internal'.
        let overlapDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: hk-api, type: http, server: api.hk.internal, port: 443}
            dns:
              proxy-server-nameserver-policy:
                'api.*.internal': ['https://1.1.1.1/dns-query']
                '*.hk.internal': ['https://8.8.8.8/dns-query']
            """),
            b.id: try ConfigComposer.parse("proxies: [{name: other, type: http, server: other.example, port: 443}]")
        ]
        let overlapConfig = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:overlapDocs))
        let overlapDNS = try XCTUnwrap(overlapConfig["dns"] as? [String:Any])
        let overlapPolicy = try XCTUnwrap(overlapDNS["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(overlapPolicy["api.hk.internal"],["https://8.8.8.8/dns-query"])

        // Combined '+.' / '.' suffix wildcards with '*' mid-labels and YAML source-order overwrite semantics.
        let trieDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: plus-apex, type: http, server: edge.hk.internal, port: 443}
              - {name: plus-sub, type: http, server: sub.edge.hk.internal, port: 443}
              - {name: plus-miss, type: http, server: hk.internal, port: 443}
              - {name: dot-apex, type: http, server: edge.hk.corp, port: 443}
              - {name: dot-sub, type: http, server: sub.edge.hk.corp, port: 443}
              - {name: dot-deep, type: http, server: a.b.edge.hk.corp, port: 443}
              - {name: order-apex, type: http, server: corp.test, port: 443}
              - {name: order-sub, type: http, server: node.corp.test, port: 443}
            dns:
              proxy-server-nameserver-policy:
                '+.edge.*.internal': ['https://1.1.1.1/dns-query']
                '.edge.*.corp': ['https://8.8.8.8/dns-query']
                '+.corp.test': ['https://1.1.1.1/dns-query']
                '.corp.test': ['https://8.8.8.8/dns-query']
            """),
            b.id: try ConfigComposer.parse("""
            proxies:
              - {name: rev-apex, type: http, server: rev.test, port: 443}
              - {name: rev-sub, type: http, server: node.rev.test, port: 443}
            dns:
              proxy-server-nameserver-policy:
                '.rev.test': ['https://8.8.8.8/dns-query']
                '+.rev.test': ['https://1.1.1.1/dns-query']
            """)
        ]
        let trieSource = try CompositionComposer.compose(composition,profiles:[a,b],documents:trieDocs)
        let trieConfig = try ConfigComposer.parse(trieSource)
        let trieDNS = try XCTUnwrap(trieConfig["dns"] as? [String:Any])
        let triePolicy = try XCTUnwrap(trieDNS["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(triePolicy["edge.hk.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(triePolicy["sub.edge.hk.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertNil(triePolicy["hk.internal"])
        XCTAssertNil(triePolicy["edge.hk.corp"])
        XCTAssertEqual(triePolicy["sub.edge.hk.corp"],["https://8.8.8.8/dns-query"])
        XCTAssertEqual(triePolicy["a.b.edge.hk.corp"],["https://8.8.8.8/dns-query"])
        XCTAssertEqual(triePolicy["corp.test"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(triePolicy["node.corp.test"],["https://8.8.8.8/dns-query"])
        XCTAssertEqual(triePolicy["rev.test"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(triePolicy["node.rev.test"],["https://1.1.1.1/dns-query"])

        let finalYAML = try ConfigComposer.compose(source:trieSource,settings:NetworkSettings(),rules:[],secret:"test")
        XCTAssertFalse(finalYAML.contains("_lumaroute_dns_policy_order"))

        // Stripping rule-set: entries must preserve YAML source order when the remaining domain collides with an earlier key.
        let ruleSetCollisionDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: later-ruleset, type: http, server: host.corp.test, port: 443}
            dns:
              proxy-server-nameserver-policy:
                '.corp.test': ['https://1.1.1.1/dns-query']
                '.corp.test,rule-set:known': ['https://8.8.8.8/dns-query']
            """),
            b.id: try ConfigComposer.parse("""
            proxies:
              - {name: earlier-ruleset, type: http, server: host.rev.corp, port: 443}
            dns:
              proxy-server-nameserver-policy:
                '.rev.corp,rule-set:known': ['https://1.1.1.1/dns-query']
                '.rev.corp': ['https://8.8.8.8/dns-query']
            """)
        ]
        let ruleSetConfig = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:ruleSetCollisionDocs))
        let ruleSetDNS = try XCTUnwrap(ruleSetConfig["dns"] as? [String:Any])
        let ruleSetPolicy = try XCTUnwrap(ruleSetDNS["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(ruleSetPolicy["host.corp.test"],["https://8.8.8.8/dns-query"])
        XCTAssertEqual(ruleSetPolicy["host.rev.corp"],["https://8.8.8.8/dns-query"])

        // Keys starting with rule-set: or geosite: refer exclusively to rule-set/geosite names,
        // never domains — even if a rule-set name matches a node's server hostname.
        let ruleSetGroupDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: private-rs, type: http, server: corp.internal, port: 443}
              - {name: private-gs, type: http, server: geo.internal, port: 443}
            dns:
              proxy-server-nameserver:
                - 'https://1.1.1.1/dns-query'
              proxy-server-nameserver-policy:
                'rule-set:known,corp.internal': ['https://8.8.8.8/dns-query']
                'geosite:cn,geo.internal': ['https://8.8.8.8/dns-query']
            """),
            b.id: try ConfigComposer.parse("proxies: [{name: other, type: http, server: other.example, port: 443}]")
        ]
        let ruleSetGroupConfig = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:ruleSetGroupDocs))
        let ruleSetGroupDNS = try XCTUnwrap(ruleSetGroupConfig["dns"] as? [String:Any])
        let ruleSetGroupPolicy = try XCTUnwrap(ruleSetGroupDNS["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(ruleSetGroupPolicy["corp.internal"],["https://1.1.1.1/dns-query"])
        XCTAssertEqual(ruleSetGroupPolicy["geo.internal"],["https://1.1.1.1/dns-query"])

        // Bare '+' is rejected by Mihomo DomainTrie, and duplicate policyOrder keys retain their first position (OrderedMap semantics).
        let bareDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("""
            proxies:
              - {name: bare-node, type: http, server: bare.example, port: 443}
            dns:
              proxy-server-nameserver:
                - 'https://1.1.1.1/dns-query'
              proxy-server-nameserver-policy:
                '+': ['https://9.9.9.9/dns-query']
            """),
            b.id: try ConfigComposer.parse("proxies: [{name: other, type: http, server: other.example, port: 443}]")
        ]
        let bareConfig = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:bareDocs))
        let bareDNS = try XCTUnwrap(bareConfig["dns"] as? [String:Any])
        let barePolicy = try XCTUnwrap(bareDNS["proxy-server-nameserver-policy"] as? [String:[String]])
        XCTAssertEqual(barePolicy["bare.example"],["https://1.1.1.1/dns-query"])

        let dupPolicy = CompositionNodeDNS.policies(
            nodes:[["name":"dup-node","server":"sub.dup.test"]],
            dns:[
                "proxy-server-nameserver-policy":[
                    "+.dup.test":["https://4.2.2.2/dns-query"],
                    ".dup.test":["https://8.8.8.8/dns-query"]
                ]
            ],
            policyOrder:["+.dup.test",".dup.test","+.dup.test"])
        XCTAssertEqual(dupPolicy["sub.dup.test"],["https://8.8.8.8/dns-query"])
    }

    func testRoutingUpdatePolicyIgnoresDefaultSelectedChanges() throws {
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let baseDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("proxies: [{name: HK-01, type: http, server: hk1.example, port: 443}]"),
            b.id: try ConfigComposer.parse("proxies: [{name: US-01, type: http, server: us1.example, port: 8443}]")
        ]
        let source = try CompositionComposer.compose(composition,profiles:[a,b],documents:baseDocs)
        let settings = NetworkSettings()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("routing-policy-\(UUID().uuidString)")

        let previous = try ConfigComposer.compose(
            source:source,settings:settings,rules:[],secret:"test",
            selections:[
                GroupSelection(group:SubscriptionComposition.mainGroup,kind:"Selector",node:"[A] HK-01"),
                GroupSelection(group:"GLOBAL",kind:"Selector",node:SubscriptionComposition.mainGroup)
            ])
        let previousConfig = try ConfigComposer.parse(previous)
        let previousGroups = try XCTUnwrap(previousConfig["proxy-groups"] as? [[String:Any]])
        XCTAssertEqual(previousGroups.first { $0["name"] as? String == SubscriptionComposition.mainGroup }?["default-selected"] as? String,"[A] HK-01")
        XCTAssertEqual(previousGroups.first { $0["name"] as? String == "GLOBAL" }?["default-selected"] as? String,SubscriptionComposition.mainGroup)

        let hotRule = CustomRule(type:"DOMAIN",payload:"hot.test",target:"DIRECT")
        let candidateWithoutSelections = try ConfigComposer.compose(
            source:source,settings:settings,rules:[hotRule],secret:"test",selections:[])
        XCTAssertNoThrow(try RoutingUpdatePolicy.validate(previous:previous,candidate:candidateWithoutSelections,home:home))

        let candidateWithDifferentSelections = try ConfigComposer.compose(
            source:source,settings:settings,rules:[hotRule],secret:"test",
            selections:[
                GroupSelection(group:SubscriptionComposition.mainGroup,kind:"Selector",node:"[B] US-01"),
                GroupSelection(group:"GLOBAL",kind:"Selector",node:SubscriptionComposition.mainGroup)
            ])
        XCTAssertNoThrow(try RoutingUpdatePolicy.validate(previous:previous,candidate:candidateWithDifferentSelections,home:home))

        let changedPortDocs: [UUID:[String:Any]] = [
            a.id: try ConfigComposer.parse("proxies: [{name: HK-01, type: http, server: hk1.example, port: 444}]"),
            b.id: try ConfigComposer.parse("proxies: [{name: US-01, type: http, server: us1.example, port: 8443}]")
        ]
        let changedPortSource = try CompositionComposer.compose(composition,profiles:[a,b],documents:changedPortDocs)
        let candidateChangedPort = try ConfigComposer.compose(
            source:changedPortSource,settings:settings,rules:[hotRule],secret:"test",selections:[])
        XCTAssertThrowsError(try RoutingUpdatePolicy.validate(previous:previous,candidate:candidateChangedPort,home:home))
    }
}
