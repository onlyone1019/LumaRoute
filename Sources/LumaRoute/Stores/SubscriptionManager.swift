import Foundation
import OSLog
import LumaRouteCore

@MainActor
final class SubscriptionManager {
    var subscriptionTask: Task<Void,Never>?
    var updatingProfiles: Set<UUID> = []

    func importSubscription(_ app: AppStore, name: String,link: String,userAgent: String,downloadRoute: SubscriptionDownloadRoute) async throws {
        if SOCKS5NodeLink.matches(link) {
            let node = try SOCKS5NodeLink.configuration(from:link,name:name)
            try await app.importLocalProfile(name:node.name,content:node.content)
        } else {
            try await app.importRemote(name:name,url:link,userAgent:userAgent,downloadRoute:downloadRoute)
        }
    }
    func importRemote(_ app: AppStore, name: String,url: String,userAgent: String = "",downloadRoute: SubscriptionDownloadRoute = .direct) async throws {
        let agent = try SubscriptionFetcher.normalizedUserAgent(userAgent)
        let download = try await SubscriptionFetcher.fetch(url,userAgent:agent,versionInfo:app.subscriptionVersionInfo,route:downloadRoute,localProxyPort:app.coreReady ? app.database.settings.mixedPort:nil)
        var profile = Profile(name:name.isEmpty ? URL(string:url)?.host ?? L10n.t("app.profile.default_name") : name,isRemote:true,displaySource:SubscriptionFetcher.displayURL(URL(string:url)!))
        profile.userAgent = agent
        profile.downloadRoute = downloadRoute
        profile.usage = download.usage
        profile.updateHours = max(1,download.interval ?? app.database.settings.updateIntervalHours)
        let metadata = try await app.validateRemoteSource(download.content)
        profile.nodeCount = metadata.nodeCount
        profile.lastUpdated = Date()
        try await app.commitImportedProfile(profile,content:download.content,address:url)
    }
    func importFile(_ app: AppStore, _ url: URL) async throws {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let content = try await Task.detached(priority:.userInitiated) { try String(contentsOf:url,encoding:.utf8) }.value
        try await app.importLocalProfile(name:url.deletingPathExtension().lastPathComponent,content:content)
    }
    func importLocalProfile(_ app: AppStore, name: String,content: String) async throws {
        let metadata = try await app.validateSource(content)
        var profile = Profile(name:name,isRemote:false)
        profile.nodeCount = metadata.nodeCount; profile.lastUpdated = Date()
        try await app.commitImportedProfile(profile,content:content,address:nil)
    }
    func commitImportedProfile(_ app: AppStore, _ profile: Profile,content: String,address: String?) async throws {
        let previous = app.database
        var applied = false
        do {
            var next = previous
            next.profiles.append(profile)
            if previous.activeProfileID == nil {
                next.activeProfileID = profile.id
                applied = true
                try await app.applyConfiguration(.init(source:content,profileID:profile.id,configuration:next,waitsForCommit:true))
            }
            next.settings = app.database.settings
            try await app.store.commitAsync(next,profiles:[profile.id:content],subscriptionAddresses:address.map { [profile.id:$0] } ?? [:])
            await app.coordinator.confirm(app,next)
            app.appendLog(source:profile.name,message:L10n.t("app.log.sub_imported"))
        } catch {
            if applied { try await app.coordinator.rollback(app, previous:previous, cause:error) }
            throw error
        }
    }
    @discardableResult func validateSource(_ app: AppStore, _ source: String) async throws -> ConfigurationMetadata {
        var settings = app.database.settings; settings.tun = false
        let prepared = try await app.runner.prepareWithMetadata(source:source,settings:settings,rules:[])
        try await app.runner.validate(file:prepared.file)
        return prepared.metadata
    }
    func validateRemoteSource(_ app: AppStore, _ source: String) async throws -> ConfigurationMetadata {
        do { return try await app.validateSource(source) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SubscriptionError.configuration(error.localizedDescription) }
    }
    func activate(_ app: AppStore, _ profile: Profile) async throws {
        let previous = app.database
        var next = previous; next.activeProfileID = profile.id
        do {
            let applied = try await app.applyConfiguration(.init(profileID:profile.id,configuration:next,persistNodeSources:false))
            next.settings = app.database.settings
            next.savedChoices = app.database.savedChoices
            try await app.store.commitAsync(next,profiles:[:],nodeSources:applied.nodeSources); await app.coordinator.confirm(app,next)
            if let warning = applied.warning { app.notice = warning }
            app.appendLog(source:L10n.t("log.source.subscription"),message:L10n.f("app.log.profile_enabled", profile.name))
        } catch { try await app.coordinator.rollback(app, previous:previous, cause:error); throw error }
    }
    // Only automatic downloads release the operation lock. Manual operations
    // retain their existing perform() ownership; both serialize apply + commit.
    func waitForSubscriptionCommit(_ app: AppStore) async throws {
        while app.busy || app.network.sleeping {
            try Task.checkCancellation()
            guard !app.shuttingDown else { throw CancellationError() }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        try Task.checkCancellation()
        guard !app.shuttingDown,!app.recoveringTakeover else { throw CancellationError() }
        app.busy = true
    }
    func update(_ app: AppStore, _ proposed: Profile,background: Bool = false,refreshMemberSources: Bool = false) async throws {
        guard let profile = app.database.profiles.first(where:{$0.id == proposed.id}),profile.isRemote,
              self.updatingProfiles.insert(profile.id).inserted else { return }
        defer { self.updatingProfiles.remove(profile.id) }
        var ownsLock = false
        defer { if ownsLock { app.busy = false } }
        var previous: AppDatabase?
        var previousSource: String?
        var appliedSource: String?
        var change: SubscriptionChange?
        var attemptedApply = false
        let addressKey = "subscription-\(profile.id.uuidString)"
        var fetchedAddress: String?
        do {
            guard let url = try await app.store.secrets.readAsync(addressKey) else { throw LumaError.message(L10n.t("app.error.missing_sub_url")) }
            fetchedAddress = url
            let download = try await SubscriptionFetcher.fetch(url,userAgent:profile.userAgent,versionInfo:app.subscriptionVersionInfo,route:profile.downloadRoute,localProxyPort:app.coreReady ? app.database.settings.mixedPort:nil)
            if background { try await app.waitForSubscriptionCommit(); ownsLock = true }
            if background, try await app.store.secrets.readAsync(addressKey) != url { return }
            try Task.checkCancellation()
            guard !app.shuttingDown,let index = app.database.profiles.firstIndex(where:{$0.id == profile.id}),
                  app.database.profiles[index] == profile else { return }
            // Re-read the latest database only after acquiring the lock. Settings,
            // active profile and node choices may have changed during download.
            previous = app.database
            let priorContent = try await app.store.profileContentAsync(profile.id)
            let changed = Data(download.content.utf8) != Data(priorContent.utf8)
            let includesActive = app.includesActiveProfile(profile.id)
            let compositionID = refreshMemberSources && includesActive && app.isComposition ? app.database.activeProfileID:nil
            let operationID = compositionID.map { _ in UUID() }
            defer {
                if let operationID { Task { await app.configurationLoader.discardNodeSourceBatch(operationID) } }
            }
            var nodeCount: Int?
            var application = ConfigurationApplication()
            if changed {
                nodeCount = try await app.validateRemoteSource(download.content).nodeCount
                let prefix = app.activeProfile?.composition?.aliases(profiles:app.database.profiles)[profile.id].map { "["+$0+"] " } ?? ""
                let selected = includesActive ? app.proxies.values.compactMap(\.now).filter { prefix.isEmpty || $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }:[]
                change = try await Task.detached(priority:.utility) { try SubscriptionChange.compare(old:priorContent,new:download.content,selectedNodes:selected) }.value
                try Task.checkCancellation()
                guard !app.shuttingDown else { throw CancellationError() }
            }
            if includesActive && (changed || compositionID != nil) {
                guard !background || app.coreReady else { return }
                if compositionID == nil || app.coreReady {
                    previousSource = try await app.activeSource(providerRefresh:compositionID == nil ? .cached:.stored,nodeSourceOperationID:operationID)
                }
                let source = try await app.activeSource(overrides:[profile.id:download.content],
                    providerRefresh:compositionID == nil ? .cached:.member(profile.id),nodeSourceOperationID:operationID)
                if compositionID == nil || !app.coreReady || source != previousSource {
                    attemptedApply = true
                    application = try await app.applyConfiguration(.init(source:source,nodeSourceOperationID:operationID,persistNodeSources:false))
                    appliedSource = source
                } else if let compositionID,let source {
                    let batch = try await app.configurationLoader.takeNodeSources(profileID:compositionID,source:source,operationID:operationID)
                    application.nodeSources[compositionID] = batch.changes
                    application.warning = app.nodeSourceWarning(batch.stale)
                }
            }
            var next = app.database
            next.profiles[index].usage = download.usage
            if let nodeCount { next.profiles[index].nodeCount = nodeCount }
            if let change { next.profiles[index].lastChange = change }
            next.profiles[index].lastUpdated = Date(); next.profiles[index].lastAttempt = Date(); next.profiles[index].lastError = nil
            var contents: [UUID:String] = changed ? [profile.id:download.content]:[:]
            if let activeID = next.activeProfileID,app.activeProfile?.composition != nil,let appliedSource {
                contents[activeID] = appliedSource
                if let active = next.profiles.firstIndex(where:{$0.id == activeID}) {
                    next.profiles[active].nodeCount = application.nodeCount
                }
            }
            try await app.store.commitAsync(next,profiles:contents,nodeSources:application.nodeSources)
            await app.coordinator.confirm(app,next)
            if let warning = application.warning { app.notice = warning }
            let unchanged = compositionID == nil ? L10n.t("app.log.sub_unchanged") : L10n.t("app.log.sub_unchanged_comp")
            if changed { app.management.event(L10n.t("app.log.sub_updated")+" · "+profile.name,kind:.subscription) }
            app.appendLog(source:profile.name,message:changed ? L10n.t("app.log.sub_updated") : unchanged)
        } catch {
            if let previous {
                if attemptedApply { try await app.coordinator.rollback(app, previous:previous, cause:error) }
            }
            if error is CancellationError { throw error }
            if background && !ownsLock { try await app.waitForSubscriptionCommit(); ownsLock = true }
            if background, (try? await app.store.secrets.readAsync(addressKey)) != fetchedAddress { return }
            if let index = app.database.profiles.firstIndex(where:{$0.id == profile.id}),app.database.profiles[index] == profile {
                var next = app.database
                next.profiles[index].lastAttempt = Date()
                next.profiles[index].lastError = Redactor.clean(error.localizedDescription)
                do {
                    try await app.store.saveAsync(next)
                    app.database = next
                } catch { app.appendLog(level:"warning",source:profile.name,message:Redactor.clean(error.localizedDescription)) }
            }
            app.appendLog(level:"warning",source:profile.name,message:L10n.t("app.log.sub_update_failed_kept"))
            throw error
        }
    }
    func updateAll(_ app: AppStore) async throws {
        var failed = 0
        for profile in app.database.profiles where profile.isRemote { do { try await app.update(profile) } catch { failed += 1 } }
        if app.isComposition {
            do { try await app.refreshCompositionSources(.all) } catch { failed += 1 }
        }
        if failed > 0 { throw LumaError.message(L10n.f("app.error.subs_update_failed", failed)) }
    }
    func updateDueSubscriptions(_ app: AppStore) async {
        guard !app.busy else { return }
        let due = app.database.profiles.filter {
            $0.isRemote && Date().timeIntervalSince($0.lastAttempt ?? $0.lastUpdated ?? $0.created) >= $0.updateHours*3600
        }
        guard !due.isEmpty else { return }
        for profile in due {
            if Task.isCancelled || app.shuttingDown { return }
            guard let current = app.database.profiles.first(where:{$0.id == profile.id}),current.isRemote,
                  Date().timeIntervalSince(current.lastAttempt ?? current.lastUpdated ?? current.created) >= current.updateHours*3600 else { continue }
            try? await app.update(current,background:true)
        }
    }
    func saveComposition(_ app: AppStore, _ proposed: Profile,activate: Bool,nodeSourceDraftID: UUID? = nil) async throws {
        let started = ContinuousClock.now
        guard let composition = proposed.composition else { throw LumaError.message(L10n.t("app.error.invalid_composition")) }
        try composition.validate(profiles:app.database.profiles)
        let previous = app.database
        var next = previous
        var profile = proposed
        profile.name = profile.name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !profile.name.isEmpty,profile.name.count <= 60 else { throw LumaError.message(L10n.t("app.error.invalid_comp_name")) }
        profile.isRemote = false; profile.userAgent = nil; profile.usage = nil
        profile.displaySource = L10n.f("app.profile.composed_source", composition.profileIDs.count)
        profile.lastUpdated = Date()
        profile.nodeCount = app.database.profiles.filter { composition.profileIDs.contains($0.id) }.reduce(0) { $0+$1.nodeCount }
        if let index = next.profiles.firstIndex(where:{$0.id == profile.id}) { next.profiles[index] = profile }
        else { next.profiles.append(profile) }
        if activate { next.activeProfileID = profile.id }
        let source = try await app.activeSource(profile.id,configuration:next,nodeSourceDraftID:nodeSourceDraftID)!
        let applies = next.activeProfileID == profile.id
        var attemptedApply = false
        var application = ConfigurationApplication()
        do {
            if applies {
                attemptedApply = true
                application = try await app.applyConfiguration(.init(source:source,profileID:profile.id,configuration:next,persistNodeSources:false))
                if let index = next.profiles.firstIndex(where:{$0.id == profile.id}) {
                    next.profiles[index].nodeCount = application.nodeCount
                }
            } else {
                let metadata = try await app.validateSource(source)
                if let index = next.profiles.firstIndex(where:{$0.id == profile.id}) {
                    next.profiles[index].nodeCount = metadata.nodeCount
                }
                let batch = try await app.configurationLoader.takeNodeSources(profileID:profile.id,source:source)
                application.nodeSources[profile.id] = batch.changes
                application.warning = app.nodeSourceWarning(batch.stale)
            }
            next.settings = app.database.settings
            next.savedChoices = app.database.savedChoices
            try await app.store.commitAsync(next,profiles:[profile.id:source],nodeSources:application.nodeSources); await app.coordinator.confirm(app,next)
            let elapsed = started.duration(to:.now)
            let milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            app.coordinator.routingLogger.info("Composition saved in \(milliseconds) ms")
            app.notice = application.warning ?? (applies ? L10n.t("app.notice.comp_activated") : L10n.t("app.notice.comp_saved"))
        } catch {
            if attemptedApply { try await app.coordinator.rollback(app, previous:previous, cause:error) }
            throw error
        }
    }
    func updateActiveSubscriptions(_ app: AppStore) async throws {
        guard let profile = app.activeProfile else { return }
        if let composition = profile.composition {
            var failures = 0
            for id in composition.profileIDs {
                if let member = app.database.profiles.first(where:{$0.id == id}),member.isRemote {
                    do { try await app.update(member) } catch { failures += 1 }
                }
            }
            do { try await app.refreshCompositionSources(.all) } catch { failures += 1 }
            if failures > 0 { throw LumaError.message(L10n.f("app.error.subs_update_failed_kept", failures)) }
        } else { try await app.update(profile) }
    }
    func refreshCompositionSources(_ app: AppStore, _ refresh: NodeSourceRefresh,background: Bool = false) async throws {
        guard app.isComposition,let profileID = app.database.activeProfileID else { return }
        var previous = app.database
        let revision = app.coordinator.configurationRevision
        // Background preparation may overlap with a foreground save while downloading.
        let operationID = UUID()
        let loader = app.configurationLoader
        defer { Task { await loader.discardNodeSourceBatch(operationID) } }
        let before = try await app.activeSource(configuration:previous,nodeSourceOperationID:operationID)
        guard let source = try await app.activeSource(configuration:previous,providerRefresh:refresh,nodeSourceOperationID:operationID) else { return }
        if background {
            try await app.waitForSubscriptionCommit()
        }
        defer { if background { app.busy = false } }
        guard !app.shuttingDown,app.database.activeProfileID == profileID,app.coordinator.configurationRevision == revision else { return }
        previous = app.database
        if source == before {
            let batch = try await app.configurationLoader.takeNodeSources(profileID:profileID,source:source,operationID:operationID)
            try await app.store.saveNodeSourcesAsync(profileID:profileID,changes:batch.changes)
            if let warning = app.nodeSourceWarning(batch.stale) { app.notice = warning }
            return
        }
        do {
            let applied = try await app.applyConfiguration(.init(source:source,nodeSourceOperationID:operationID,persistNodeSources:false))
            var next = app.database
            if let index = next.profiles.firstIndex(where:{$0.id == profileID}) {
                next.profiles[index].nodeCount = applied.nodeCount
            }
            try await app.store.commitAsync(next,profiles:[profileID:source],nodeSources:applied.nodeSources)
            await app.coordinator.confirm(app,next)
            if let warning = applied.warning { app.notice = warning }
        } catch {
            try await app.coordinator.rollback(app, previous:previous, cause:error)
            throw error
        }
    }

    func updateDueCompositionSources(_ app: AppStore) async {
        guard !app.busy,app.isComposition,let profileID = app.database.activeProfileID,
              await app.configurationLoader.nodeSourcesDue(profileID:profileID),
              !app.busy,app.database.activeProfileID == profileID,!app.shuttingDown else { return }
        do { try await app.refreshCompositionSources(.due,background:true) }
        catch is CancellationError {}
        catch {
            await app.configurationLoader.retryNodeSources(profileID:profileID)
            app.appendLog(level:"warning",source:L10n.t("log.source.node_source"),message:L10n.f("app.log.node_source_refresh_failed", Redactor.clean(error.localizedDescription)))
        }
    }

}
