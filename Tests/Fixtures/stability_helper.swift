import Foundation
import ServiceManagement
import LumaRouteCore

enum HelperTransportError: Error {
    case connection
}

// No XPC connection or system network mutation is permitted in this fixture.
@MainActor final class HelperClient {
    struct InstallationState: Equatable { let status: SMAppService.Status }
    var status: SMAppService.Status = .notRegistered
    var installationState: InstallationState { .init(status:status) }
    var localInstallation: LocalServiceInstallation? { nil }
    var label: String { "isolated fixture" }
    var networkSetup: NetworkServiceSetup = .install
    var calls: [String] = []
    var requests: [HelperRequest] = []
    var startFailures = 0
    var statusFailures = 0
    var preflightFailures = 0
    private(set) var disconnectCount = 0
    var running = true
    var enforceOwnership = false
    var ownershipLost = false
    var conflictOnStop = false
    var exclusiveProxyActive = true
    var statusUnavailable = false
    var startGrantsProxy = false
    var proxyFailures = 0
    var proxyPending = false
    var onStart: (() -> Void)?
    var onProxyEnable: (() async -> Void)?
    var denyRelease = false
    var stopUnavailable = false
    func send(_ request: HelperRequest,responseTimeout: TimeInterval? = nil,onDispatch:(() -> Void)? = nil) async throws -> HelperResponse {
        if preflightFailures > 0,request.action == "start" {
            preflightFailures -= 1
            throw LumaError.message("fixture not yet ready for dispatch")
        }
        onDispatch?()
        calls.append(request.action)
        requests.append(request)
        if request.action == "status" {
            if statusFailures > 0 {
                statusFailures -= 1
                throw LumaError.message("fixture service is still restoring")
            }
            if statusUnavailable { throw HelperTransportError.connection }
        }
        if request.action == "system-proxy",let enabled = request.systemProxyEnabled {
            if enabled {
                await onProxyEnable?()
                if proxyFailures > 0 { proxyFailures -= 1; throw LumaError.message("fixture lock busy") }
            }
            exclusiveProxyActive = enabled
        }
        if request.action == "release-proxy" {
            if denyRelease { throw HelperTransportError.connection }
            exclusiveProxyActive = false
        }
        if request.action == "stop",stopUnavailable { throw LumaError.message("fixture restore unavailable") }
        if ["start","apply"].contains(request.action) {
            if request.action == "start" { onStart?() }
            if startFailures > 0 { startFailures -= 1; throw LumaError.message("fixture startup temporarily unavailable") }
            if enforceOwnership && ownershipLost {
                // The real helper restores/stops after an apply ownership
                // failure. A subsequent apply can then acquire a new journal.
                ownershipLost = false; running = false
                throw LumaError.message("fixture apply rejected due to ownership loss")
            }
            if !running,request.settings?.systemProxy == true, startGrantsProxy { exclusiveProxyActive = true }
            running = true
        }
        if request.action == "stop" { exclusiveProxyActive = false; running = false; ownershipLost = conflictOnStop }
        // Encoding the additive field also lets this test run against the old
        // contract, where the decoder ignores it and exposes the regression.
        let response: [String:Any] = ["success":true,"message":"","running":running,
            "proxyRecoveryPending":proxyPending,"serviceUID":0,"protocolVersion":1,"supportsExtendedRouting":true,"exclusiveProxyActive":exclusiveProxyActive,"networkOwnershipLost":ownershipLost]
        return try JSONDecoder().decode(HelperResponse.self,from:JSONSerialization.data(withJSONObject:response))
    }
    func requireSupportedSigning() throws {}
    func register(networkReady: Bool = false) async throws {}
    func unregister() async throws {}
    func disconnect() { disconnectCount += 1 }
    func openApproval() {}
}
