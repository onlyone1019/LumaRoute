import Foundation

public enum ServiceCheck: String, CaseIterable, Identifiable, Sendable {
    case chatgpt, claude, gemini, muse
    case openai, anthropic, studio
    case netflix, disney, prime, youtube
    case spotify, tiktok
    case mainland, regional, bahamut
    public var id: Self { self }

    public enum Category: String, CaseIterable, Sendable {
        case ai, developer, video, social, asia
        public var title: String { L10n.t("check.category."+rawValue) }
    }
    public var category: Category {
        switch self {
        case .chatgpt,.claude,.gemini,.muse: .ai
        case .openai,.anthropic,.studio: .developer
        case .netflix,.disney,.prime,.youtube: .video
        case .spotify,.tiktok: .social
        case .mainland,.regional,.bahamut: .asia
        }
    }

    private var spec: (title:String, address:String, markers:[String]) {
        switch self {
        case .chatgpt: ("ChatGPT Web","chatgpt.com/",["chatgpt","openai"])
        case .claude: ("Claude","claude.ai/",["claude","anthropic"])
        case .gemini: ("Gemini","gemini.google.com/app",["gemini"])
        case .muse: ("Muse AI","muse.ai/",["muse.ai","muse ai"])
        case .openai: ("OpenAI API","api.openai.com/v1/models",[])
        case .anthropic: ("Anthropic API","api.anthropic.com/v1/models",[])
        case .studio: ("Google AI Studio","aistudio.google.com/",["google ai studio","aistudio"])
        case .netflix: ("Netflix","www.netflix.com/",["netflix"])
        case .disney: ("Disney+","www.disneyplus.com/",["disney+","disneyplus"])
        case .prime: ("Prime Video","www.primevideo.com/",["prime video","primevideo"])
        case .youtube: ("YouTube Premium","www.youtube.com/premium",["youtube premium","youtubepremium"])
        case .spotify: ("Spotify","open.spotify.com/",["spotify"])
        case .tiktok: ("TikTok","www.tiktok.com/",["tiktok"])
        case .mainland: (L10n.t("check.mainland"),"api.bilibili.com/pgc/player/web/playurl?avid=82846771&ep_id=307247&qn=0&fnval=16&module=bangumi",[])
        case .regional: (L10n.t("check.regional"),"api.bilibili.com/pgc/player/web/playurl?avid=18281381&cid=29892777&ep_id=183799&qn=0&fnval=16&module=bangumi",[])
        case .bahamut: ("Bahamut Anime","ani.gamer.com.tw/",["動畫瘋","ani.gamer.com.tw"])
        }
    }
    public var title: String { spec.title }
    var url: URL { URL(string:"https://"+spec.address)! }
    public var host: String { url.host! }

    public enum Status: String, CaseIterable, Sendable {
        case reachable, sample, restricted, authentication, challenge, limited, network, unknown, unconfirmed
        public var title: String { L10n.t("check.status."+rawValue) }
    }
    public struct Verdict: Equatable, Sendable {
        public let status: Status
        public let region: String?
        public let evidence: String
        init(_ status:Status,_ evidence:String,region:String? = nil) {
            self.status = status; self.evidence = evidence; self.region = region
        }
    }

    /// Only explicit country signals from this service count. Do not infer
    /// location from a node label, the HTML language or an unrelated IP lookup.
    public func classify(http:Int,body:String,location:String = "",challenge:Bool = false) -> Verdict {
        // Sites often ship every possible error translation in embedded scripts.
        // Only use the non-script response for displayed messages and page identity.
        let page = body.lowercased().replacingOccurrences(
            of:#"(?s)<script\b.*?(?:</script\s*>|\z)"#,with:" ",options:.regularExpression)
        let path = (URLComponents(string:location)?.path ?? "").lowercased()
        func contains(_ items:[String]) -> Bool { items.contains(where:page.contains) }
        if http == 429 { return Verdict(.limited,"rate") }
        if challenge || contains(["<title>just a moment","cf-chl-","<title>security verification",
                                  "verify you are human","<title>captcha","<title>access verification"]) ||
            path.contains("/challenge/") || path.contains("/sorry/") {
            return Verdict(.challenge,"challenge")
        }
        if http >= 500 { return Verdict(.network,"upstream") }
        if path.contains("geographic-restriction") || path.contains("/unsupported-country") ||
            path.contains("/unavailable-region") || path.contains("/unsupported-region") ||
            path.contains("/app-unavailable-in-region") || path.contains("/region-not-supported") ||
            contains(["unsupported_country_region_territory","country, region, or territory not supported",
                      "not available in your country","not available in your region","not yet available in your location",
                      "isn't available in your country","not currently available in your location",
                      "unavailable in your region","not supported in your country","地区限制","所在地區無法","所在地区无法","所在地区不可观看","所在地區不可觀看"]) {
            return Verdict(.restricted,"geo")
        }
        if http == 401 || contains(["authentication_error","missing bearer","invalid x-api-key"]) || URLComponents(string:location)?.host?.lowercased() == "accounts.google.com" || path.contains("/login") || path.contains("/signin") ||
            path.contains("/auth/") || contains(["<title>sign in","<title>log in","<title>login"]) {
            return Verdict(.authentication,"auth")
        }
        guard (200...299).contains(http) else { return Verdict(.unknown,"response") }
        if self == .mainland || self == .regional {
            guard let json = try? JSONSerialization.jsonObject(with:Data(body.utf8)) as? [String:Any],
                  let code = json["code"] as? Int else { return Verdict(.unknown,"response") }
            if code == -412 || code == -352 { return Verdict(.challenge,"challenge") }
            if code == -101 { return Verdict(.authentication,"auth") }
            if code == -10403 { return Verdict(.unknown,"denied") }
            if code == 0,let result = json["result"] as? [String:Any] ?? json["data"] as? [String:Any],
               !(result["durl"] as? [Any] ?? []).isEmpty || !((result["dash"] as? [String:Any])?["video"] as? [Any] ?? []).isEmpty {
                return Verdict(.sample,"sample")
            }
            return Verdict(.unknown,"response")
        }
        if self == .openai || self == .anthropic {
            guard let json = try? JSONSerialization.jsonObject(with:Data(body.utf8)) as? [String:Any],
                  json["data"] is [Any] else { return Verdict(.unknown,"response") }
            return Verdict(.reachable,"api")
        }
        guard contains(spec.markers),contains(["<html","<!doctype html","<title"]) else { return Verdict(.unknown,"response") }
        return Verdict(.reachable,"page",region:visitorRegion(in:body))
    }

    private func visitorRegion(in body:String) -> String? {
        // Generic region/countryCode keys also describe authors, titles and offers.
        // Accept them only inside a known visitor context.
        let codes: Set<String>
        if self == .tiktok {
            let pattern = #"(?is)<script\b[^>]*\bid\s*=\s*["']__UNIVERSAL_DATA_FOR_REHYDRATION__["'][^>]*>(.*?)</script\s*>"#
            codes = Set(captures(pattern,in:body).compactMap { text -> String? in
                guard let data = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any],
                      let scope = data["__DEFAULT_SCOPE__"] as? [String:Any],
                      let visitor = scope["webapp.app-context"] as? [String:Any] else { return nil }
                return (visitor["region"] as? String)?.uppercased()
            })
        } else {
            let field: String
            switch self {
            case .youtube: field = "GL"
            case .prime: field = "currentTerritory|customerCountryCode"
            case .spotify,.gemini,.studio: field = "userCountry"
            default: field = "detectedCountry"
            }
            let source = body.replacingOccurrences(of:"\\\"",with:"\"")
            let pattern = #""(?:\#(field))"\s*:\s*"([A-Za-z]{2})""#
            codes = Set(captures(pattern,in:source).map { $0.uppercased() })
        }
        guard codes.count == 1,let code = codes.first,code.count == 2,
              Locale.Region.isoRegions.contains(Locale.Region(code)) else { return nil }
        return code
    }

    private func captures(_ pattern:String,in body:String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern:pattern) else { return [] }
        let source = body as NSString
        return expression.matches(in:body,range:NSRange(location:0,length:source.length))
            .map { source.substring(with:$0.range(at:1)) }
    }
}

public struct ProbeResult: Sendable {
    public let verdict: ServiceCheck.Verdict
    public let http: Int?
    public let milliseconds: Int?
    public let path: [String]
    public let rule: String?
    public let date: Date
    public init(_ verdict: ServiceCheck.Verdict,http:Int? = nil,milliseconds:Int? = nil,path:[String] = [],rule:String? = nil) {
        self.verdict = verdict; self.http = http; self.milliseconds = milliseconds
        self.path = path; self.rule = rule; self.date = Date()
    }
    public static var unconfirmed: Self { Self(.init(.unconfirmed,"route")) }
    public static var throttled: Self { Self(.init(.limited,"paused")) }
}
