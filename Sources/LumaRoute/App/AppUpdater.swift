import AppKit
import Sparkle
import LumaRouteCore

/// Sparkle owns download, signature validation, replacement and relaunch.
/// AppDelegate retains ownership of asynchronous network cleanup on termination.
@MainActor
final class AppUpdater: NSObject,SPUUpdaterDelegate {
    private weak var store: AppStore?
    private var updater: SPUUpdater!
    private var observation: NSKeyValueObservation?
    private var started = false
    private var foundUpdate = false

    init(store: AppStore,hostBundle: Bundle = .main,userDriver: (any SPUUserDriver)? = nil) {
        self.store = store
        super.init()
        let driver = userDriver ?? SPUStandardUserDriver(hostBundle:hostBundle,delegate:nil)
        updater = SPUUpdater(hostBundle:hostBundle,applicationBundle:hostBundle,userDriver:driver,delegate:self)
        observation = updater.observe(\.sessionInProgress,options:[.new]) { [weak self] _,change in
            let active = change.newValue ?? false
            Task { @MainActor in self?.store?.checkingAppUpdate = active }
        }
    }
    func checkForUpdates() {
        do {
            if !started {
                try updater.start()
                updater.automaticallyChecksForUpdates = false
                updater.automaticallyDownloadsUpdates = false
                updater.sendsSystemProfile = false
                started = true
            }
            updater.checkForUpdates()
        } catch { store?.appUpdateMessage = Self.message(for:error,checkingFeed:!foundUpdate) }
    }
    func updater(_ updater: SPUUpdater,mayPerform updateCheck: SPUUpdateCheck) throws {
        guard let store,store.runner != nil,!store.busy,!store.shuttingDown else {
            throw LumaError.message(L10n.t("updater.error.wait_current"))
        }
        foundUpdate = false
        store.appUpdateMessage = L10n.t("updater.status.checking")
    }
    func updater(_ updater: SPUUpdater,shouldProceedWithUpdate item: SUAppcastItem,updateCheck: SPUUpdateCheck) throws {
        guard item.signingValidationStatus == .succeeded,
              let build = Int(item.versionString),build > (store?.applicationVersion?.build ?? 0),
              item.fileURL?.scheme == "https",item.fileURL?.host == "github.com",
              item.fileURL?.path.hasPrefix("/onlyone1019/LumaRoute/releases/download/") == true,
              item.fileURL?.lastPathComponent.hasSuffix("-macos-\(AppRelease.architecture).zip") == true
        else { throw LumaError.message(L10n.t("updater.error.invalid_package")) }
    }
    func updater(_ updater: SPUUpdater,didFindValidUpdate item: SUAppcastItem) {
        foundUpdate = true
        store?.appUpdateMessage = L10n.f("updater.status.found", item.displayVersionString)
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { store?.appUpdateMessage = L10n.t("updater.status.up_to_date") }
    func userDidCancelDownload(_ updater: SPUUpdater) { store?.appUpdateMessage = L10n.t("updater.status.download_cancelled") }
    func updater(_ updater: SPUUpdater,willInstallUpdate item: SUAppcastItem) {
        // This is after validation, immediately before Sparkle requests termination.
        store?.appUpdateTargetBuild = Int(item.versionString)
        store?.appUpdateMessage = L10n.t("updater.status.installing")
    }
    func updater(_ updater: SPUUpdater,didAbortWithError error: Error) {
        store?.appUpdateTargetBuild = nil
        store?.appUpdateMessage = Self.message(for:error,checkingFeed:!foundUpdate)
    }
    func updater(_ updater: SPUUpdater,didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,error: Error?) {
        store?.checkingAppUpdate = false
        if let error {
            store?.appUpdateMessage = Self.message(for:error,checkingFeed:!foundUpdate)
        } else if store?.appUpdateMessage == L10n.t("updater.status.checking") {
            // Cancelling the check is a successful cycle completion in Sparkle:
            // didAbortWithError is not called, but the status must still settle.
            store?.appUpdateMessage = L10n.t("updater.status.check_cancelled")
        }
    }

    static func message(for error: Error,checkingFeed: Bool = true) -> String {
        if let error = error as? LumaError { return Redactor.clean(error.localizedDescription) }
        var chain: [NSError] = []
        var current = error as NSError
        // Sparkle wraps network and validation failures. Bound traversal in case
        // a third-party NSError contains a cyclic underlying error.
        for _ in 0..<8 {
            chain.append(current)
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        func has(_ code: SUError) -> Bool {
            chain.contains { $0.domain == SUSparkleErrorDomain && $0.code == Int(code.rawValue) }
        }
        if has(.noUpdateError) { return L10n.t("updater.status.up_to_date") }
        if chain.contains(where: { $0.domain == NSURLErrorDomain && $0.code == NSURLErrorCancelled }) || has(.installationCanceledError) {
            return L10n.t("updater.status.cancelled")
        }
        if chain.contains(where: { $0.domain == NSURLErrorDomain && $0.code == NSURLErrorTimedOut }) {
            return L10n.t("updater.error.timeout")
        }
        if chain.contains(where: { $0.domain == NSURLErrorDomain }) {
            return L10n.t("updater.error.unreachable")
        }
        // Sparkle 2.10 exposes an HTTP failure's status in the download error
        // description, rather than as a separate userInfo value.
        if chain.contains(where: { $0.domain == SUSparkleErrorDomain && $0.code == Int(SUError.downloadError.rawValue) && $0.localizedDescription.hasSuffix("(404)") }) {
            return checkingFeed ? L10n.t("updater.error.feed_404") : L10n.t("updater.error.package_404")
        }
        if has(.signatureError) || has(.validationError) {
            return L10n.t("updater.error.validation")
        }
        if has(.authenticationFailure) || has(.installationWriteNoPermissionError) {
            return L10n.t("updater.error.permission")
        }
        if has(.downloadError) { return L10n.t("updater.error.download") }
        if has(.appcastError) || has(.appcastParseError) { return L10n.t("updater.error.appcast") }
        return L10n.t("updater.error.generic")
    }
}
