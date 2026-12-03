import Foundation
import LumaRouteCore

/// Real kernel routing through two loopback HTTP proxies; source names deliberately collide.
enum CompositionSuite {
    static func fixture(_ port: Int) -> String {
        """
        proxies:
          - {name: shared-node, type: http, server: 127.0.0.1, port: \(port)}
        proxy-groups:
          - {name: shared-group, type: select, include-all: true}
        dns:
          nameserver: [https://dns.alidns.com/dns-query]
        rules:
          - DOMAIN-SUFFIX,base.fixture.test,shared-group
          - MATCH,shared-group
        """
    }
    static func model() throws -> Int {
        var count = 0
        func check(_ value: Bool,_ name: String) throws {
            guard value else { throw LumaError.message("组合验收失败："+name) }; count += 1; print("PASS "+name)
        }
        let a = Profile(name:"订阅 A",isRemote:true), b = Profile(name:"订阅 B",isRemote:true)
        let profiles = [a,b]
        var plan = SubscriptionComposition(); plan.profileIDs = [a.id,b.id]
        plan.customRules = [CustomRule(type:"DOMAIN-SUFFIX",payload:"example.com",target:"DIRECT")]
        let contents = [a.id:fixture(18771),b.id:fixture(18773)]
        let source = try CompositionComposer.compose(plan,profiles:profiles,contents:contents)
        let parsed = try ConfigComposer.parse(source)
        let groups = parsed["proxy-groups"] as! [[String:Any]]
        try check((parsed["proxies"] as! [[String:Any]]).count == 2,"组合保留两份不同端口的同名节点")
        let visibleGroups = groups.filter { $0["hidden"] as? Bool != true && $0["name"] as? String != "GLOBAL" }
        let globalGroup = groups.first { $0["name"] as? String == "GLOBAL" }
        try check(visibleGroups.count == 1 && visibleGroups.first?["name"] as? String == SubscriptionComposition.mainGroup && (globalGroup?["proxies"] as? [String])?.first == SubscriptionComposition.mainGroup,"组合仅暴露一个可见主代理策略组且显式 GLOBAL 默认指向主代理")
        let mainMembers = visibleGroups.first?["proxies"] as? [String] ?? []
        try check(mainMembers == [SubscriptionComposition.fallbackGroup,SubscriptionComposition.automaticGroup,"[订阅 A] shared-node","[订阅 B] shared-node"],"主代理组包含自动故障转移、自动最低延迟与全部去重节点")
        let fallbackGroup = groups.first { $0["name"] as? String == SubscriptionComposition.fallbackGroup }
        let autoGroup = groups.first { $0["name"] as? String == SubscriptionComposition.automaticGroup }
        try check(fallbackGroup?["hidden"] as? Bool == true && fallbackGroup?["type"] as? String == "fallback" && autoGroup?["hidden"] as? Bool == true && autoGroup?["type"] as? String == "url-test","自动故障转移与自动最低延迟组以隐藏组形式生成")
        try check(!groups.contains { ($0["name"] as? String)?.contains("shared-group") == true },"不导入机场原有策略组")
        try check(parsed["rules"] as? [String] == ["GEOIP,LAN,DIRECT,no-resolve","GEOSITE,cn,DIRECT","GEOIP,CN,DIRECT,no-resolve","MATCH,"+SubscriptionComposition.mainGroup],"内置局域网与中国大陆直连分流规则")
        let prepared = try ConfigComposer.parse(ConfigComposer.compose(source:source,settings:NetworkSettings(),rules:plan.customRules,secret:"synthetic"))
        try check((prepared["rules"] as! [String]).first == "DOMAIN-SUFFIX,example.com,DIRECT","自定义规则优先于内置分流规则")
        let airport = Profile(name:"机场",isRemote:true), vps = Profile(name:"美国VPS",isRemote:false), res = Profile(name:"住宅IP",isRemote:false)
        let airportDoc = """
        proxies:
          - {name: '网站: https://example.org', type: http, server: 127.0.0.1, port: 18770}
          - {name: '剩余流量: 100GB', type: http, server: 127.0.0.1, port: 18779}
          - {name: 香港01, type: http, server: 127.0.0.1, port: 18771}
        """
        let vpsDoc = "proxies: [{name: US-VPS, type: http, server: 127.0.0.1, port: 18773}]"
        let resDoc = "proxies: [{name: US-Res, type: http, server: 127.0.0.1, port: 18774}]"
        var chainPlan = SubscriptionComposition(); chainPlan.profileIDs = [airport.id,vps.id,res.id]
        var chainA = ProxyChain(); chainA.name = "VPS链路"; chainA.landing = "[美国VPS] US-VPS"
        var chainB = ProxyChain(); chainB.name = "住宅链路"; chainB.landing = "[住宅IP] US-Res"
        let chained = try ConfigComposer.parse(CompositionComposer.compose(chainPlan,profiles:[airport,vps,res],contents:[airport.id:airportDoc,vps.id:vpsDoc,res.id:resDoc],chains:[chainA,chainB]))
        let chainedGroups = chained["proxy-groups"] as! [[String:Any]]
        let sharedAuto = chainedGroups.first { $0["name"] as? String == ProxyChain.sharedAutoUpstreamGroup }
        try check(sharedAuto?["hidden"] as? Bool == true && sharedAuto?["proxies"] as? [String] == ["[机场] 香港01"],"链路自动故障转移前置池自动排除落地订阅与公告信息节点")
        var invalid = plan; invalid.profileIDs = [a.id,a.id]
        var rejected = false; do { try invalid.validate(profiles:profiles) } catch { rejected = true }
        try check(rejected,"拒绝重复成员，避免重复聚合")
        invalid = plan; invalid.profileIDs = [a.id]
        rejected = false; do { try invalid.validate(profiles:profiles) } catch { rejected = true }
        try check(rejected,"拒绝少于 2 个成员的组合")
        var nested = Profile(name:"子组合",isRemote:false); nested.composition = plan
        invalid = plan; invalid.profileIDs = [a.id,nested.id]
        rejected = false; do { try invalid.validate(profiles:[a,b,nested]) } catch { rejected = true }
        try check(rejected,"拒绝组合嵌套引用另一个组合")
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("work/composition-store-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        var composite = Profile(name:"组合",isRemote:false); composite.composition = plan
        var database = AppDatabase(); database.profiles = [a,b,composite]; database.activeProfileID = composite.id
        database.customRules = [CustomRule(payload:"single.test",target:"shared-group")]
        try store.commit(database,profiles:[a.id:contents[a.id]!,b.id:contents[b.id]!,composite.id:source])
        try check(try LocalStore(root:root).load().profiles.last?.composition == plan,"组合成员和自定义规则在 SQLite 重开后保留")
        let backup = try store.backup(database)
        let (restored,_) = try store.readBackup(backup)
        try check(restored.profiles.last?.composition == plan && restored.customRules == database.customRules,"备份保留组合定义及独立的单订阅自定义规则")
        let old = "{\"name\":\"legacy\",\"isRemote\":false,\"displaySource\":\"local\",\"created\":0,\"updateHours\":6,\"nodeCount\":0,\"id\":\"\(a.id)\"}"
        try check(try JSONDecoder().decode(Profile.self,from:Data(old.utf8)).composition == nil,"旧版单订阅数据无需迁移即可读取")
        var duplicateNames = profiles; duplicateNames[1].name = duplicateNames[0].name
        let aliases = plan.aliases(profiles:duplicateNames)
        try check(aliases[a.id] != aliases[b.id],"订阅本身同名时仍能区分来源")
        return count
    }
    static func run(binary: URL,home: URL) async throws {
        var passed = 0
        func check(_ value: Bool,_ name: String) throws {
            guard value else { throw LumaError.message("组合集成失败："+name) }; passed += 1; print("PASS "+name)
        }
        let a = Profile(name:"A",isRemote:false), b = Profile(name:"B",isRemote:false)
        var plan = SubscriptionComposition(); plan.profileIDs = [a.id,b.id]
        plan.customRules = [
            CustomRule(type:"DOMAIN-SUFFIX",payload:"a.fixture.test",target:"[A] shared-node"),
            CustomRule(type:"DOMAIN-SUFFIX",payload:"b.fixture.test",target:"[B] shared-node")
        ]
        let profiles = [a,b]
        var settings = NetworkSettings(); settings.controllerPort = 19931; settings.mixedPort = 19930; settings.testURL = "http://127.0.0.1:18772/204"
        let secret = UUID().uuidString+UUID().uuidString
        let runner = CoreRunner(binary:binary,home:home,secret:secret)
        let api = MihomoAPI(port:settings.controllerPort,secret:secret)
        func apply(_ inputs: [UUID:String],composition: SubscriptionComposition) async throws {
            let source = try CompositionComposer.compose(composition,profiles:profiles,contents:inputs,settings:settings)
            try PrivilegedConfigurationPolicy.validate(source)
            let (yaml,file) = try await runner.prepare(source:source,settings:settings,rules:composition.customRules)
            try await runner.validate(file:file); try await runner.apply(yaml:yaml,settings:settings)
        }
        let inputs = [a.id:fixture(18771),b.id:fixture(18773)]
        try await apply(inputs,composition:plan)
        do {
            try check(try await route(settings.mixedPort,"a.fixture.test") == "tokyo","域名 A 的真实请求使用订阅 A 节点")
            try check(try await route(settings.mixedPort,"child.b.fixture.test") == "osaka","域名 B 及子域名的真实请求使用订阅 B 节点")
            let nodes = try await api.proxies()
            let visibleGroups = nodes.values.filter { $0.isGroup && $0.name != "GLOBAL" && $0.hidden != true }
            try check(visibleGroups.map(\.name) == [SubscriptionComposition.mainGroup] && nodes["[A] shared-group"] == nil && nodes["[B] shared-group"] == nil,"真实内核仅暴露主代理组且不混入源策略组")
            try await api.select(group:SubscriptionComposition.mainGroup,node:"[B] shared-node")
            try check(try await route(settings.mixedPort,"other.test") == "osaka","主代理组可手动切换至指定订阅节点作为默认出口")
            var changed = inputs; changed[a.id] = fixture(18773); changed[b.id] = fixture(18771)
            try await apply(changed,composition:plan)
            let updatedA = try await route(settings.mixedPort,"a.fixture.test")
            let updatedB = try await route(settings.mixedPort,"b.fixture.test")
            try check(updatedA == "osaka" && updatedB == "tokyo","成员内容更新后组合采用新节点配置")
            plan.customRules[1].enabled = false
            try await apply(inputs,composition:plan)
            try await api.select(group:SubscriptionComposition.mainGroup,node:"[B] shared-node")
            try check(try await route(settings.mixedPort,"b.fixture.test") == "osaka","停用自定义规则后流量回退到主代理组")
            var bad = inputs; bad[b.id] = "proxies: [{name: broken, type: unknown}]"
            var failed = false; do { try await apply(bad,composition:plan) } catch { failed = true }
            let retainedRoute = try await route(settings.mixedPort,"a.fixture.test")
            try check(failed && retainedRoute == "tokyo","无效成员候选被拒绝，原有配置继续服务")
            let single = inputs[a.id]!
            let (singleYAML,singleFile) = try await runner.prepare(source:single,settings:settings,rules:[])
            try await runner.validate(file:singleFile); try await runner.apply(yaml:singleYAML,settings:settings)
            try check(try await route(settings.mixedPort,"b.fixture.test") == "tokyo","切回单订阅后恢复该订阅的原始分流")
            let singles = try await api.proxies()
            try check(singles["shared-node"] != nil && singles["[B] shared-node"] == nil,"单订阅不带组合来源前缀或其他订阅节点")
            await runner.stop()
        } catch { await runner.stop(); throw error }
        print("composition integration passed: \(passed) assertions")
    }
    static func route(_ port: Int,_ host: String) async throws -> String {
        try await Task.detached {
            let process = Process(); let output = Pipe()
            process.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
            process.arguments = ["--disable","--silent","--fail","--noproxy","","--proxy","http://127.0.0.1:\(port)","--max-time","5","http://\(host)/route?fresh=\(UUID().uuidString)"]
            process.standardOutput = output; process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw LumaError.message("组合代理请求失败") }
            guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],let route = object["route"] as? String else { throw LumaError.message("测试出口返回无效响应") }
            return route
        }.value
    }
}
