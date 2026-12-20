import Foundation
import AppKit
import ServiceManagement
import Security
import LumaRouteCore

enum HelperTransportError: LocalizedError {
    case timeout
    case connection(String)
    var errorDescription: String? {
        switch self {
        case .timeout: return L10n.t("helper.error.timeout")
        case .connection(let detail): return L10n.f("helper.error.connection", detail)
        }
    }
}

@MainActor
final class HelperClient {
    struct InstallationState: Equatable {
        let status: SMAppService.Status
        let modified: Date?
        let healthOnly: Bool?
    }
    private lazy var service = SMAppService.daemon(plistName:HelperConstants.plistName)
    private var connection: NSXPCConnection?
    private var pulseTask: Task<Void,Never>?
    private var leaseSupported = false
    private var cancellingLease = false

    // Independent of store.busy and long-running configuration and GEO requests.
    private func observeLease(_ channel:NSXPCConnection) {
        pulseTask?.cancel()
        pulseTask = Task { [weak self,weak channel] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                guard let self,let channel,self.connection === channel else { return }
                guard self.leaseSupported else { continue }
                // Once cancellation starts, retries replace renewal, even while
                // ordinary UI refresh is busy or disconnected.
                let action = self.cancellingLease ? "release-proxy" : "lease-pulse"
                _ = try? await self.send(HelperRequest(action:action),responseTimeout:1)
            }
        }
    }
    private var cachedLocalRecord:LocalServiceInstallation?
    private var cachedLocalStamp:Date?
    private var cachedLocalAccepted = false
    private var cachedHelperRequirement:String?
    var installationState: InstallationState {
        let local = localInstallation
        return InstallationState(status:status,modified:cachedLocalStamp,healthOnly:local?.healthOnly)
    }
    var localInstallation:LocalServiceInstallation? {
        let stamp = (try? FileManager.default.attributesOfItem(atPath:LocalServiceInstallation.record.path))?[.modificationDate] as? Date
        guard let stamp else { cachedLocalRecord = nil; cachedLocalStamp = nil; cachedLocalAccepted = false; cachedHelperRequirement = nil; return nil }
        if cachedLocalStamp != stamp {
            cachedLocalStamp = stamp
            cachedLocalRecord = try? LocalServiceInstallation.load()
            cachedLocalAccepted = cachedLocalRecord?.acceptsCurrentApp() ?? false
            cachedHelperRequirement = try? cachedLocalRecord?.helperRequirement
            connection?.invalidate(); connection = nil
        }
        return cachedLocalRecord
    }
    let supportsPrivilegedService: Bool = {
        var code: SecStaticCode?; var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL,[],&code) == errSecSuccess,let code,
              SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&information) == errSecSuccess,
              let team = (information as? [String:Any])?[kSecCodeInfoTeamIdentifier as String] as? String else { return false }
        return !team.isEmpty
    }()
    var status: SMAppService.Status {
        if localInstallation != nil { return cachedLocalAccepted ? .enabled:.requiresApproval }
        return service.status
    }
    var label: String {
        if let local = localInstallation {
            guard cachedLocalAccepted else { return L10n.t("helper.status.needs_update") }
            return local.healthOnly ? L10n.t("helper.status.local_health_only") : L10n.t("helper.status.local_installed")
        }
        guard supportsPrivilegedService else { return L10n.t("helper.status.not_configured") }
        switch status {
        case .enabled: return L10n.t("helper.status.authorized")
        case .requiresApproval: return L10n.t("helper.status.requires_approval")
        case .notRegistered: return L10n.t("helper.status.not_installed")
        default: return L10n.t("helper.status.unavailable")
        }
    }
    var networkSetup: NetworkServiceSetup {
        if let local = localInstallation {
            return .resolve(installed:true,accepted:cachedLocalAccepted,healthOnly:local.healthOnly)
        }
        return supportsPrivilegedService && service.status == .enabled ? .ready:.install
    }
    func register(networkReady:Bool = false) async throws {
        if !supportsPrivilegedService || localInstallation != nil {
            _ = try LocalServiceInstallation.requirement(for:Bundle.main.bundleURL)
            // Retire a managed registration when the signing identity supports
            // it. Ad-hoc builds lack the removal entitlement and must use the
            // administrator installer, whose independent label avoids overlap.
            if supportsPrivilegedService { try await unregisterManagedService(allowMissing:true) }
            try await LocalServiceAuthorization.install(app:Bundle.main.bundleURL,ownerUID:getuid(),networkReady:networkReady)
            connection?.invalidate(); connection = nil
            cachedLocalStamp = nil
            _ = localInstallation
            return
        }
        try requireSupportedSigning()
        do { try service.register() }
        catch {
            // Some macOS versions report EPERM while registration is pending approval.
            guard service.status == .requiresApproval || service.status == .enabled else { throw error }
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
    func unregister() async throws {
        if localInstallation != nil {
            let installer = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/uninstall-local-service.command")
            guard NSWorkspace.shared.open(installer) else { throw LumaError.message(L10n.t("helper.error.open_uninstaller")) }
            return
        }
        _ = try? await send(HelperRequest(action:"stop"))
        connection?.invalidate(); connection = nil
        try await unregisterManagedService()
    }
    private func unregisterManagedService(allowMissing:Bool = false) async throws {
        // Keep the non-Sendable service on MainActor on older SDKs too.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
            service.unregister { error in
                if let error = error as NSError?,allowMissing,
                   // The named domain constant is only available on macOS 15;
                   // its string value also works on our macOS 14 minimum.
                   error.domain == "SMAppServiceErrorDomain",error.code == kSMErrorJobNotFound {
                    continuation.resume(); return
                }
                if let error { continuation.resume(throwing:error) }
                else { continuation.resume() }
            }
        }
    }
    func openApproval() {
        SMAppService.openSystemSettingsLoginItems()
    }
    func send(_ request: HelperRequest,responseTimeout: TimeInterval? = nil,onDispatch:(() -> Void)? = nil) async throws -> HelperResponse {
        let event:StaticString? = switch request.action {
        case "start": "xpc.start"
        case "apply-routing": "xpc.applyRouting"
        case "stop": "xpc.stop"
        case "system-proxy" where request.systemProxyEnabled == true: "xpc.proxyOn"
        case "system-proxy": "xpc.proxyOff"
        case "release-proxy": "xpc.releaseProxy"
        case "release-network": "xpc.releaseNetwork"
        case "status" where !leaseSupported: "xpc.capabilities"
        default: nil
        }
        let started = ProcessInfo.processInfo.systemUptime
        var outcome = LocalDiagnostics.Result.failed
        if let event { LocalDiagnostics.record(event,.begin) }
        defer { if let event { LocalDiagnostics.record(event,outcome,since:started) } }
        var request = request
        if request.coldStart == true && !PortReclamation.permitsAppLaunch { request.coldStart = false }
        if request.action == "release-proxy" { cancellingLease = true }
        if cancellingLease && (request.systemProxyEnabled == true || request.settings?.systemProxy == true) {
            throw LumaError.message(L10n.t("proxy.release_unconfirmed"))
        }
        try requireAvailableService()
        guard status == .enabled else { throw LumaError.message(L10n.t("helper.error.install_required")) }
        if connection == nil {
            let new = NSXPCConnection(machServiceName:localInstallation == nil ? HelperConstants.serviceID:HelperConstants.localServiceID,options:.privileged)
            new.remoteObjectInterface = NSXPCInterface(with:LumaRouteHelperProtocol.self)
            if localInstallation != nil {
                guard let requirement = cachedHelperRequirement else { throw LumaError.message(L10n.t("helper.error.invalid_signature_snapshot")) }
                new.setCodeSigningRequirement(requirement)
            }
            new.invalidationHandler = { [weak self,weak new] in
                Task { @MainActor in if self?.connection === new { self?.connection = nil } }
            }
            new.interruptionHandler = { [weak new] in new?.invalidate() }
            new.resume(); connection = new
            leaseSupported = false
            observeLease(new)
        }
        let needsLease = request.systemProxyEnabled == true || request.settings?.systemProxy == true || request.coldStart == true
        if needsLease && !leaseSupported {
            let capabilities = try await send(HelperRequest(action:"status"))
            guard capabilities.supportsProxyLease == true,leaseSupported else { throw LumaError.message(L10n.t("proxy.update_helper")) }
        }
        guard let connection else { throw LumaError.message(L10n.t("helper.error.cannot_connect")) }
        let data = try JSONEncoder().encode(request)
        let response: HelperResponse = try await withCheckedThrowingContinuation { continuation in
            let gate = TimedReplyGate(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in gate.fail(HelperTransportError.connection(error.localizedDescription)) }
            guard let proxy = proxy as? LumaRouteHelperProtocol else { gate.fail(LumaError.message(L10n.t("helper.error.interface_unavailable"))); return }
            onDispatch?()
            proxy.perform(data) { result in
                do { gate.finish(try JSONDecoder().decode(HelperResponse.self,from:result)) } catch { gate.fail(error) }
            }
            let timeout: TimeInterval = responseTimeout ?? (["start","geo-update"].contains(request.action) ? 480 : (request.action == "apply-routing" ? 120 : 45))
            gate.armTimeout(timeout) { HelperTransportError.timeout }
        }
        guard response.success else { throw LumaError.message(response.message) }
        if self.connection === connection {
            if request.action == "status" { leaseSupported = response.supportsProxyLease == true }
            if request.action == "stop" || response.confirmedProxyRelease && ["release-proxy","status"].contains(request.action) {
                cancellingLease = false
            }
        }
        if request.systemProxyEnabled == true && response.exclusiveProxyActive != true {
            throw LumaError.message(L10n.t("proxy.exclusive_failed"))
        }
        if request.settings?.systemProxy == true || request.systemProxyEnabled == true {
            let confirmation = LocalDiagnostics.proxyConfirmation(action:request.action,exclusive:response.exclusiveProxyActive)
            LocalDiagnostics.record("proxy.confirmed",confirmation)
        }
        outcome = .ok
        return response
    }
    func disconnect() { connection?.invalidate(); connection = nil }
    func requireSupportedSigning() throws {
        try requireAvailableService()
        if localInstallation?.healthOnly == true { throw LumaError.message(L10n.t("helper.error.health_only")) }
    }
    private func requireAvailableService() throws {
        if localInstallation != nil {
            guard cachedLocalAccepted else { throw LumaError.message(L10n.t("helper.error.needs_reauthorize")) }
            return
        }
        guard supportsPrivilegedService else { throw LumaError.message(L10n.t("helper.error.not_configured_detail")) }
    }
}

