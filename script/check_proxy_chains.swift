import AppKit
import SwiftUI
import LumaRouteCore

/// Compiled with the actual store and views. The Python runner changes only
/// service selection in a generated AppStore copy, keeping tests off installed XPC.
@main struct ProxyChainsCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                let store = try await check()
                if CommandLine.arguments.contains("--ui") {
                    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:820,height:720),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
                    window.title = "LumaRoute · 链式代理验证"
                    let hosted = NSHostingView(rootView:ProxiesPage().environmentObject(store).padding(28).controlSize(.large))
                    hosted.sizingOptions = []
                    window.contentView = hosted
                    window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps:true)
                    // NSApplication retains its windows until this fixture exits.
                    window.isReleasedWhenClosed = false
                } else { await store.shutdown(); exit(0) }
            } catch { FileHandle.standardError.write(Data(("FAIL \(error)\n").utf8)); exit(1) }
        }
        app.run()
    }
    @MainActor static func check() async throws -> AppStore {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath:args[1]),binary = URL(fileURLWithPath:args[2])
        let upstream = Int(args[3])!,landing = Int(args[4])!,origin = Int(args[5])!
        let app = AppStore(); app.store = try LocalStore(root:root)
        app.secret = "isolated-chain-fixture"
        app.database.settings.mixedPort = Int(args[6])!; app.database.settings.controllerPort = Int(args[7])!
        app.database.settings.testURL = "http://127.0.0.1:\(origin)/204"
        app.runner = CoreRunner(binary:binary,home:root.appendingPathComponent("runtime"),secret:app.secret)
        app.page = .proxies
        let nodes = """
        proxies:
          - {name: HK, type: http, server: 127.0.0.1, port: \(upstream)}
          - {name: 'VPS.(美国)+', type: http, server: 127.0.0.1, port: \(landing)}
        """
        // Both the local node and the second provider are decoys on a closed port.
        let collision = """
        proxies:
          - {name: HK, type: http, server: 127.0.0.1, port: 9}
          - {name: 'VPS.(美国)+', type: http, server: 127.0.0.1, port: \(landing)}
        proxy-providers:
          Correct: {type: inline, payload: [{name: HK, type: http, server: 127.0.0.1, port: \(upstream)}]}
          Decoy: {type: inline, payload: [{name: HK, type: http, server: 127.0.0.1, port: 9}]}
        proxy-groups: [{name: Airport, type: select, use: [Correct]}]
        rules: ['MATCH,Airport']
        """
        let sources = [
            nodes+"\nproxy-groups: [{name: Airport, type: select, proxies: [HK]}]\nrules: ['MATCH,Airport']",
            "proxy-providers: {Remote: {type: inline, payload: [{name: HK, type: http, server: 127.0.0.1, port: \(upstream)}, {name: 'VPS.(美国)+', type: http, server: 127.0.0.1, port: \(landing)}], override: {additional-prefix: '[P] '}}}\nproxy-groups: [{name: Airport, type: select, use: [Remote], filter: HK}]\nrules: ['MATCH,Airport']",
            "http://127.0.0.1:\(upstream)#HK\nhttp://127.0.0.1:\(landing)#VPS.(美国)+",
            "proxy-providers: {Remote: {type: http, url: 'http://127.0.0.1:\(origin)/provider', interval: 3600}}\nproxy-groups: [{name: Airport, type: select, use: [Remote], filter: HK}]\nrules: ['MATCH,Airport']",
            collision,
            collision.replacingOccurrences(of:"  - {name: HK, type: http, server: 127.0.0.1, port: 9}\n",with:""),
            "hosts: {hop.fixture.test: 127.0.0.1}\n"+nodes.replacingOccurrences(of:"name: HK, type: http, server: 127.0.0.1",with:"name: HK, type: http, server: hop.fixture.test")+"\nproxy-groups: [{name: Airport, type: select, proxies: [HK]}]\nrules: ['MATCH,Airport']",
            "dns: {proxy-server-nameserver-policy: {hop.policy.test: ['127.0.0.1:\(args[8])']}}\n"+nodes.replacingOccurrences(of:"name: HK, type: http, server: 127.0.0.1",with:"name: HK, type: http, server: hop.policy.test")+"\nproxy-groups: [{name: Airport, type: select, proxies: [HK]}]\nrules: ['MATCH,Airport']"
        ]
        try await checkComposition(root:root,binary:binary,upstream:upstream,landing:landing,origin:origin)
        do { for (index,source) in sources.enumerated() {
            let profile = Profile(name:["本地节点","提供器节点","URI 节点","远程提供器","本地与来源同名","两个来源同名","自定义 hosts","节点 DNS 策略"][index],isRemote:false)
            app.database.profiles = [profile]; app.database.activeProfileID = profile.id
            var chain = ProxyChain(); chain.upstreamMode = .manual; chain.name = "香港到美国 VPS"; chain.upstream = "Airport"; chain.landing = "VPS.(美国)+"
            if index == 1 { chain.upstream = "[P] HK"; chain.upstreamProvider = "Remote"; chain.landing = "[P] VPS.(美国)+"; chain.landingProvider = "Remote" }
            if index == 2 { chain.upstream = "HK"; chain.upstreamProvider = "订阅节点"; chain.landingProvider = "订阅节点" }
            if index == 3 { chain.landingProvider = "Remote" }
            if index == 4 || index == 5 { chain.upstream = "HK"; chain.upstreamProvider = "Correct" }
            app.database.customRules = [CustomRule(type:"DOMAIN",payload:"origin.fixture.test",target:chain.groupName)]
            try app.store.commit(app.database,profiles:[profile.id:source])
            try await app.saveProxyChains([chain],profileID:profile.id)
            let live = try await app.api.proxies()
            guard let group = live[chain.groupName],group.all?.count == 1,group.all?.first != "REJECT" else { throw LumaError.message("链路未精确选中提供器落地节点：\(index)") }
            _ = try request(origin:origin,path:"reset")
            let response = try request(proxy:app.database.settings.mixedPort,origin:origin,path:"chain")
            let metrics = try request(origin:origin,path:"events")
            guard response == "origin",metrics.contains("upstream:127.0.0.1:\(landing)"),metrics.contains("landing:origin.fixture.test:80") else { throw LumaError.message("链路没有经过两跳：\(index) \(metrics)") }
            let persistent = try openTunnel(app.database.settings.mixedPort)
            defer { close(persistent) }
            try ping(persistent)
            guard let snapshot = try await app.activeSource() else { throw CheckFailure.expectedRejection }
            let probe = ServiceProbeRoute(binary:binary,root:root)
            let leaf = ProbeTarget(chain.landing,provider:chain.landingProvider)
            let path = ProbeTarget(chain.groupName,chain:true)
            do {
                try await probe.start(source:snapshot,targets:[leaf,path],live:live,providers:try await app.api.providers(),
                                      settings:app.database.settings,uplink:nil,cacheHome:app.runner.home)
                for exit in [leaf,path] {
                    let endpoint = try await probe.select(exit)
                    _ = try request(origin:origin,path:"reset")
                    _ = try request(proxy:endpoint.port,origin:origin,path:"probe")
                    let trace = try request(origin:origin,path:"events")
                    if index == 7 && exit.chain && !trace.contains("dns:hop.policy.test") {
                        throw LumaError.message("isolated core did not use the node DNS policy")
                    }
                    guard trace.contains("landing:origin.fixture.test:80"),
                          trace.contains("upstream:127.0.0.1:\(landing)") == exit.chain else {
                        throw LumaError.message("probe path mismatch \(index) \(trace)")
                    }
                    _ = try request(origin:origin,path:"reset")
                    _ = try request(proxy:app.database.settings.mixedPort,origin:origin,path:"unchanged")
                    let original = try request(origin:origin,path:"events")
                    guard original.contains("upstream:127.0.0.1:\(landing)"),
                          try await app.api.proxies()[chain.groupName]?.now == group.now else { throw CheckFailure.expectedRejection }
                }
                guard await probe.close() else { throw CheckFailure.expectedRejection }
                try ping(persistent)
                print("PASS isolated leaf and two-hop probes, existing tunnel and new main route unchanged (\(index))")
            } catch { await probe.close(); throw error }
            let saved = try LocalStore(root:root).load()
            guard saved.profiles.first?.proxyChains == [chain],try app.store.profileContent(profile.id) == source else { throw LumaError.message("保存修改了原订阅") }
            print("PASS \(profile.name): actual Mihomo traffic traverses upstream → landing → origin; original subscription and SQLite state verified")
            // Referenced chains cannot silently disappear or fall through to DIRECT.
            do { try await app.saveProxyChains([],profileID:profile.id); throw CheckFailure.expectedRejection } catch CheckFailure.expectedRejection { throw CheckFailure.expectedRejection } catch {}
            guard app.activeProfile?.proxyChains == [chain] else { throw CheckFailure.expectedRejection }
            var invalid = chain; invalid.landing = "missing"; invalid.landingProvider = nil
            do { try await app.saveProxyChains([invalid],profileID:profile.id); throw CheckFailure.expectedRejection } catch CheckFailure.expectedRejection { throw CheckFailure.expectedRejection } catch {}
            guard app.activeProfile?.proxyChains == [chain] else { throw CheckFailure.expectedRejection }
            if index == 0 {
                app.store = try LocalStore(root:root,readOnly:true)
                var modified = chain; modified.upstream = "HK"
                do { try await app.saveProxyChains([modified],profileID:profile.id); throw CheckFailure.expectedRejection } catch CheckFailure.expectedRejection { throw CheckFailure.expectedRejection } catch {}
                let active = try ConfigComposer.parse(String(contentsOf:root.appendingPathComponent("runtime/active.yaml"),encoding:.utf8))
                let clone = (active["proxies"] as? [[String:Any]])?.first { $0["name"] as? String == chain.nodePrefix+chain.landing }
                guard app.activeProfile?.proxyChains == [chain],clone?["dialer-proxy"] as? String == "Airport" else { throw LumaError.message("SQLite 保存失败未恢复原链路") }
                app.store = try LocalStore(root:root)
                print("PASS failed SQLite save rolls back the running core and committed chain; invalid and referenced removals preserve state")
            }
            if index == 3 {
                var removedNode = chain; removedNode.id = UUID(); removedNode.name = "落地已移除"; removedNode.landing = "removed-node"
                try await app.saveProxyChains([chain,removedNode],profileID:profile.id)
                let missing = try await app.api.proxies()
                guard missing[removedNode.groupName]?.all == ["REJECT"] else { throw LumaError.message("消失的落地节点回退为直连") }
                try await app.saveProxyChains([chain],profileID:profile.id)
                print("PASS a removed provider landing produces REJECT instead of a direct fallback")
            }
            if index < sources.count-1 {
                app.database.customRules = []
                try await app.saveProxyChains([],profileID:profile.id)
                let afterRemoval = try await app.api.proxies()
                guard afterRemoval[chain.groupName] == nil else { throw LumaError.message("删除链路后仍残留策略组") }
            }
        } } catch { await app.shutdown(); throw error }
        return app
    }
    static func checkComposition(root:URL,binary:URL,upstream:Int,landing:Int,origin:Int) async throws {
        let a = Profile(name:"A",isRemote:true),b = Profile(name:"B",isRemote:true)
        var combination = SubscriptionComposition(); combination.profileIDs = [a.id,b.id]
        var chain = ProxyChain(); chain.name = "Combined"; chain.upstreamMode = .manual
        chain.upstream = "[A] HK"; chain.landing = "[B] VPS"
        let source = try CompositionComposer.compose(combination,profiles:[a,b],contents:[
            a.id:"proxies: [{name: HK, type: http, server: 127.0.0.1, port: \(upstream)}]",
            b.id:"proxies: [{name: VPS, type: http, server: 127.0.0.1, port: \(landing)}]"
        ],chains:[chain])
        let nodes = try ConfigComposer.parse(source)["proxies"] as? [[String:Any]] ?? []
        let list = try JSONDecoder().decode([ProxyNode].self,from:JSONSerialization.data(withJSONObject:nodes))
        let live = Dictionary(uniqueKeysWithValues:list.map { ($0.name,$0) })
        let targets = ProbeTarget.candidates(nodes:live,providers:[:],chains:[chain])
        guard let target = targets.first(where:{ $0.chain && $0.name == chain.groupName }) else {
            throw LumaError.message("组合订阅有效链路未列入检测")
        }
        let probe = ServiceProbeRoute(binary:binary,root:root)
        do {
            try await probe.start(source:source,targets:[target],live:live,providers:[:],settings:NetworkSettings(),uplink:nil)
            let route = try await probe.select(target)
            _ = try request(origin:origin,path:"reset")
            _ = try request(proxy:route.port,origin:origin,path:"probe")
            let trace = try request(origin:origin,path:"events")
            guard trace.contains("upstream:127.0.0.1:\(landing)"),trace.contains("landing:origin.fixture.test:80"),
                  await probe.close() else { throw CheckFailure.expectedRejection }
            print("PASS composition leaf chain reached both loopback hops")
        } catch { await probe.close(); throw error }
    }
    // Keep the same TCP connection open while the isolated core starts,
    // changes selector and exits. A reconnect would hide a dropped tunnel.
    static func openTunnel(_ port:Int) throws -> Int32 {
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { throw CheckFailure.expectedRejection }
        var timeout = timeval(tv_sec:4,tv_usec:0), yes: Int32 = 1
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout.size(ofValue:timeout)))
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout.size(ofValue:yes)))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout.size(ofValue:addr))
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = UInt16(port).bigEndian
        let rc = withUnsafePointer(to:&addr) { pointer in
            pointer.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { close(fd); throw CheckFailure.expectedRejection }
        do {
            try exchange(fd,"CONNECT origin.fixture.test:80 HTTP/1.1","\r\n\r\n")
            return fd
        } catch { close(fd); throw error }
    }
    static func ping(_ fd:Int32) throws { try exchange(fd,"GET /keep HTTP/1.1","\r\n\r\norigin") }
    static func exchange(_ fd:Int32,_ line:String,_ end:String) throws {
        let data = Data((line+"\r\nHost: origin.fixture.test:80\r\n\r\n").utf8)
        guard data.withUnsafeBytes({ send(fd,$0.baseAddress,data.count,0) }) == data.count else { throw CheckFailure.expectedRejection }
        var bytes = [UInt8](repeating:0,count:4096), text = ""
        while !text.hasSuffix(end) {
            let length = recv(fd,&bytes,4096,0)
            guard length > 0,text.count < 8192 else { throw LumaError.message("Existing main connection interrupted") }
            text += String(decoding:bytes.prefix(length),as:UTF8.self)
        }
        guard text.contains(" 200 ") else { throw LumaError.message("Tunnel fixture failed") }
    }

    enum CheckFailure: Error { case expectedRejection }
    static func request(proxy: Int? = nil,origin: Int,path: String) throws -> String {
        let task = Process(),output = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
        task.arguments = ["--disable","--silent","--show-error","--fail","--max-time","8","--noproxy",proxy == nil ? "*":""]
            + (proxy.map { ["--proxy","http://127.0.0.1:\($0)"] } ?? [])
            + [proxy == nil ? "http://127.0.0.1:\(origin)/\(path)":"http://origin.fixture.test/\(path)"]
        task.standardOutput = output
        try task.run(); task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw LumaError.message("本地链路请求失败") }
        return String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
    }
}
