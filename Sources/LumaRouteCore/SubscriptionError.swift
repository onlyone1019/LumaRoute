import Foundation

/// User-facing stages of a remote subscription import. Never include response bodies or bearer URLs.
public enum SubscriptionError: LocalizedError {
    case invalidAddress
    case invalidUserAgent
    case httpStatus(Int)
    case download(String)
    case emptyResponse
    case tooLarge
    case invalidEncoding
    case htmlResponse
    case invalidFormat(String)
    case configuration(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return L10n.t("error.subscription.invalid_address")
        case .invalidUserAgent:
            return L10n.t("error.subscription.invalid_user_agent")
        case .httpStatus(let status):
            let suggestion: String
            switch status {
            case 401,403: suggestion = L10n.t("error.subscription.http_401_403")
            case 404: suggestion = L10n.t("error.subscription.http_404")
            case 429: suggestion = L10n.t("error.subscription.http_429")
            case 500...599: suggestion = L10n.t("error.subscription.http_5xx")
            default: suggestion = L10n.t("error.subscription.http_default")
            }
            return L10n.f("error.subscription.http_status", status, suggestion)
        case .download(let reason):
            return L10n.f("error.subscription.download", reason)
        case .emptyResponse:
            return L10n.t("error.subscription.empty")
        case .tooLarge:
            return L10n.t("error.subscription.too_large")
        case .invalidEncoding:
            return L10n.t("error.subscription.invalid_encoding")
        case .htmlResponse:
            return L10n.t("error.subscription.html")
        case .invalidFormat(let reason):
            return L10n.f("error.subscription.invalid_format", Self.detail(reason))
        case .configuration(let reason):
            return L10n.f("error.subscription.configuration", Self.detail(reason))
        }
    }

    private static func detail(_ text: String) -> String { String(Redactor.clean(text).prefix(620)) }

    static func transport(_ error: Error) -> SubscriptionError {
        guard let error = error as? URLError else { return .download(L10n.t("error.subscription.transport_generic")) }
        switch error.code {
        case .timedOut: return .download(L10n.t("error.subscription.transport_timeout"))
        case .cannotFindHost, .dnsLookupFailed: return .download(L10n.t("error.subscription.transport_dns"))
        case .notConnectedToInternet, .networkConnectionLost: return .download(L10n.t("error.subscription.transport_offline"))
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return .download(L10n.t("error.subscription.transport_tls"))
        default: return .download(L10n.t("error.subscription.transport_server"))
        }
    }
}
