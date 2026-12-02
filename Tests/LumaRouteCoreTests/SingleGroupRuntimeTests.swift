import XCTest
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
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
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
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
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
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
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
        let identifiers = try ConfigComposer.parse(source)[SingleGroupComposer.manifestKey] as? [String:String]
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
        try store.commit(database,profiles:[group.id:newer],nodeSources:[group.id:try XCTUnwrap(pending.changes)])
        let fromBackup = try await loader.source(configuration:database,store:backupStore)
        XCTAssertEqual(fromBackup,source)
        let migrated = try LocalStore(root:root.appendingPathComponent("migrated"))
        let (saved,profiles) = try migrated.readBackup(backup)
        try migrated.commitBackup(saved,profiles:profiles,from:backup)
        let afterRestore = try await loader.source(configuration:saved,store:migrated)
        XCTAssertEqual(afterRestore,source)
        var rulesDatabase = database
        rulesDatabase.profiles[2].composition?.mode = .rules
        try store.commit(rulesDatabase,profiles:[group.id:source])
        XCTAssertNil(try store.nodeSourceSnapshot(profileID:group.id,key:"old-provider.json"))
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
        settings.mode = .global
        let store = try LocalStore(root:root.appendingPathComponent("store"))
        let runner = CoreRunner(binary:core,home:root.appendingPathComponent("core"),secret:"single-group-fixture-secret")
        let api = MihomoAPI(port:settings.controllerPort,secret:"single-group-fixture-secret")
        let loader = ConfigurationLoader(nodeSourceDecoder:decoder)
        let a = Profile(name:"A",isRemote:false),b = Profile(name:"B",isRemote:false)
        var group = Profile(name:"Single",isRemote:false)
        var composition = SubscriptionComposition()
        composition.mode = .singleGroup; composition.profileIDs = [a.id,b.id]; composition.baseProfileID = a.id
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
        func apply(_ yaml: String) async throws -> ConfigurationMetadata {
            let prepared = try await runner.prepareWithMetadata(source:yaml,settings:settings,rules:[],singleGroup:true)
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
            var classic = composition; classic.mode = .rules
            let classicSource = try CompositionComposer.compose(classic,profiles:[a,b],contents:[a.id:aContent,b.id:aContent])
            let classicBefore = try await runner.prepareWithMetadata(source:classicSource,settings:settings,rules:[])
            try await runner.apply(yaml:classicBefore.yaml,settings:settings)
            try await api.select(group:SingleGroupComposer.group,node:"[A] fixed")
            let draftID = UUID()
            let preview = try await loader.previewSingleGroupOutlets(profile:database.profiles[2],configuration:database,
                store:store,localProxyPort:nil,draftID:draftID)
            XCTAssertEqual(preview.count,2)
            // The server becomes unavailable between reading candidates and saving.
            try FileManager.default.removeItem(at:providerFile)
            let initial = try await source(draftID:draftID)
            let metadata = try await apply(initial)
            try await store.saveNodeSourcesAsync(profileID:group.id,changes:NodeSourceChanges(snapshots:["obsolete.json":Data("old".utf8)]))
            _ = try await commitNodeSources(loader,store,profileID:group.id,source:initial)
            XCTAssertNil(try store.nodeSourceSnapshot(profileID:group.id,key:"obsolete.json"))
            XCTAssertEqual(metadata.groupOrder,[SingleGroupComposer.group])
            XCTAssertEqual(metadata.nodeIdentities.count,2)
            XCTAssertEqual(metadata.defaultOutlet,"REJECT")
            var rejected = false
            do { _ = try await request() } catch { rejected = true }
            XCTAssertTrue(rejected)
            let ordinary = try XCTUnwrap(metadata.nodeIdentities["[A] fixed"])
            let landingID = try XCTUnwrap(metadata.nodeIdentities["[B] remote landing"])
            try await api.select(group:SingleGroupComposer.group,node:"[A] fixed")
            do {
                try await runner.apply(yaml:"proxies: [{name: broken, type: unknown}]",settings:settings)
                XCTFail("invalid reload should fail")
            } catch let error as CoreApplyError {
                XCTAssertEqual(error.recovery,.rolledBack)
            }
            let afterRollback = try await api.proxies()
            XCTAssertEqual(afterRollback[SingleGroupComposer.group]?.now,"[A] fixed")
            let directResult = try await request(),directEvents = try await events()
            XCTAssertEqual(directResult,"origin"); XCTAssertEqual(directEvents,["upstream"])
            var chain = ProxyChain(); chain.name = "Fixture"; chain.upstream = "[A] fixed"; chain.landing = "[B] remote landing"
            chain.upstreamIdentity = ordinary; chain.landingIdentity = landingID
            database.profiles[2].proxyChains = [chain]
            let chainMetadata = try await apply(try await source())
            let chainID = try XCTUnwrap(chainMetadata.nodeIdentities[chain.groupName])
            let key = SingleGroupComposer.choiceKey(group.id)
            database.savedChoices[key] = chainID
            try store.save(database)
            let reopened = try LocalStore(root:store.root).load()
            XCTAssertEqual(reopened.savedChoices[key],chainID)
            let chainSource = try await source()
            await runner.stop()
            _ = try await apply(chainSource)
            let chainResult = try await request(),chainEvents = try await events()
            XCTAssertEqual(chainResult,"origin"); XCTAssertEqual(chainEvents,["upstream","landing"])

            try await Task.sleep(for:.seconds(1.1))
            let due = await loader.nodeSourcesDue(profileID:group.id)
            XCTAssertTrue(due)
            try changeProvider("proxies:\n"+proxy("renamed",landing))
            let renamed = try await source(.due)
            let renameMetadata = try await apply(renamed)
            _ = try await commitNodeSources(loader,store,profileID:group.id,source:renamed)
            XCTAssertEqual(renameMetadata.defaultOutlet,chain.groupName)
            XCTAssertEqual(renameMetadata.nodeIdentities["[B] remote renamed"],landingID)

            try changeProvider("proxies:\n"+proxy("landing",landing))
            let unrelated = try await source(.member(a.id))
            XCTAssertEqual(unrelated,renamed)
            let refreshed = try await source(.member(b.id))
            XCTAssertNotEqual(refreshed,renamed)
            let refreshedConfig = try ConfigComposer.parse(refreshed)
            let refreshedIDs = try XCTUnwrap(refreshedConfig[SingleGroupComposer.manifestKey] as? [String:String])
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
            let removal = try await apply(removed)
            _ = try await commitNodeSources(loader,store,profileID:group.id,source:removed)
            XCTAssertEqual(removal.defaultOutlet,"REJECT")
            XCTAssertEqual(removal.missingChains,[chain.id.uuidString])
            rejected = false
            do { _ = try await request() } catch { rejected = true }
            XCTAssertTrue(rejected)

            settings.mode = .rule
            let old = try await runner.prepareWithMetadata(source:classicSource,settings:settings,rules:[])
            try await runner.apply(yaml:old.yaml,settings:settings)
            XCTAssertTrue(old.metadata.groupOrder.contains(SubscriptionComposition.automaticGroup))
            let restored = try await request()
            XCTAssertEqual(restored,"origin")
            await runner.stop()
        } catch {
            await runner.stop()
            throw error
        }
    }
}
