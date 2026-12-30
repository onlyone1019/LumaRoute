import Foundation
import LumaRouteCore

/// Settings remain the user's request. This state tracks an unconfirmed or
/// missing lease separately, without changing connect-on-launch or TUN.
struct ProxyRecovery {
    var attempts = 0
    var nextAttempt = Date.distantPast
    var exhausted: Bool { attempts >= 3 }
    mutating func retryNow() { attempts = 0; nextAttempt = .distantPast }
}

extension NetworkRecoveryCoordinator {
    // A pause can arrive during an awaited helper write. Serialize it after
    // that write, before the next observation, including a late success.
    func deferPauseIfNeeded(_ app:AppStore,tun:Bool?,systemProxy:Bool?) -> Bool {
        guard app.busy || sleeping, !app.shuttingDown, app.recoveringTakeover,
              tun != true,systemProxy != true else { return false }
        var request = deferredPause ?? RuntimeCoordinator.TakeoverRequest()
        if tun == false { request.tun = false }
        if systemProxy == false { request.systemProxy = false }
        deferredPause = request
        return true
    }

    func drainPause(_ app:AppStore) -> Bool {
        guard let request = deferredPause,!app.busy,!sleeping,!app.shuttingDown else { return false }
        deferredPause = nil
        app.preferences.setNetwork(app,tun:request.tun,systemProxy:request.systemProxy,cancellingRecovery:true)
        return app.busy
    }

    func noteLeaseLoss(_ app:AppStore,unconfirmed:Bool) {
        if app.proxyRecovery == nil {
            app.proxyRecovery = ProxyRecovery()
            LocalDiagnostics.record("proxy.lease",unconfirmed ? .pending : .lost)
            app.management.event(L10n.t("proxy.recovering"),kind:.warning)
        }
        app.monitor.pendingProxyRelease = unconfirmed
    }

    // Called only after a fresh helper status and a successful controller
    // probe. The privileged helper checks listener ownership before writing.
    func restoreProxy(_ app:AppStore,now:Date) async {
        guard let retry = app.proxyRecovery,!retry.exhausted,now >= retry.nextAttempt,
              app.coreReady,app.database.settings.systemProxy,
              routeReady,!app.shuttingDown,
              app.helper.networkSetup == .ready,!app.monitor.pendingProxyRelease,
              deferredPause == nil,!Task.isCancelled else { return }
        let wasBusy = app.busy
        app.busy = true
        defer { app.busy = wasBusy }
        let attempt = retry.attempts + 1
        let cycle = sleepCycle
        LocalDiagnostics.record("proxy.recover",.retry,port:app.database.settings.mixedPort,code:attempt)
        do {
            let reply = try await app.helper.send(HelperRequest(action:"system-proxy",systemProxyEnabled:true),responseTimeout:8)
            guard reply.running,reply.exclusiveProxyActive == true else { throw LumaError.message(L10n.t("proxy.exclusive_failed")) }
            guard !app.shuttingDown, deferredPause == nil, !sleeping, cycle == sleepCycle else { return }
            proxyRestored(app)
        } catch {
            guard !app.shuttingDown, deferredPause == nil, !sleeping, cycle == sleepCycle,
                  routeReady else { return }
            let failure = ProxyRecovery(attempts:attempt,nextAttempt:max(now,Date()).addingTimeInterval(Double(attempt * 3)))
            app.proxyRecovery = failure
            LocalDiagnostics.record("proxy.recover",failure.exhausted ? .failed : .pending,code:attempt)
            let detail = Redactor.clean(error.localizedDescription)
            app.appendLog(level:failure.exhausted ? "error":"warning",source:L10n.t("log.source.network_recovery"),message:detail)
            if failure.exhausted { app.notice = detail }
        }
    }

    func proxyRestored(_ app:AppStore) {
        guard app.proxyRecovery != nil else { return }
        app.proxyRecovery = nil
        LocalDiagnostics.record("proxy.recover")
        app.management.event(L10n.t("proxy.recovered"),kind:.network)
    }
}
