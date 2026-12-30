import Foundation
import ServiceManagement
import OSLog
import LumaRouteCore

@MainActor
final class PreferenceCoordinator {
    let systemProxyLogger = Logger(subsystem:"app.lumaroute.desktop",category:"SystemProxy")

    func setMode(_ app: AppStore, _ mode: RouteMode) {
        app.perform(L10n.t("busy.switching_mode")) {
            app.serviceChecks.invalidate()
            let previous = app.database
            do {
                try await app.api.patch(["mode":mode.rawValue])
                var settings = previous.settings
                settings.mode = mode
                try await app.store.saveSettingsAsync(settings)
                app.database.settings = settings
                app.management.event(L10n.f("app.log.mode_switched",mode.label),kind:.route)
                app.appendLog(source:L10n.t("log.source.proxy"),message:L10n.f("app.log.mode_switched", mode.label))
            } catch {
                let original = error
                app.database = previous
                do {
                    try await app.api.patch(["mode":previous.settings.mode.rawValue])
                    let data = try await app.api.data(["configs"])
                    guard let config = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                          config["mode"] as? String == previous.settings.mode.rawValue else {
                        throw LumaError.message(L10n.t("recovery.selection"))
                    }
                } catch { throw await app.coordinator.unknown(app, original:original, rollback:error) }
                throw original
            }
        }
    }
    func setNetwork(_ app: AppStore, tun: Bool? = nil,systemProxy: Bool? = nil,cancellingRecovery: Bool = false) {
        if app.network.deferPauseIfNeeded(app,tun:tun,systemProxy:systemProxy) { return }
        app.perform(L10n.t("busy.updating_takeover")) {
            var settings = app.database.settings
            if let tun { settings.tun = tun }
            if let systemProxy { settings.systemProxy = systemProxy }
            let previous = app.database
            guard settings != previous.settings else { return }
            if !app.coreReady,app.recovery.reason == .terminated,tun != true,systemProxy != true {
                // The old core has exited. Don't start it just to turn a switch off.
                app.database.settings = settings
                if !settings.systemProxy && !settings.tun {
                    app.recovery.schedule(.interrupted,now:Date())
                }
                try await app.store.saveSettingsAsync(settings)
                return
            }
            if (cancellingRecovery || app.proxyRecovery != nil),!settings.systemProxy {
                // A late takeover can have succeeded even if its reply was lost.
                // Never replay the enabled state on a failed pause or save.
                app.coordinator.configurationRevision = UUID()
                app.database.settings = settings
                app.proxyRecovery = nil
                if previous.settings.systemProxy { await app.monitor.retryRelease(app) }
                if previous.settings.tun && !settings.tun {
                    do { try await app.applyConfiguration(.init(settings:settings)) }
                    catch {
                        if app.coreReady { await app.handleRuntimeInterruption(error) }
                        throw error
                    }
                }
                try await app.store.saveSettingsAsync(settings)
                if app.monitor.pendingProxyRelease { throw LumaError.message(L10n.t("proxy.release_unconfirmed")) }
                return
            }
            if (settings.tun || settings.systemProxy),app.helper.networkSetup != .ready {
                app.lifecycle.pendingTakeover = .init(tun:tun,systemProxy:systemProxy)
                try await app.authorizeService(networkReady:true)
                return
            }
            if app.coreReady && app.helperActive && settings.isSystemProxyOnlyChange(from:previous.settings) {
                try await app.saveSystemProxy(settings.systemProxy)
                return
            }
            do {
                let applied = try await app.applyConfiguration(.init(settings:settings,waitsForCommit:true))
                try await app.store.saveSettingsAsync(settings,nodeSources:applied.nodeSources)
                var next = previous
                next.settings = settings
                await app.coordinator.confirm(app,next)
            }
            catch { try await app.coordinator.rollback(app, previous:previous, cause:error); throw error }
        }
    }
    func saveSystemProxy(_ app: AppStore, _ enabled: Bool) async throws {
        app.coordinator.configurationRevision = UUID()
        let started = ProcessInfo.processInfo.systemUptime
        let previous = app.database
        let response: HelperResponse
        do { response = try await app.helper.send(HelperRequest(action:"system-proxy",systemProxyEnabled:enabled)) }
        catch let failure as HelperTransportError {
            app.helper.disconnect()
            throw await app.coordinator.unknown(app, original:failure, rollback:LumaError.message(L10n.t("helper.error.timeout")))
        }
        var settings = previous.settings
        settings.systemProxy = enabled
        app.serviceRunning = response.running
        do {
            guard response.running else { throw LumaError.message(L10n.t("app.error.helper_core_not_running")) }
            try await app.store.saveSettingsAsync(settings)
            app.database.settings = settings
            app.proxyRecovery = nil
        }
        catch {
            let original = error
            do {
                let restored = try await app.helper.send(HelperRequest(action:"system-proxy",systemProxyEnabled:previous.settings.systemProxy))
                guard restored.running else { throw LumaError.message(L10n.t("app.error.helper_core_not_running")) }
                app.serviceRunning = true
                app.database = previous
            } catch {
                app.database = previous
                throw await app.coordinator.unknown(app, original:original, rollback:error)
            }
            throw original
        }
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime-started)*1000)
        self.systemProxyLogger.info("System proxy enabled=\(enabled) completed in \(milliseconds) ms")
    }
    func select(_ app: AppStore, group: String,node: String) {
        app.perform { try await self.changeChoice(app, group:group, node:node) }
    }

    func changeChoice(_ app: AppStore, group: String, node: String?) async throws {
        app.coordinator.configurationRevision = UUID()
        app.serviceChecks.changingChoice(revision:app.coordinator.configurationRevision)
        let client = app.api
        let live = try await client.proxies()
        guard let old = GroupSelection.capture(live).first(where:{ $0.group == group }) else {
            throw LumaError.message(L10n.t("recovery.selection"))
        }
        let key: String
        let value: String?
        if app.isComposition,let profileID = app.database.activeProfileID,group == SubscriptionComposition.mainGroup {
            key = SubscriptionComposition.choiceKey(profileID,group:group)
            value = node.map { SubscriptionComposition.encodeChoice($0,identities:app.compositionNodeIDs) }
        } else { key = group; value = node }
        do {
            if let node { try await client.select(group:group,node:node) }
            else { try await client.clearFixed(group:group) }
            let updated = try await client.proxies()
            guard GroupSelection.capture(updated).contains(where: {
                $0.group == group && $0.kind == old.kind && $0.node == node
            }) else { throw LumaError.message(L10n.t("recovery.selection")) }
            try await app.store.saveChoiceAsync(group:key,node:value)
            app.coordinator.rememberSelections(updated)
            app.database.savedChoices[key] = value
            app.management.event(group+" → "+(node ?? L10n.t("nm.auto")),kind:.route)
            app.proxies = updated
            app.serviceChecks.routesChanged(updated,providers:app.monitor.cachedProviders)
        } catch {
            let original = error
            do {
                try await GroupSelection.restore([old],api:client)
                let restored = try await client.proxies()
                guard GroupSelection.capture(restored).contains(where:{
                    $0.group == old.group && $0.kind == old.kind && $0.node == old.node
                }) else { throw LumaError.message(L10n.t("recovery.selection")) }
                app.coordinator.rememberSelections(restored)
                app.proxies = restored
                app.serviceChecks.routesChanged(restored,providers:app.monitor.cachedProviders)
            } catch { throw await app.coordinator.unknown(app, original:original, rollback:error) }
            throw original
        }
    }
    func saveStrategy(_ app: AppStore, _ strategy: GroupStrategy) async throws {
        try strategy.validate()
        guard strategy.profileID == app.database.activeProfileID else { throw LumaError.message(L10n.t("app.error.sub_switched_strategy")) }
        let previous = app.database
        var next = (app.database.groupStrategies ?? []).filter { $0.profileID != strategy.profileID || $0.group != strategy.group }
        if strategy.mode != .subscription { next.append(strategy) }
        do {
            let applied = try await app.applyConfiguration(.init(strategies:next.filter { $0.profileID == strategy.profileID },waitsForCommit:true))
            if strategy.mode != .subscription { try await app.api.clearFixed(group:strategy.group) }
            let live = try await app.api.proxies()
            var proposed = previous
            proposed.groupStrategies = next
            proposed.savedChoices.removeValue(forKey:strategy.group)
            try await app.store.commitAsync(proposed,profiles:[:],nodeSources:applied.nodeSources)
            app.coordinator.rememberSelections(live)
            await app.coordinator.confirm(app,proposed)
            app.appendLog(source:L10n.t("log.source.strategy"),message:"\(strategy.group)：\(strategy.mode.label)")
        } catch {
            try await app.coordinator.rollback(app, previous:previous, cause:error)
            throw error
        }
    }
    func resumeAuto(_ app: AppStore, group: String) {
        app.perform { try await self.changeChoice(app,group:group,node:nil) }
    }
    func saveSettings(_ app: AppStore, _ settings: NetworkSettings) async throws {
        let previous = app.database
        guard settings != previous.settings else { return }
        // Permit correcting e.g. a conflicting port even after the last
        // restart failed. Validate before saving, then retry with the new ports.
        let applicationOnly = settings.isApplicationOnlyChange(from:previous.settings)
        let correctConfiguration = !applicationOnly && !app.coreReady && app.recovery.reason == .terminated
        if correctConfiguration || applicationOnly {
            if correctConfiguration {
                let candidate = try await app.runner.prepareWithMetadata(source:nil,settings:settings,rules:[])
                try await app.runner.validate(file:candidate.file)
            }
            let wasEnabled = SMAppService.mainApp.status == .enabled
            let changesLogin = settings.autoLaunch != previous.settings.autoLaunch
            do {
                if changesLogin {
                    if settings.autoLaunch && !wasEnabled { try SMAppService.mainApp.register() }
                    else if !settings.autoLaunch && wasEnabled { try await SMAppService.mainApp.unregister() }
                }
                var next = previous; next.settings = settings
                try await app.store.saveSettingsAsync(settings)
                app.database = next
                if correctConfiguration {
                    app.recovery.allowImmediateRetry()
                    app.monitor.refreshPending = true
                }
            } catch {
                if changesLogin {
                    if wasEnabled && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
                    else if !wasEnabled && SMAppService.mainApp.status == .enabled { try? await SMAppService.mainApp.unregister() }
                }
                throw error
            }
            return
        }
        if (settings.tun || settings.systemProxy),app.helper.networkSetup != .ready {
            try await app.authorizeService(networkReady:true)
            guard app.helper.networkSetup == .ready,app.coreReady else { throw LumaError.message(L10n.t("app.error.auth_incomplete")) }
        }
        if app.coreReady && app.helperActive && settings.isSystemProxyOnlyChange(from:previous.settings) {
            try await app.saveSystemProxy(settings.systemProxy)
            return
        }
        let wasEnabled = SMAppService.mainApp.status == .enabled
        do {
            let applied = try await app.applyConfiguration(.init(settings:settings,waitsForCommit:true))
            if settings.autoLaunch && !wasEnabled { try SMAppService.mainApp.register() }
            else if !settings.autoLaunch && wasEnabled { try await SMAppService.mainApp.unregister() }
            try await app.store.saveSettingsAsync(settings,nodeSources:applied.nodeSources)
            var proposed = previous
            proposed.settings = settings
            await app.coordinator.confirm(app,proposed)
        } catch {
            try await app.coordinator.rollback(app, previous:previous, cause:error)
            if wasEnabled && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
            else if !wasEnabled && SMAppService.mainApp.status == .enabled { try? await SMAppService.mainApp.unregister() }
            throw error
        }
    }
}
