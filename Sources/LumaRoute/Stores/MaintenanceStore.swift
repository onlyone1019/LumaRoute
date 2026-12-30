import AppKit
import Foundation
import LumaRouteCore

extension AppStore {
    func updateCore() async throws {
        guard let release = availableCore else { throw LumaError.message(L10n.t("store.core.check_first")) }
        let artifact = try await coreUpdates.stage(release)
        try await switchCorePreservingTakeover(to: artifact)
        notice = L10n.t("store.core.updated")
    }

    func rollbackCore() async throws {
        let selection = try coreUpdates.selection()
        guard selection.canRollback else { throw LumaError.message(L10n.t("store.core.no_rollback")) }
        try await switchCorePreservingTakeover(to: selection.previous)
        notice = L10n.t("store.core.rolled_back")
    }

    private func switchCorePreservingTakeover(to artifact: CoreArtifact?) async throws {
        guard !recoveringTakeover else { throw LumaError.message(L10n.t("proxy.pause_before_switch")) }
        let hadSystemProxy = database.settings.systemProxy
        let hadTUN = database.settings.tun
        let shouldRestore = connected
        if shouldRestore {
            var paused = database.settings
            paused.systemProxy = false
            paused.tun = false
            try await applyConfiguration(.init(settings: paused))
        }
        func restoredSettings() -> NetworkSettings {
            var restored = database.settings
            restored.systemProxy = hadSystemProxy
            restored.tun = hadTUN
            return restored
        }
        do {
            try await switchCore(to: artifact)
            if shouldRestore {
                try await applyConfiguration(.init(settings: restoredSettings()))
                try await store.saveSettingsAsync(database.settings)
            }
        } catch {
            if shouldRestore, recovery.reason == nil {
                let original = error
                do {
                    try await applyConfiguration(.init(settings: restoredSettings()))
                    try await store.saveSettingsAsync(database.settings)
                } catch { throw await coordinator.unknown(self, original:original, rollback:error) }
            }
            throw error
        }
    }

    func backup(to directory: URL, password: String? = nil) async throws {
        let store = try initializedStore()
        let access = directory.startAccessingSecurityScopedResource()
        defer { if access { directory.stopAccessingSecurityScopedResource() } }
        let path: URL
        if let password { path = try await store.exportEncrypted(database,to:directory,password:password) }
        else { path = try await store.backupAsync(database, destinationDirectory: directory) }
        NSWorkspace.shared.activateFileViewerSelecting([path])
        notice = L10n.f("store.backup.saved", path.lastPathComponent)
    }

    @discardableResult
    func restoreBackup(_ url: URL, password: String? = nil) async throws -> [String] {
        let store = try initializedStore()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try await store.withBackupDirectory(url,password:password) { directory in
            try await restoreSnapshot(directory,store:store)
        }
    }

    private func restoreSnapshot(_ url: URL,store: LocalStore) async throws -> [String] {
        let storage = store
        let (restored,contents,sourceStore) = try await Task.detached {
            let (database,contents) = try storage.readBackup(url)
            return (database,contents,try LocalStore(root:url,readOnly:true))
        }.value
        try Task.checkCancellation()
        let source = try await activeSource(configuration: restored, overrides: contents, sourceStore: sourceStore)
        let strategies = (restored.groupStrategies ?? []).filter { $0.profileID == restored.activeProfileID }
        let profile = restored.profiles.first { $0.id == restored.activeProfileID }
        let snapshots = try await store.ruleSubscriptionSnapshotsAsync(restored, profileID: restored.activeProfileID, from: url)
        let rules = profile?.composition?.customRules ?? restored.customRules
        let (_, file) = try await runner.prepare(source: source, settings: restored.settings, rules: rules, strategies: strategies, ruleSubscriptions: snapshots)
        try await runner.validate(file: file)
        let previous = database
        _ = try await store.backupAsync(previous, automatic: true, preserving: url)
        do {
            let applied = try await applyConfiguration(.init(settings: restored.settings, source: source, strategies: strategies, profileID: restored.activeProfileID, ruleSubscriptions: snapshots, configuration: restored, persistNodeSources: false, preserveLiveSelection: false, includeSessionRoutes:false))
            try await store.commitBackupAsync(restored, profiles: contents, from: url, nodeSources: applied.nodeSources)
            management.overrides = []
            lifecycle.cancelApproval(self)
            await coordinator.confirm(self,restored)
            var missingLinks: [String] = []
            for item in restored.profiles where item.isRemote {
                let saved = try? await store.secrets.readAsync("subscription-\(item.id.uuidString)")
                if saved?.isEmpty != false { missingLinks.append(item.name) }
            }
            notice = applied.warning ?? L10n.t("store.backup.restored")
            appendLog(source: L10n.t("log.source.backup"), message: L10n.t("store.backup.restored"))
            return missingLinks
        } catch {
            try await self.coordinator.rollback(self, previous:previous, cause:error)
            throw error
        }
    }
}
