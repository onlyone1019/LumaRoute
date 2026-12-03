import XCTest
import Darwin
@testable import LumaRouteCore

@MainActor
final class SingleGroupRuntimeTests: XCTestCase {
    func testNonJSONProviderOverrideReturnsAnErrorBeforeDecoding() async throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var group = Profile(name:"Single",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [a.id,b.id]
        group.composition = composition
        var database = AppDatabase(); database.profiles = [a,b,group]; database.activeProfileID = group.id
        let document = """
        proxy-providers:
          malformed:
            type: inline
            payload: [{name: test, type: http, server: 127.0.0.1, port: 8080}]
            override: {routing-mark: .inf}
        """
        try store.commit(database,profiles:[a.id:document,b.id:"proxies: []"])
        let loader = ConfigurationLoader(nodeSourceDecoder:URL(fileURLWithPath:"/usr/bin/true"))
        do {
            _ = try await loader.source(configuration:database,store:store)
            XCTFail("non-JSON override accepted")
        } catch { XCTAssertTrue(error.localizedDescription.contains("无效类型")) }
    }

    func testCancellingNodeDecodingStopsTheSubprocess() async throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        let binary = root.appendingPathComponent("decoder")
        try "#!/bin/sh\n: > \"$0.ready\"\nexec /bin/sleep 15\n".write(to:binary,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:binary.path)
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var group = Profile(name:"Single",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [a.id,b.id]
        group.composition = composition
        var database = AppDatabase(); database.profiles = [a,b,group]; database.activeProfileID = group.id
        try store.commit(database,profiles:[a.id:"http://127.0.0.1:8080#test",b.id:"proxies: []"])
        let loader = ConfigurationLoader(nodeSourceDecoder:binary)
        let snapshot = database
        let task = Task { try await loader.source(configuration:snapshot,store:store) }
        defer { task.cancel() }
        let ready = binary.appendingPathExtension("ready")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath:ready.path) { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath:ready.path))
        let start = ContinuousClock.now
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled decoding completed") } catch is CancellationError {}
        XCTAssertLessThan(start.duration(to:.now),.seconds(2))
    }

    private func commitNodeSources(_ loader: ConfigurationLoader,_ store: LocalStore,profileID: UUID,source: String) async throws -> [String] {
        let batch = try await loader.takeNodeSources(profileID:profileID,source:source)
        try await store.saveNodeSourcesAsync(profileID:profileID,changes:batch.changes)
        return batch.stale
    }

    func testDecodesAndDeduplicatesInlineFileAndBase64Sources() async throws {
        guard let path = ProcessInfo.processInfo.environment["LUMAROUTE_NODE_SOURCE_TEST_DECODER"] else {
            throw XCTSkip("Set LUMAROUTE_NODE_SOURCE_TEST_DECODER to the built NodeSource utility")
        }
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try LocalStore(root:root)
        let loader = ConfigurationLoader(nodeSourceDecoder:URL(fileURLWithPath:path))
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var group = Profile(name:"Single",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [a.id,b.id]
        group.composition = composition
        var database = AppDatabase(); database.profiles = [a,b,group]; database.activeProfileID = group.id
        let aContent = """
        proxy-providers:
          inline:
            type: inline
            payload:
              - {name: yaml, type: http, server: 127.0.0.1, port: 38080}
          local:
            type: file
            path: /must-not-be-read-by-the-app
        """
        let bContent = Data("http://127.0.0.1:38080#base64\n".utf8).base64EncodedString()
        try store.commit(database,profiles:[a.id:aContent,b.id:bContent])
        let sources = try await loader.nodeSources(for:composition,profiles:database.profiles,store:store)
        let file = try XCTUnwrap(sources.first(where:{$0.isFile}))
        let input = root.appendingPathComponent("imported")
        try "http://127.0.0.1:38080#file\nhttp://127.0.0.1:38081#another\n".write(to:input,atomically:true,encoding:.utf8)
        let draft = UUID()
        try await loader.stageNodeSource(input,draftID:draft,sourceID:file.id)
        do {
            _ = try await loader.source(configuration:database,store:store)
            XCTFail("a pending file import must be invisible to the active composition")
        } catch {}
        let compiled = try await loader.source(configuration:database,store:store,nodeSourceDraftID:draft)
        let source = try XCTUnwrap(compiled)
        let identifiers = try ConfigComposer.parse(source)[CompositionComposer.manifestKey] as? [String:String]
        XCTAssertEqual(Set(identifiers?.keys.sorted() ?? []),["[A] yaml","[A] another"])
        let initial = try await loader.takeNodeSources(profileID:group.id,source:source)
        try store.commit(database,profiles:[group.id:source],nodeSources:[group.id:try XCTUnwrap(initial.changes)])
        let loadedAgain = try await loader.source(configuration:database,store:store)
        XCTAssertEqual(loadedAgain,source)
        let savedFileSources = try await loader.nodeSources(for:composition,profiles:database.profiles,store:store,owner:group.id)
        XCTAssertEqual(savedFileSources.first(where:{$0.id == file.id})?.hasSavedFile,true)

        try await store.saveNodeSourcesAsync(profileID:group.id,changes:NodeSourceChanges(snapshots:["old-provider.json":Data("obsolete".utf8)]))
        let backup = try store.backup(database)
        let backupStore = try LocalStore(root:backup,readOnly:true)
        XCTAssertNil(try backupStore.nodeSourceSnapshot(profileID:group.id,key:"old-provider.json"))
        let newerDraft = UUID(),background = UUID()
        try "http://127.0.0.1:38082#replacement\n".write(to:input,atomically:true,encoding:.utf8)
        try await loader.stageNodeSource(input,draftID:newerDraft,sourceID:file.id)
        let candidate = try await loader.source(configuration:database,store:store,nodeSourceDraftID:newerDraft)
        let newer = try XCTUnwrap(candidate)
        let inProgress = try await loader.source(configuration:database,store:store,nodeSourceOperationID:background)
        XCTAssertEqual(inProgress,source)
        let pending = try await loader.takeNodeSources(profileID:group.id,source:newer)
        XCTAssertEqual(pending.changes?.snapshots.count,1)
        let other = try await loader.takeNodeSources(profileID:group.id,source:source,operationID:background)
        XCTAssertTrue(other.changes?.snapshots.isEmpty == true)
        var badDatabase = database; badDatabase.profiles.append(group)
        XCTAssertThrowsError(try store.commit(badDatabase,profiles:[group.id:newer],nodeSources:[group.id:try XCTUnwrap(pending.changes)]))
        let afterFailure = try await loader.source(configuration:database,store:store)
        XCTAssertEqual(afterFailure,source)
        XCTAssertNotNil(try store.nodeSourceSnapshot(profileID:group.id,key:"old-provider.json"))
        try store.commit(database,profiles:[group.id:newer],nodeSources:[group.id:try XCTUnwrap(pending.changes)])
        XCTAssertNil(try store.nodeSourceSnapshot(profileID:group.id,key:"old-provider.json"))
        let fromBackup = try await loader.source(configuration:database,store:backupStore)
        XCTAssertEqual(fromBackup,source)
        let migrated = try LocalStore(root:root.appendingPathComponent("migrated"))
        let (saved,profiles) = try migrated.readBackup(backup)
        try migrated.commitBackup(saved,profiles:profiles,from:backup)
        let afterRestore = try await loader.source(configuration:saved,store:migrated)
        XCTAssertEqual(afterRestore,source)
        // Re-seed an obsolete snapshot right before the next commit under test so cleanup is directly verified.
        try await store.saveNodeSourcesAsync(profileID:group.id,changes:NodeSourceChanges(snapshots:["obsolete-after-edit.json":Data("stale".utf8)]))
        XCTAssertNotNil(try store.nodeSourceSnapshot(profileID:group.id,key:"obsolete-after-edit.json"))
        var updatedDatabase = database
        updatedDatabase.profiles[2].composition?.customRules = [CustomRule(type:"DOMAIN",payload:"example.test",target:"DIRECT")]
        let rawUpdatedSource = try await loader.source(configuration:updatedDatabase,store:store)
        let updatedSource = try XCTUnwrap(rawUpdatedSource)
        let updatedBatch = try await loader.takeNodeSources(profileID:group.id,source:updatedSource)
        try store.commit(updatedDatabase,profiles:[group.id:updatedSource],nodeSources:[group.id:try XCTUnwrap(updatedBatch.changes)])
        XCTAssertNil(try store.nodeSourceSnapshot(profileID:group.id,key:"obsolete-after-edit.json"))
        XCTAssertNotNil(try store.nodeSourceSnapshot(profileID:group.id,key:SingleGroupNodeSources.fileKey(file.id)))
    }

    func testRealCoreRefreshChainAndFailClosedSelection() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let decoderPath = environment["LUMAROUTE_NODE_SOURCE_TEST_DECODER"] else {
            throw XCTSkip("Set LUMAROUTE_NODE_SOURCE_TEST_DECODER to the built NodeSource utility")
        }
        let decoder = URL(fileURLWithPath:decoderPath)
        let core = URL(fileURLWithPath:environment["LUMAROUTE_SINGLE_GROUP_TEST_CORE"] ?? "Resources/Core/mihomo-arm64").standardizedFileURL
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        fixture.arguments = [URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/single_group_proxy.py").path,root.path]
        defer {
            if fixture.isRunning { fixture.terminate(); fixture.waitUntilExit() }
            try? FileManager.default.removeItem(at:root)
        }
        try fixture.run()
        let portFile = root.appendingPathComponent("ports")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath:portFile.path) {
            try await Task.sleep(for:.milliseconds(10))
        }
        let ports = try JSONDecoder().decode([String:Int].self,from:Data(contentsOf:portFile))
        let origin = try XCTUnwrap(ports["origin"]),upstream = try XCTUnwrap(ports["upstream"]),landing = try XCTUnwrap(ports["landing"])
        var settings = NetworkSettings(); settings.mixedPort = try XCTUnwrap(ports["proxy"]); settings.controllerPort = try XCTUnwrap(ports["controller"])
        settings.mode = .rule
        let store = try LocalStore(root:root.appendingPathComponent("store"))
        let runner = CoreRunner(binary:core,home:root.appendingPathComponent("core"),secret:"single-group-fixture-secret")
        let api = MihomoAPI(port:settings.controllerPort,secret:"single-group-fixture-secret")
        let loader = ConfigurationLoader(nodeSourceDecoder:decoder)
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var group = Profile(name:"Single",isRemote:false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [a.id,b.id]
        group.composition = composition
        var database = AppDatabase(); database.profiles = [a,b,group]; database.activeProfileID = group.id; database.settings = settings
        let aContent = "proxies: [{name: fixed, type: http, server: 127.0.0.1, port: \(upstream)}]"
        let bContent = """
        proxy-providers:
          test-source:
            type: http
            url: http://127.0.0.1:\(origin)/nodes-redirect
            interval: '1'
            proxy: old-group
            header:
              Authorization: ['Bearer fixture']
            filter: '^(duplicate|landing|renamed)$'
            override:
              additional-prefix: 'remote '
        """
        try store.commit(database,profiles:[a.id:aContent,b.id:bContent])
        let providerFile = root.appendingPathComponent("nodes.yaml")
        func changeProvider(_ lines: String) throws { try lines.write(to:providerFile,atomically:true,encoding:.utf8) }
        func proxy(_ label: String,_ port: Int) -> String { "  - {name: \(label), type: http, server: 127.0.0.1, port: \(port)}" }
        func source(_ refresh: NodeSourceRefresh = .cached,draftID: UUID? = nil) async throws -> String {
            let candidate = try await loader.source(configuration:database,store:store,providerRefresh:refresh,nodeSourceDraftID:draftID)
            return try XCTUnwrap(candidate)
        }
        func apply(_ yaml: String,rules: [CustomRule] = []) async throws -> ConfigurationMetadata {
            let prepared = try await runner.prepareWithMetadata(source:yaml,settings:settings,rules:rules)
            try await runner.validate(file:prepared.file)
            try await runner.apply(yaml:prepared.yaml,settings:settings)
            return prepared.metadata
        }
        func request() async throws -> String {
            try await Task.detached {
                let call = Process(),pipe = Pipe()
                call.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
                call.arguments = ["--disable","--silent","--fail","--noproxy","","--proxy","http://127.0.0.1:\(ports["proxy"]!)",
                    "--max-time","3","http://single-group.fixture/check"]
                call.standardOutput = pipe; call.standardError = FileHandle.nullDevice
                try call.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); call.waitUntilExit()
                guard call.terminationStatus == 0 else { throw URLError(.cannotConnectToHost) }
                return String(decoding:data,as:UTF8.self)
            }.value
        }
        func events() async throws -> [String] {
            let (data,_) = try await SubscriptionTransport.fetch(URL(string:"http://127.0.0.1:\(origin)/events")!,userAgent:"fixture",proxy:nil)
            return try JSONDecoder().decode([String].self,from:data)
        }
        do {
            try changeProvider("proxies:\n"+[proxy("duplicate",upstream),proxy("landing",landing),proxy("skip",origin)].joined(separator:"\n"))
            let choices = try await loader.nodeSources(for:composition,profiles:database.profiles,store:store)
            let namedSource = try XCTUnwrap(choices.first(where:{$0.needsDownloadRoute}))
            do {
                _ = try await source()
                XCTFail("a previously named download policy requires an explicit replacement")
            } catch {}
            database.profiles[2].composition?.providerDownloadRoutes = [namedSource.id:.direct]
            let draftID = UUID()
            let preview = try await loader.previewCompositionOutlets(profile:database.profiles[2],configuration:database,
                store:store,localProxyPort:nil,draftID:draftID)
            XCTAssertEqual(preview.count,2)
            // The server becomes unavailable between reading candidates and saving.
            try FileManager.default.removeItem(at:providerFile)
            let initial = try await source(draftID:draftID)
            let metadata = try await apply(initial)
            try await store.saveNodeSourcesAsync(profileID:group.id,changes:NodeSourceChanges(snapshots:["obsolete.json":Data("old".utf8)]))
            _ = try await commitNodeSources(loader,store,profileID:group.id,source:initial)
            XCTAssertNil(try store.nodeSourceSnapshot(profileID:group.id,key:"obsolete.json"))
            XCTAssertEqual(metadata.groupOrder,[SubscriptionComposition.mainGroup])
            XCTAssertEqual(metadata.nodeIdentities.count,2)
            let ordinary = try XCTUnwrap(metadata.nodeIdentities["[A] fixed"])
            let landingID = try XCTUnwrap(metadata.nodeIdentities["[B] remote landing"])
            try await api.select(group:SubscriptionComposition.mainGroup,node:"[A] fixed")
            do {
                try await runner.apply(yaml:"proxies: [{name: broken, type: unknown}]",settings:settings)
                XCTFail("invalid reload should fail")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.rolledBack)
            }
            let afterRollback = try await api.proxies()
            XCTAssertEqual(afterRollback[SubscriptionComposition.mainGroup]?.now,"[A] fixed")
            let directResult = try await request(),directEvents = try await events()
            XCTAssertEqual(directResult,"origin"); XCTAssertEqual(directEvents,["upstream"])
            var chain = ProxyChain(); chain.name = "Fixture"; chain.upstreamMode = .manual
            chain.upstream = "[A] fixed"; chain.landing = "[B] remote landing"
            chain.upstreamIdentity = ordinary; chain.landingIdentity = landingID
            database.profiles[2].proxyChains = [chain]
            let chainMetadata = try await apply(try await source())
            let chainID = try XCTUnwrap(chainMetadata.nodeIdentities[chain.groupName])
            XCTAssertFalse(chainID.isEmpty)
            let choiceKey = SubscriptionComposition.choiceKey(group.id)
            let encodedChainChoice = SubscriptionComposition.encodeChoice(chain.groupName,identities:chainMetadata.nodeIdentities)
            XCTAssertNil(database.savedChoices[choiceKey])
            try store.save(database)
            let beforeSaveChoice = try LocalStore(root:store.root).load()
            XCTAssertNil(beforeSaveChoice.savedChoices[choiceKey])
            try await store.saveChoiceAsync(group:choiceKey,node:encodedChainChoice)
            let reopened = try LocalStore(root:store.root).load()
            XCTAssertEqual(reopened.savedChoices[choiceKey],encodedChainChoice)
            let restoredChainSelections = chainMetadata.selections(savedChoices:reopened.savedChoices,profileID:group.id)
            XCTAssertEqual(restoredChainSelections.first { $0.group == SubscriptionComposition.mainGroup }?.node,chain.groupName)
            XCTAssertEqual(restoredChainSelections.first { $0.group == "GLOBAL" }?.node,SubscriptionComposition.mainGroup)
            try await api.select(group:SubscriptionComposition.mainGroup,node:chain.groupName)
            let chainSource = try await source()
            await runner.stop()
            _ = try await apply(chainSource)
            try await GroupSelection.restore(restoredChainSelections,api:api)
            let chainResult = try await request(),chainEvents = try await events()
            XCTAssertEqual(chainResult,"origin"); XCTAssertEqual(chainEvents,["upstream","landing"])

            try await Task.sleep(for:.seconds(1.1))
            let due = await loader.nodeSourcesDue(profileID:group.id)
            XCTAssertTrue(due)
            try changeProvider("proxies:\n"+proxy("renamed",landing))
            let renamed = try await source(.due)
            let renameMetadata = try await apply(renamed)
            _ = try await commitNodeSources(loader,store,profileID:group.id,source:renamed)
            XCTAssertEqual(renameMetadata.nodeIdentities["[B] remote renamed"],landingID)
            XCTAssertEqual(renameMetadata.missingChains,[])
            let restoredRenameSelections = renameMetadata.selections(savedChoices:reopened.savedChoices,profileID:group.id)
            XCTAssertEqual(restoredRenameSelections.first { $0.group == SubscriptionComposition.mainGroup }?.node,chain.groupName)
            try await GroupSelection.restore(restoredRenameSelections,api:api)
            let renamedResult = try await request(),renamedEvents = try await events()
            XCTAssertEqual(renamedResult,"origin"); XCTAssertEqual(renamedEvents,["upstream","landing"])

            try changeProvider("proxies:\n"+proxy("landing",landing))
            let unrelated = try await source(.member(a.id))
            XCTAssertEqual(unrelated,renamed)
            let refreshed = try await source(.member(b.id))
            XCTAssertNotEqual(refreshed,renamed)
            let refreshedConfig = try ConfigComposer.parse(refreshed)
            let refreshedIDs = try XCTUnwrap(refreshedConfig[CompositionComposer.manifestKey] as? [String:String])
            XCTAssertEqual(refreshedIDs["[B] remote landing"],landingID)

            try changeProvider("<html>temporary failure</html>")
            let stale = try await source(.member(b.id))
            let warnings = try await commitNodeSources(loader,store,profileID:group.id,source:stale)
            XCTAssertEqual(stale,renamed); XCTAssertEqual(warnings,["B · test-source"])
            try changeProvider("proxies: [{type: http, server: 127.0.0.1, port: \(landing)}]")
            let malformed = try await source(.all)
            let malformedBatch = try await loader.takeNodeSources(profileID:group.id,source:malformed)
            XCTAssertEqual(malformed,renamed)
            XCTAssertEqual(malformedBatch.stale,["B · test-source"])
            XCTAssertTrue(malformedBatch.changes?.snapshots.isEmpty == true)
            try changeProvider("proxies:\n"+proxy("duplicate",upstream))
            let removed = try await source(.all)
            let removal = try await apply(removed,rules:[CustomRule(type:"DOMAIN",payload:"single-group.fixture",target:chain.groupName)])
            _ = try await commitNodeSources(loader,store,profileID:group.id,source:removed)
            XCTAssertEqual(removal.missingChains,[chain.id.uuidString])
            var rejected = false
            do { _ = try await request() } catch { rejected = true }
            XCTAssertTrue(rejected)

            let single = try await runner.prepareWithMetadata(source:aContent,settings:settings,rules:[])
            try await runner.apply(yaml:single.yaml,settings:settings)
            let restored = try await request()
            XCTAssertEqual(restored,"origin")
            await runner.stop()
        } catch {
            await runner.stop()
            throw error
        }
    }

    func testRealCoreAutoFallbackFailoverAndRuleSubscriptionChain() async throws {
        let environment = ProcessInfo.processInfo.environment
        #if arch(x86_64)
        let defaultCore = "Resources/Core/mihomo-x86_64"
        #else
        let defaultCore = "Resources/Core/mihomo-arm64"
        #endif
        let core = URL(fileURLWithPath:environment["LUMAROUTE_SINGLE_GROUP_TEST_CORE"] ?? defaultCore).standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath:core.path) else {
            throw XCTSkip("Mihomo core binary not found at \(core.path)")
        }
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let script = root.appendingPathComponent("failover_fixture.py")
        let python = #"""
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from pathlib import Path
        import json
        import select
        import socket
        import sys
        import threading

        root = Path(sys.argv[1])
        events = []
        lock = threading.Lock()
        primary_down = threading.Event()


        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_GET(self):
                if self.path == "/generate_204" or self.path.endswith("/generate_204"):
                    self.send_response(204)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if self.path == "/events":
                    with lock:
                        data = json.dumps(events).encode()
                        events.clear()
                elif self.path == "/fail-primary":
                    if not primary_down.is_set():
                        primary_down.set()
                        primary.shutdown()
                        primary.server_close()
                    data = b"down"
                else:
                    data = b"origin"
                self.send_response(200)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_CONNECT(self):
                if self.path in ("health.fixture:80", f"127.0.0.1:{origin.server_port}"):
                    port = origin.server_port
                    record = False
                elif self.path == "single-group.fixture:80":
                    port = origin.server_port
                    record = True
                elif self.path == f"127.0.0.1:{landing.server_port}":
                    port = landing.server_port
                    record = True
                else:
                    self.send_error(403)
                    return
                if record:
                    with lock:
                        events.append(self.server.role)
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=5) as destination:
                        self.send_response(200)
                        self.end_headers()
                        self.wfile.flush()
                        while True:
                            ready, _, _ = select.select([self.connection, destination], [], [], 5)
                            if not ready:
                                return
                            for peer in ready:
                                data = peer.recv(65536)
                                if not data:
                                    return
                                (destination if peer is self.connection else self.connection).sendall(data)
                except OSError:
                    pass


        def serve(role):
            server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            server.daemon_threads = True
            server.role = role
            threading.Thread(target=lambda: server.serve_forever(poll_interval=0.05), daemon=True).start()
            return server


        origin = serve("origin")
        landing = serve("landing")
        primary = serve("primary")
        secondary = serve("secondary")
        with socket.socket() as controller, socket.socket() as proxy:
            controller.bind(("127.0.0.1", 0))
            proxy.bind(("127.0.0.1", 0))
            info = {server.role: server.server_port for server in (origin, primary, secondary, landing)}
            info.update(controller=controller.getsockname()[1], proxy=proxy.getsockname()[1])
            (root / "ports.tmp").write_text(json.dumps(info))
        (root / "ports.tmp").rename(root / "ports")
        threading.Event().wait()
        """#
        try python.write(to:script,atomically:true,encoding:.utf8)

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        fixture.arguments = [script.path,root.path]
        defer {
            if fixture.isRunning { fixture.terminate(); fixture.waitUntilExit() }
            try? FileManager.default.removeItem(at:root)
        }
        try fixture.run()
        let portFile = root.appendingPathComponent("ports")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath:portFile.path) {
            try await Task.sleep(for:.milliseconds(10))
        }
        let ports = try JSONDecoder().decode([String:Int].self,from:Data(contentsOf:portFile))
        let origin = try XCTUnwrap(ports["origin"])
        let primary = try XCTUnwrap(ports["primary"])
        let secondary = try XCTUnwrap(ports["secondary"])
        let landing = try XCTUnwrap(ports["landing"])
        let proxyPort = try XCTUnwrap(ports["proxy"])
        let controllerPort = try XCTUnwrap(ports["controller"])

        var settings = NetworkSettings()
        settings.mixedPort = proxyPort
        settings.controllerPort = controllerPort
        settings.mode = .rule
        settings.testURL = "http://health.fixture/generate_204"
        settings.testTimeout = 1000

        let runner = CoreRunner(binary:core,home:root.appendingPathComponent("core"),secret:"failover-fixture-secret")
        let api = MihomoAPI(port:controllerPort,secret:"failover-fixture-secret")

        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let aDoc = try ConfigComposer.parse("""
        proxies:
          - {name: '剩余流量: 99GB', type: http, server: 127.0.0.1, port: 1}
          - {name: primary, type: http, server: 127.0.0.1, port: \(primary)}
          - {name: secondary, type: http, server: 127.0.0.1, port: \(secondary)}
        """)
        let bDoc = try ConfigComposer.parse("proxies: [{name: vps, type: http, server: 127.0.0.1, port: \(landing)}]")
        let baseline = try ConfigComposer.parse(CompositionComposer.compose(composition,profiles:[a,b],documents:[a.id:aDoc,b.id:bDoc],settings:settings))
        let baselineIDs = try XCTUnwrap(baseline[CompositionComposer.manifestKey] as? [String:String])

        var chain = ProxyChain()
        chain.name = "自动中转"
        chain.upstreamMode = .autoFallback
        chain.landing = "[B] vps"
        chain.landingIdentity = try XCTUnwrap(baselineIDs["[B] vps"])

        var ruleSub = RuleSubscription(profileID:UUID(),catalogID:"proxy",target:chain.groupName)
        ruleSub.priority = .supplement
        let ruleSnapshot = RuleSubscriptionSnapshot(subscription:ruleSub,content:"payload:\n  - 'single-group.fixture'\n")

        func request() async throws -> String {
            try await Task.detached {
                let call = Process(),pipe = Pipe()
                call.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
                call.arguments = ["--disable","--silent","--fail","--noproxy","","--proxy","http://127.0.0.1:\(proxyPort)",
                    "--max-time","3","http://single-group.fixture/check"]
                call.standardOutput = pipe; call.standardError = FileHandle.nullDevice
                try call.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); call.waitUntilExit()
                guard call.terminationStatus == 0 else { throw URLError(.cannotConnectToHost) }
                return String(decoding:data,as:UTF8.self)
            }.value
        }
        func events() async throws -> [String] {
            let (data,_) = try await SubscriptionTransport.fetch(URL(string:"http://127.0.0.1:\(origin)/events")!,userAgent:"fixture",proxy:nil)
            return try JSONDecoder().decode([String].self,from:data)
        }
        let testURL = settings.testURL
        func refreshAutoFallback() async {
            let query = [URLQueryItem(name:"url",value:testURL),URLQueryItem(name:"timeout",value:"1000")]
            _ = try? await api.data(["group",ProxyChain.sharedAutoUpstreamGroup,"delay"],query:query,timeout:3)
            _ = try? await api.data(["proxies","[A] primary","delay"],query:query,timeout:2)
            _ = try? await api.data(["proxies","[A] secondary","delay"],query:query,timeout:2)
        }

        do {
            // 1. Live rule subscription targets named chain node before built-in CN direct rules; auto-fallback picks primary.
            let initialSource = try CompositionComposer.compose(composition,profiles:[a,b],documents:[a.id:aDoc,b.id:bDoc],chains:[chain],settings:settings)
            let prepared = try await runner.prepareWithMetadata(source:initialSource,settings:settings,rules:[],ruleSubscriptions:[ruleSnapshot])
            try await runner.validate(file:prepared.file)
            try await runner.apply(yaml:prepared.yaml,settings:settings)

            let liveRules = try await api.rules()
            let ruleSetIndex = try XCTUnwrap(liveRules.firstIndex { $0.proxy == chain.groupName })
            let cnGeoIndex = try XCTUnwrap(liveRules.firstIndex { $0.payload.lowercased() == "cn" && $0.proxy == "DIRECT" })
            XCTAssertLessThan(ruleSetIndex,cnGeoIndex)

            await refreshAutoFallback()
            let proxiesBefore = try await api.proxies()
            XCTAssertEqual(proxiesBefore[ProxyChain.sharedAutoUpstreamGroup]?.now,"[A] primary")
            let bodyBefore = try await request()
            let eventsBefore = try await events()
            XCTAssertEqual(bodyBefore,"origin")
            XCTAssertEqual(eventsBefore,["primary","landing"])

            // 2. Shut down primary upstream -> auto-fallback fails over to secondary for live traffic.
            _ = try await SubscriptionTransport.fetch(URL(string:"http://127.0.0.1:\(origin)/fail-primary")!,userAgent:"fixture",proxy:nil)
            await refreshAutoFallback()
            var switched = false
            for _ in 0..<20 {
                if (try? await api.proxies()[ProxyChain.sharedAutoUpstreamGroup]?.now) == "[A] secondary" {
                    switched = true
                    break
                }
                try await Task.sleep(for:.milliseconds(50))
            }
            XCTAssertTrue(switched,"expected auto-fallback to switch from dead primary to secondary")
            let bodyAfter = try await request()
            let eventsAfter = try await events()
            XCTAssertEqual(bodyAfter,"origin")
            XCTAssertEqual(eventsAfter,["secondary","landing"])

            // 3. Landing identity mismatch (same name, changed port) -> chain becomes missing REJECT placeholder and blocks live rule-subscription traffic.
            let replacedPort = landing == 65535 ? 65534 : landing + 1
            let replacedBDoc = try ConfigComposer.parse("proxies: [{name: vps, type: http, server: 127.0.0.1, port: \(replacedPort)}]")
            let missingSource = try CompositionComposer.compose(composition,profiles:[a,b],documents:[a.id:aDoc,b.id:replacedBDoc],chains:[chain],settings:settings)
            let missingPrepared = try await runner.prepareWithMetadata(source:missingSource,settings:settings,rules:[],ruleSubscriptions:[ruleSnapshot])
            XCTAssertEqual(missingPrepared.metadata.missingChains,[chain.id.uuidString])
            try await runner.validate(file:missingPrepared.file)
            try await runner.apply(yaml:missingPrepared.yaml,settings:settings)
            _ = try await events()
            var rejected = false
            do { _ = try await request() } catch { rejected = true }
            let rejectedEvents = try await events()
            XCTAssertTrue(rejected)
            XCTAssertEqual(rejectedEvents,[])

            await runner.stop()
        } catch {
            await runner.stop()
            throw error
        }
    }

    func testRealCoreSingleProfileAutoFallbackFailoverAndCompositionRollbackMode() async throws {
        let environment = ProcessInfo.processInfo.environment
        #if arch(x86_64)
        let defaultCore = "Resources/Core/mihomo-x86_64"
        #else
        let defaultCore = "Resources/Core/mihomo-arm64"
        #endif
        let core = URL(fileURLWithPath:environment["LUMAROUTE_SINGLE_GROUP_TEST_CORE"] ?? defaultCore).standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath:core.path) else {
            throw XCTSkip("Mihomo core binary not found at \(core.path)")
        }
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let script = root.appendingPathComponent("single_failover_rollback_fixture.py")
        let python = #"""
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from pathlib import Path
        import json
        import select
        import socket
        import sys
        import threading

        root = Path(sys.argv[1])
        events = []
        lock = threading.Lock()
        primary_down = threading.Event()


        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_GET(self):
                if self.path == "/generate_204" or self.path.endswith("/generate_204"):
                    self.send_response(204)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if self.path == "/events":
                    with lock:
                        data = json.dumps(events).encode()
                        events.clear()
                elif self.path == "/fail-primary":
                    if not primary_down.is_set():
                        primary_down.set()
                        primary.shutdown()
                        primary.server_close()
                    data = b"down"
                else:
                    data = b"origin"
                self.send_response(200)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_CONNECT(self):
                if self.path in ("health.fixture:80", f"127.0.0.1:{origin.server_port}"):
                    port = origin.server_port
                    record = False
                elif self.path == "single-group.fixture:80":
                    port = origin.server_port
                    record = True
                elif self.path == f"127.0.0.1:{landing.server_port}":
                    port = landing.server_port
                    record = True
                else:
                    self.send_error(403)
                    return
                if record:
                    with lock:
                        events.append(self.server.role)
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=5) as destination:
                        self.send_response(200)
                        self.end_headers()
                        self.wfile.flush()
                        while True:
                            ready, _, _ = select.select([self.connection, destination], [], [], 5)
                            if not ready:
                                return
                            for peer in ready:
                                data = peer.recv(65536)
                                if not data:
                                    return
                                (destination if peer is self.connection else self.connection).sendall(data)
                except OSError:
                    pass


        def serve(role):
            server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            server.daemon_threads = True
            server.role = role
            threading.Thread(target=lambda: server.serve_forever(poll_interval=0.05), daemon=True).start()
            return server


        origin = serve("origin")
        landing = serve("landing")
        primary = serve("primary")
        secondary = serve("secondary")
        with socket.socket() as controller, socket.socket() as proxy:
            controller.bind(("127.0.0.1", 0))
            proxy.bind(("127.0.0.1", 0))
            info = {server.role: server.server_port for server in (origin, primary, secondary, landing)}
            info.update(controller=controller.getsockname()[1], proxy=proxy.getsockname()[1])
            (root / "ports.tmp").write_text(json.dumps(info))
        (root / "ports.tmp").rename(root / "ports")
        threading.Event().wait()
        """#
        try python.write(to:script,atomically:true,encoding:.utf8)

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        fixture.arguments = [script.path,root.path]
        defer {
            if fixture.isRunning { fixture.terminate(); fixture.waitUntilExit() }
            try? FileManager.default.removeItem(at:root)
        }
        try fixture.run()
        let portFile = root.appendingPathComponent("ports")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath:portFile.path) {
            try await Task.sleep(for:.milliseconds(10))
        }
        let ports = try JSONDecoder().decode([String:Int].self,from:Data(contentsOf:portFile))
        let origin = try XCTUnwrap(ports["origin"])
        let primary = try XCTUnwrap(ports["primary"])
        let secondary = try XCTUnwrap(ports["secondary"])
        let landing = try XCTUnwrap(ports["landing"])
        let proxyPort = try XCTUnwrap(ports["proxy"])
        let controllerPort = try XCTUnwrap(ports["controller"])

        var settings = NetworkSettings()
        settings.mixedPort = proxyPort
        settings.controllerPort = controllerPort
        settings.mode = .rule
        settings.testURL = "http://health.fixture/generate_204"
        settings.testTimeout = 1000

        let runner = CoreRunner(binary:core,home:root.appendingPathComponent("core"),secret:"single-rollback-fixture-secret")
        let api = MihomoAPI(port:controllerPort,secret:"single-rollback-fixture-secret")

        func request() async throws -> String {
            try await Task.detached {
                let call = Process(),pipe = Pipe()
                call.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
                call.arguments = ["--disable","--silent","--fail","--noproxy","","--proxy","http://127.0.0.1:\(proxyPort)",
                    "--max-time","3","http://single-group.fixture/check"]
                call.standardOutput = pipe; call.standardError = FileHandle.nullDevice
                try call.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); call.waitUntilExit()
                guard call.terminationStatus == 0 else { throw URLError(.cannotConnectToHost) }
                return String(decoding:data,as:UTF8.self)
            }.value
        }
        func events() async throws -> [String] {
            let (data,_) = try await SubscriptionTransport.fetch(URL(string:"http://127.0.0.1:\(origin)/events")!,userAgent:"fixture",proxy:nil)
            return try JSONDecoder().decode([String].self,from:data)
        }
        func liveMode() async throws -> String? {
            let data = try await api.data(["configs"])
            let object = try JSONSerialization.jsonObject(with:data) as? [String:Any]
            return object?["mode"] as? String
        }
        let testURL = settings.testURL
        func refreshSingleAutoFallback() async {
            let query = [URLQueryItem(name:"url",value:testURL),URLQueryItem(name:"timeout",value:"1000")]
            _ = try? await api.data(["group",ProxyChain.sharedAutoUpstreamGroup,"delay"],query:query,timeout:3)
            _ = try? await api.data(["proxies","primary","delay"],query:query,timeout:2)
            _ = try? await api.data(["proxies","secondary","delay"],query:query,timeout:2)
        }

        do {
            // Part A: Single-profile live .autoFallback failover (primary -> landing, then secondary -> landing).
            let singleInput = """
            proxies:
              - {name: '剩余流量: 99GB', type: http, server: 127.0.0.1, port: 1}
              - {name: primary, type: http, server: 127.0.0.1, port: \(primary)}
              - {name: secondary, type: http, server: 127.0.0.1, port: \(secondary)}
              - {name: vps, type: http, server: 127.0.0.1, port: \(landing)}
            proxy-groups:
              - {name: Airport, type: select, include-all: true}
            rules: ['MATCH,Airport']
            """
            var singleChain = ProxyChain()
            singleChain.name = "单订阅自动"
            singleChain.upstreamMode = .autoFallback
            singleChain.landing = "vps"
            let singleSource = try ProxyChainComposer.compose(source:singleInput,chains:[singleChain],settings:settings)
            let singleRule = CustomRule(type:"DOMAIN",payload:"single-group.fixture",target:singleChain.groupName)
            let singlePrepared = try await runner.prepareWithMetadata(source:singleSource,settings:settings,rules:[singleRule])
            try await runner.validate(file:singlePrepared.file)
            try await runner.apply(yaml:singlePrepared.yaml,settings:settings)

            await refreshSingleAutoFallback()
            let proxiesBefore = try await api.proxies()
            XCTAssertEqual(proxiesBefore[ProxyChain.sharedAutoUpstreamGroup]?.now,"primary")
            let bodyBefore = try await request()
            let eventsBefore = try await events()
            XCTAssertEqual(bodyBefore,"origin")
            XCTAssertEqual(eventsBefore,["primary","landing"])

            _ = try await SubscriptionTransport.fetch(URL(string:"http://127.0.0.1:\(origin)/fail-primary")!,userAgent:"fixture",proxy:nil)
            await refreshSingleAutoFallback()
            var switched = false
            for _ in 0..<20 {
                let currentProxies = try? await api.proxies()
                if currentProxies?[ProxyChain.sharedAutoUpstreamGroup]?.now == "secondary" {
                    switched = true
                    break
                }
                try await Task.sleep(for:.milliseconds(50))
            }
            XCTAssertTrue(switched,"expected single-profile auto-fallback to switch from dead primary to secondary")
            let bodyAfter = try await request()
            let eventsAfter = try await events()
            XCTAssertEqual(bodyAfter,"origin")
            XCTAssertEqual(eventsAfter,["secondary","landing"])

            // Part B: Composition cold-start honors embedded default-selected on 主代理, keeps GLOBAL hidden and locked
            // to 主代理 (so Global mode always follows 主代理), allows rule hot-reload via updateRouting, and rollback
            // preserves PATCHed live mode + store-selected: false selections.
            await runner.stop()
            let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
            var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
            let aDoc = try ConfigComposer.parse("proxies: [{name: secondary, type: http, server: 127.0.0.1, port: \(secondary)}]")
            let bDoc = try ConfigComposer.parse("proxies: [{name: vps, type: http, server: 127.0.0.1, port: \(landing)}]")
            let compSource = try CompositionComposer.compose(composition,profiles:[a,b],documents:[a.id:aDoc,b.id:bDoc],settings:settings)
            let startupSelections = [
                GroupSelection(group:SubscriptionComposition.mainGroup,kind:"Selector",node:"[B] vps"),
                GroupSelection(group:"GLOBAL",kind:"Selector",node:SubscriptionComposition.mainGroup)
            ]
            let compPrepared = try await runner.prepareWithMetadata(
                source:compSource,settings:settings,rules:[],selections:startupSelections)
            XCTAssertTrue(compPrepared.yaml.contains("store-selected: false"))
            try await runner.validate(file:compPrepared.file)
            try await runner.apply(yaml:compPrepared.yaml,settings:settings)

            // Assert BEFORE any api.select call that Mihomo started directly on embedded default-selected,
            // with GLOBAL hidden and strictly pointing at 主代理.
            let initialMode = try await liveMode()
            let initialProxies = try await api.proxies()
            XCTAssertEqual(initialMode,RouteMode.rule.rawValue)
            XCTAssertEqual(initialProxies[SubscriptionComposition.mainGroup]?.now,"[B] vps")
            XCTAssertEqual(initialProxies["GLOBAL"]?.hidden,true)
            XCTAssertEqual(initialProxies["GLOBAL"]?.now,SubscriptionComposition.mainGroup)
            XCTAssertEqual(initialProxies["GLOBAL"]?.all,[SubscriptionComposition.mainGroup])

            // Hot-reload rules right after startup with embedded default-selected: RoutingUpdatePolicy must accept it
            // while live selection on 主代理 remains intact and GLOBAL stays bound to 主代理.
            let hotRule = CustomRule(type:"DOMAIN",payload:"hot.test",target:"DIRECT")
            try await runner.updateRouting(source:compSource,settings:settings,rules:[hotRule])
            let liveRulesAfterHot = try await api.rules()
            XCTAssertTrue(liveRulesAfterHot.contains { $0.payload == "hot.test" && $0.proxy == "DIRECT" })
            let proxiesAfterHot = try await api.proxies()
            XCTAssertEqual(proxiesAfterHot[SubscriptionComposition.mainGroup]?.now,"[B] vps")
            XCTAssertEqual(proxiesAfterHot["GLOBAL"]?.now,SubscriptionComposition.mainGroup)

            try await api.patch(["mode":RouteMode.global.rawValue])

            let patchedMode = try await liveMode()
            let proxiesBeforeRollback = try await api.proxies()
            XCTAssertEqual(patchedMode,RouteMode.global.rawValue)
            XCTAssertEqual(proxiesBeforeRollback[SubscriptionComposition.mainGroup]?.now,"[B] vps")
            XCTAssertEqual(proxiesBeforeRollback["GLOBAL"]?.now,SubscriptionComposition.mainGroup)

            // 1. Hot-reload rollback (same listeners, invalid proxy type).
            let hotInvalid = """
            allow-lan: false
            bind-address: 127.0.0.1
            proxies: [{name: broken, type: unknown}]
            """
            do {
                try await runner.apply(yaml:hotInvalid,settings:settings)
                XCTFail("invalid hot-reload candidate should fail and roll back")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.rolledBack)
            }
            let modeAfterHotRollback = try await liveMode()
            let proxiesAfterHotRollback = try await api.proxies()
            XCTAssertEqual(modeAfterHotRollback,RouteMode.global.rawValue)
            XCTAssertEqual(proxiesAfterHotRollback[SubscriptionComposition.mainGroup]?.now,"[B] vps")
            XCTAssertEqual(proxiesAfterHotRollback["GLOBAL"]?.now,SubscriptionComposition.mainGroup)

            // 2. Restart rollback (listener change + invalid proxy type).
            do {
                try await runner.apply(yaml:"proxies: [{name: broken, type: unknown}]",settings:settings)
                XCTFail("invalid restart candidate should fail and roll back")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.rolledBack)
            }
            let modeAfterRestartRollback = try await liveMode()
            let proxiesAfterRestartRollback = try await api.proxies()
            XCTAssertEqual(modeAfterRestartRollback,RouteMode.global.rawValue)
            XCTAssertEqual(proxiesAfterRestartRollback[SubscriptionComposition.mainGroup]?.now,"[B] vps")
            XCTAssertEqual(proxiesAfterRestartRollback["GLOBAL"]?.now,SubscriptionComposition.mainGroup)

            await runner.stop()
        } catch {
            await runner.stop()
            throw error
        }
    }

    func testPreflightFailureReportsUnchangedWithoutTouchingRunningCore() async throws {
        func availablePort() throws -> Int {
            let fd = socket(AF_INET,SOCK_STREAM,0)
            guard fd >= 0 else { throw LumaError.message("fixture socket failed") }
            defer { close(fd) }
            var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard result == 0 else { throw LumaError.message("fixture bind failed") }
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { getsockname(fd,$0,&size) }
            }
            guard status == 0 else { throw LumaError.message("fixture getsockname failed") }
            return Int(UInt16(bigEndian:address.sin_port))
        }

        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }

        let mockCore = #"""
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from pathlib import Path
        import json
        import re
        import sys

        home = Path(sys.argv[0])
        text = Path(sys.argv[sys.argv.index('-f') + 1]).read_text()
        port = int(re.search(r'external-controller:\s*[\"\']?127\.0\.0\.1:(\d+)', text).group(1))
        put_count = 0


        def scenario():
            file = home / 'scenario'
            return file.read_text().strip() if file.exists() else ''


        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def reply(self, status, value):
                body = json.dumps(value).encode()
                self.send_response(status)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                fault = scenario()
                if self.path == '/version':
                    self.reply(200, {'version': 'fixture'})
                elif self.path == '/configs':
                    if fault == 'configs-fail':
                        self.reply(503, {'message': 'unavailable'})
                    else:
                        self.reply(200, {'mode': 'rule'})
                elif self.path == '/proxies':
                    if fault == 'proxies-fail' or (fault == 'routing-post-verify-fail' and put_count > 0):
                        self.reply(503, {'message': 'unavailable'})
                    else:
                        self.reply(200, {'proxies': {'主代理': {'name': '主代理', 'type': 'Selector', 'now': '[A] n1', 'all': ['[A] n1', '[B] n2']}}})
                elif self.path == '/providers/proxies':
                    self.reply(200, {'providers': {}})
                elif self.path == '/rules':
                    self.reply(200, {'rules': [{'type': 'MATCH', 'payload': '', 'proxy': '主代理'}] * 10})
                elif self.path == '/stats':
                    self.reply(200, {'puts': put_count})
                else:
                    self.reply(404, {})

            def do_PUT(self):
                global put_count
                put_count += 1
                length = int(self.headers.get('Content-Length', '0'))
                if length:
                    self.rfile.read(length)
                self.reply(204, {})


        class Server(HTTPServer):
            allow_reuse_address = True


        Server(('127.0.0.1', port), Handler).serve_forever()
        """#
        try mockCore.write(to:root.appendingPathComponent("__main__.py"),atomically:true,encoding:.utf8)

        let lookup = Process(),output = Pipe()
        lookup.executableURL = URL(fileURLWithPath:"/usr/bin/xcrun")
        lookup.arguments = ["--find","python3"]
        lookup.standardOutput = output
        try lookup.run(); lookup.waitUntilExit()
        guard lookup.terminationStatus == 0 else { throw LumaError.message("fixture Python unavailable") }
        let pythonPath = String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        let binary = URL(fileURLWithPath:pythonPath).resolvingSymlinksInPath()

        var settings = NetworkSettings()
        settings.controllerPort = try availablePort()
        repeat { settings.mixedPort = try availablePort() } while settings.mixedPort == settings.controllerPort

        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let compSource = try CompositionComposer.compose(
            composition,profiles:[a,b],
            documents:[
                a.id: try ConfigComposer.parse("proxies: [{name: n1, type: http, server: 127.0.0.1, port: 18081}]"),
                b.id: try ConfigComposer.parse("proxies: [{name: n2, type: http, server: 127.0.0.1, port: 18082}]")
            ],
            settings:settings)
        let runner = CoreRunner(binary:binary,home:root,secret:"unchanged-fixture-secret")
        let api = MihomoAPI(port:settings.controllerPort,secret:"unchanged-fixture-secret")
        let initialYAML = try ConfigComposer.compose(source:compSource,settings:settings,rules:[],secret:"unchanged-fixture-secret")
        let candidateYAML = try ConfigComposer.compose(
            source:compSource,settings:settings,
            rules:[CustomRule(type:"DOMAIN",payload:"never-applied.test",target:"DIRECT")],
            secret:"unchanged-fixture-secret")

        do {
            try await runner.start(yaml:initialYAML,settings:settings)
            let scenarioFile = root.appendingPathComponent("scenario")

            // 1. Live /configs preflight failure -> .unchanged, no PUT reload issued.
            try "configs-fail".write(to:scenarioFile,atomically:true,encoding:.utf8)
            do {
                try await runner.apply(yaml:candidateYAML,settings:settings)
                XCTFail("configs preflight failure must abort apply")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.unchanged)
                XCTAssertNil(error.rollback)
                XCTAssertTrue(error.localizedDescription.contains("原有配置未变更"))
            }

            // 2. Live /proxies preflight failure under store-selected: false -> .unchanged, no PUT reload issued.
            try "proxies-fail".write(to:scenarioFile,atomically:true,encoding:.utf8)
            do {
                try await runner.apply(yaml:candidateYAML,settings:settings)
                XCTFail("proxies preflight failure must abort apply")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.unchanged)
                XCTAssertNil(error.rollback)
                XCTAssertTrue(error.localizedDescription.contains("原有配置未变更"))
            }

            let statsData = try await api.data(["stats"])
            let stats = try XCTUnwrap(JSONSerialization.jsonObject(with:statsData) as? [String:Int])
            XCTAssertEqual(stats["puts"],0)
            let stillRunning = await runner.running
            XCTAssertTrue(stillRunning)
            XCTAssertEqual(try String(contentsOf:root.appendingPathComponent("active.yaml"),encoding:.utf8),initialYAML)
            await runner.stop()
        } catch {
            await runner.stop()
            throw error
        }
    }

    func testUpdateRoutingStopsLocalCoreOnStateUnknown() async throws {
        func availablePort() throws -> Int {
            let fd = socket(AF_INET,SOCK_STREAM,0)
            guard fd >= 0 else { throw LumaError.message("fixture socket failed") }
            defer { close(fd) }
            var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard result == 0 else { throw LumaError.message("fixture bind failed") }
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { getsockname(fd,$0,&size) }
            }
            guard status == 0 else { throw LumaError.message("fixture getsockname failed") }
            return Int(UInt16(bigEndian:address.sin_port))
        }

        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }

        let mockScript = #"""
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from pathlib import Path
        import json
        import re
        import sys

        home = Path(sys.argv[sys.argv.index('-d') + 1])
        text = Path(sys.argv[sys.argv.index('-f') + 1]).read_text()
        port = int(re.search(r'external-controller:\s*[\"\']?127\.0\.0\.1:(\d+)', text).group(1))
        put_count = 0


        def scenario():
            file = home / 'scenario'
            return file.read_text().strip() if file.exists() else ''


        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def reply(self, status, value):
                body = json.dumps(value).encode()
                self.send_response(status)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                fault = scenario()
                if self.path == '/version':
                    self.reply(200, {'version': 'fixture'})
                elif self.path == '/configs':
                    self.reply(200, {'mode': 'rule'})
                elif self.path == '/proxies':
                    if fault == 'routing-post-verify-fail' and put_count > 0:
                        self.reply(503, {'message': 'unavailable'})
                    else:
                        self.reply(200, {'proxies': {'主代理': {'name': '主代理', 'type': 'Selector', 'now': '[A] n1', 'all': ['[A] n1', '[B] n2']}}})
                elif self.path == '/providers/proxies':
                    self.reply(200, {'providers': {}})
                elif self.path == '/rules':
                    self.reply(200, {'rules': [{'type': 'MATCH', 'payload': '', 'proxy': '主代理'}] * 10})
                else:
                    self.reply(404, {})

            def do_PUT(self):
                global put_count
                put_count += 1
                length = int(self.headers.get('Content-Length', '0'))
                if length:
                    self.rfile.read(length)
                self.reply(204, {})


        class Server(HTTPServer):
            allow_reuse_address = True


        Server(('127.0.0.1', port), Handler).serve_forever()
        """#
        let scriptURL = root.appendingPathComponent("mock_core.py")
        try mockScript.write(to:scriptURL,atomically:true,encoding:.utf8)

        let lookup = Process(),output = Pipe()
        lookup.executableURL = URL(fileURLWithPath:"/usr/bin/xcrun")
        lookup.arguments = ["--find","python3"]
        lookup.standardOutput = output
        try lookup.run(); lookup.waitUntilExit()
        guard lookup.terminationStatus == 0 else { throw LumaError.message("fixture Python unavailable") }
        let pythonPath = String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            .trimmingCharacters(in:.whitespacesAndNewlines)

        // Native Mach-O shim accepts '-t' validation and supervises the Python mock core while matching CoreProcessLease.
        let cSource = """
        #include <signal.h>
        #include <stdlib.h>
        #include <string.h>
        #include <sys/wait.h>
        #include <unistd.h>
        static pid_t child = -1;
        static void forward(int sig) { if (child > 0) kill(child, sig); }
        int main(int argc, char **argv) {
            for (int i = 1; i < argc; i++) {
                if (strcmp(argv[i], "-t") == 0) return 0;
            }
            signal(SIGTERM, forward);
            signal(SIGINT, forward);
            child = fork();
            if (child == 0) {
                char **args = calloc((size_t)argc + 2, sizeof(char *));
                args[0] = "\(pythonPath)";
                args[1] = "\(scriptURL.path)";
                for (int i = 1; i < argc; i++) args[i + 1] = argv[i];
                execv(args[0], args);
                _exit(127);
            }
            int status = 0;
            waitpid(child, &status, 0);
            return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
        }
        """
        let cFile = root.appendingPathComponent("mock_core.c")
        let binary = root.appendingPathComponent("mock_core")
        try cSource.write(to:cFile,atomically:true,encoding:.utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath:"/usr/bin/clang")
        compiler.arguments = [cFile.path,"-o",binary.path]
        try compiler.run(); compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw LumaError.message("fixture clang failed") }

        var settings = NetworkSettings()
        settings.controllerPort = try availablePort()
        repeat { settings.mixedPort = try availablePort() } while settings.mixedPort == settings.controllerPort

        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let compSource = try CompositionComposer.compose(
            composition,profiles:[a,b],
            documents:[
                a.id: try ConfigComposer.parse("proxies: [{name: n1, type: http, server: 127.0.0.1, port: 18081}]"),
                b.id: try ConfigComposer.parse("proxies: [{name: n2, type: http, server: 127.0.0.1, port: 18082}]")
            ],
            settings:settings)
        let runner = CoreRunner(binary:binary,home:root,secret:"routing-unknown-fixture-secret")
        let api = MihomoAPI(port:settings.controllerPort,secret:"routing-unknown-fixture-secret")
        let initialYAML = try ConfigComposer.compose(source:compSource,settings:settings,rules:[],secret:"routing-unknown-fixture-secret")

        do {
            try await runner.start(yaml:initialYAML,settings:settings)
            try "routing-post-verify-fail".write(to:root.appendingPathComponent("scenario"),atomically:true,encoding:.utf8)

            do {
                try await runner.updateRouting(
                    source:compSource,settings:settings,
                    rules:[CustomRule(type:"DOMAIN",payload:"drift.test",target:"DIRECT")])
                XCTFail("updateRouting rollback failure must throw stateUnknown")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.stateUnknown)
                XCTAssertNotNil(error.rollback)
            }

            let stillRunning = await runner.running
            XCTAssertFalse(stillRunning,"unverified local core must be stopped on stateUnknown")
            var reachable = true
            do { _ = try await api.version() } catch { reachable = false }
            XCTAssertFalse(reachable,"stopped local core controller must not remain reachable")
        } catch {
            await runner.stop()
            throw error
        }
    }

    func testApplyReloadTimeoutStopsOldCoreBeforeFallbackRestart() async throws {
        func availablePort() throws -> Int {
            let fd = socket(AF_INET,SOCK_STREAM,0)
            guard fd >= 0 else { throw LumaError.message("fixture socket failed") }
            defer { close(fd) }
            var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard result == 0 else { throw LumaError.message("fixture bind failed") }
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { getsockname(fd,$0,&size) }
            }
            guard status == 0 else { throw LumaError.message("fixture getsockname failed") }
            return Int(UInt16(bigEndian:address.sin_port))
        }

        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }

        let mockCore = #"""
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from pathlib import Path
        import json
        import os
        import re
        import sys
        import time

        home = Path(sys.argv[0])
        text = Path(sys.argv[sys.argv.index('-f') + 1]).read_text()
        port = int(re.search(r'external-controller:\s*[\"\']?127\.0\.0\.1:(\d+)', text).group(1))


        def scenario():
            file = home / 'scenario'
            return file.read_text().strip() if file.exists() else ''


        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def reply(self, status, value):
                body = json.dumps(value).encode()
                self.send_response(status)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                if self.path == '/version':
                    self.reply(200, {'version': str(os.getpid())})
                elif self.path == '/configs':
                    self.reply(200, {'mode': 'rule'})
                elif self.path == '/proxies':
                    self.reply(200, {'proxies': {'主代理': {'name': '主代理', 'type': 'Selector', 'now': '[A] n1', 'all': ['[A] n1', '[B] n2']}}})
                elif self.path == '/providers/proxies':
                    self.reply(200, {'providers': {}})
                elif self.path == '/rules':
                    self.reply(200, {'rules': [{'type': 'MATCH', 'payload': '', 'proxy': '主代理'}] * 10})
                else:
                    self.reply(404, {})

            def do_PUT(self):
                length = int(self.headers.get('Content-Length', '0'))
                if length:
                    self.rfile.read(length)
                fault = scenario()
                if fault == 'reload-timeout':
                    time.sleep(3.0)
                elif fault == 'rollback-timeout':
                    (home / 'scenario').write_text('reload-timeout')
                    self.reply(500, {'message': 'candidate failed'})
                    return
                self.reply(204, {})


        class Server(HTTPServer):
            allow_reuse_address = True


        Server(('127.0.0.1', port), Handler).serve_forever()
        """#
        try mockCore.write(to:root.appendingPathComponent("__main__.py"),atomically:true,encoding:.utf8)

        let lookup = Process(),output = Pipe()
        lookup.executableURL = URL(fileURLWithPath:"/usr/bin/xcrun")
        lookup.arguments = ["--find","python3"]
        lookup.standardOutput = output
        try lookup.run(); lookup.waitUntilExit()
        guard lookup.terminationStatus == 0 else { throw LumaError.message("fixture Python unavailable") }
        let pythonPath = String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        let binary = URL(fileURLWithPath:pythonPath).resolvingSymlinksInPath()

        var settings = NetworkSettings()
        settings.controllerPort = try availablePort()
        repeat { settings.mixedPort = try availablePort() } while settings.mixedPort == settings.controllerPort

        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var composition = SubscriptionComposition(); composition.profileIDs = [a.id,b.id]
        let compSource = try CompositionComposer.compose(
            composition,profiles:[a,b],
            documents:[
                a.id: try ConfigComposer.parse("proxies: [{name: n1, type: http, server: 127.0.0.1, port: 18081}]"),
                b.id: try ConfigComposer.parse("proxies: [{name: n2, type: http, server: 127.0.0.1, port: 18082}]")
            ],
            settings:settings)
        let runner = CoreRunner(binary:binary,home:root,secret:"reload-timeout-fixture-secret",reloadTimeout:0.4)
        let api = MihomoAPI(port:settings.controllerPort,secret:"reload-timeout-fixture-secret")
        let initialYAML = try ConfigComposer.compose(source:compSource,settings:settings,rules:[],secret:"reload-timeout-fixture-secret")
        let candidateYAML = try ConfigComposer.compose(
            source:compSource,settings:settings,
            rules:[CustomRule(type:"DOMAIN",payload:"slow-candidate.test",target:"DIRECT")],
            secret:"reload-timeout-fixture-secret")

        do {
            try await runner.start(yaml:initialYAML,settings:settings)
            let originalPID = try await api.version()
            try "reload-timeout".write(to:root.appendingPathComponent("scenario"),atomically:true,encoding:.utf8)

            do {
                try await runner.apply(yaml:candidateYAML,settings:settings)
                XCTFail("timed-out PUT /configs must throw stateUnknown")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.stateUnknown)
                XCTAssertEqual((error.original as? URLError)?.code,.timedOut)
            }

            let runningAfterTimeout = await runner.running
            XCTAssertFalse(runningAfterTimeout,"timed-out reload must stop the old core before returning")
            try "".write(to:root.appendingPathComponent("scenario"),atomically:true,encoding:.utf8)

            // Outer fallback applying previous config starts a fresh process rather than racing on the old one.
            try await runner.apply(yaml:initialYAML,settings:settings)
            let restartedPID = try await api.version()
            XCTAssertNotEqual(restartedPID,originalPID)

            // Internal rollback PUT /configs timeout must also stop the old process before returning stateUnknown.
            try "rollback-timeout".write(to:root.appendingPathComponent("scenario"),atomically:true,encoding:.utf8)
            do {
                try await runner.apply(yaml:candidateYAML,settings:settings)
                XCTFail("timed-out internal rollback PUT /configs must throw stateUnknown")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.stateUnknown)
                XCTAssertEqual((error.rollback as? URLError)?.code,.timedOut)
            }
            let runningAfterRollbackTimeout = await runner.running
            XCTAssertFalse(runningAfterRollbackTimeout,"timed-out internal rollback must stop the old core before returning")
            try "".write(to:root.appendingPathComponent("scenario"),atomically:true,encoding:.utf8)
            try await runner.apply(yaml:initialYAML,settings:settings)
            let thirdPID = try await api.version()
            XCTAssertNotEqual(thirdPID,restartedPID)
            await runner.stop()
        } catch {
            await runner.stop()
            throw error
        }
    }
}
