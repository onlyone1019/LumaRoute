import Foundation
import SystemConfiguration

public enum SubscriptionDownloadRoute: String, Codable, CaseIterable, Identifiable, Sendable {
    case direct, systemProxy, lumaRoute
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .direct: return L10n.t("download_route.direct")
        case .systemProxy: return L10n.t("download_route.system_proxy")
        case .lumaRoute: return L10n.t("download_route.lumaroute")
        }
    }
    public var detail: String {
        switch self {
        case .direct: return L10n.t("download_route.direct.detail")
        case .systemProxy: return L10n.t("download_route.system_proxy.detail")
        case .lumaRoute: return L10n.t("download_route.lumaroute.detail")
        }
    }
    func proxyURL(for target: URL,localProxyPort: Int?,systemProxies: [String:Any]? = nil) throws -> URL? {
        if self == .direct { return nil }
        if self == .lumaRoute {
            guard let port = localProxyPort,(1024...65535).contains(port) else { throw SubscriptionError.download(L10n.t("error.download_route.lumaroute_not_ready")) }
            return URL(string:"http://127.0.0.1:\(port)")!
        }
        let settings = systemProxies ?? SCDynamicStoreCopyProxies(nil) as? [String:Any] ?? [:]
        let protocolName = target.scheme?.lowercased() == "https" ? "HTTPS":"HTTP"
        for (key,scheme) in [(protocolName,"http"),("SOCKS","socks5h")] {
            guard settings[key+"Enable"] as? Int == 1,
                  let host = settings[key+"Proxy"] as? String,!host.isEmpty,
                  let port = settings[key+"Port"] as? Int,(1...65535).contains(port),
                  !host.contains("/"),!host.contains("@"),!host.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { continue }
            var components = URLComponents(); components.scheme = scheme
            components.host = host; components.port = port
            if let url = components.url { return url }
        }
        throw SubscriptionError.download(L10n.f("error.download_route.system_proxy_missing", protocolName))
    }
}
