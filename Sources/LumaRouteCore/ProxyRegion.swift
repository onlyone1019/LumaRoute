import Foundation

public enum ProxyRegion: String, CaseIterable, Identifiable, Sendable {
    case hongKong
    case taiwan
    case japan
    case singapore
    case unitedStates
    case southKorea
    case unitedKingdom
    case germany
    case europe
    case canada
    case australia

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .hongKong: return L10n.t("region.hong_kong")
        case .taiwan: return L10n.t("region.taiwan")
        case .japan: return L10n.t("region.japan")
        case .singapore: return L10n.t("region.singapore")
        case .unitedStates: return L10n.t("region.united_states")
        case .southKorea: return L10n.t("region.south_korea")
        case .unitedKingdom: return L10n.t("region.united_kingdom")
        case .germany: return L10n.t("region.germany")
        case .europe: return L10n.t("region.europe")
        case .canada: return L10n.t("region.canada")
        case .australia: return L10n.t("region.australia")
        }
    }

    public var pattern: String {
        switch self {
        case .hongKong:
            return #"(?i)(香港|hong\s*kong|🇭🇰|(?<![a-z])hk(?![a-z])|(?<![a-z])hkg(?![a-z]))"#
        case .taiwan:
            return #"(?i)(台湾|台灣|台北|taiwan|taipei|🇹🇼|(?<![a-z])tw(?![a-z])|(?<![a-z])tpe(?![a-z]))"#
        case .japan:
            return #"(?i)(日本|东京|東京|大阪|japan|tokyo|osaka|🇯🇵|(?<![a-z])jp(?![a-z])|(?<![a-z])nrt(?![a-z])|(?<![a-z])kix(?![a-z]))"#
        case .singapore:
            return #"(?i)(新加坡|狮城|獅城|singapore|🇸🇬|(?<![a-z])sg(?![a-z])|(?<![a-z])sin(?![a-z]))"#
        case .unitedStates:
            return #"(?i)(美国|美國|洛杉矶|硅谷|圣何塞|西雅图|纽约|达拉斯|芝加哥|united\s*states|america|los\s*angeles|san\s*jose|seattle|new\s*york|silicon\s*valley|🇺🇸|(?<![a-z])us(?![a-z])|(?<![a-z])usa(?![a-z])|(?<![a-z])lax(?![a-z])|(?<![a-z])sjc(?![a-z]))"#
        case .southKorea:
            return #"(?i)(韩国|韓國|首尔|首爾|korea|seoul|🇰🇷|(?<![a-z])kr(?![a-z])|(?<![a-z])icn(?![a-z]))"#
        case .unitedKingdom:
            return #"(?i)(英国|英國|伦敦|倫敦|united\s*kingdom|britain|london|🇬🇧|(?<![a-z])uk(?![a-z])|(?<![a-z])gb(?![a-z])|(?<![a-z])lhr(?![a-z]))"#
        case .germany:
            return #"(?i)(德国|德國|法兰克福|法蘭克福|germany|frankfurt|🇩🇪|(?<![a-z])de(?![a-z])|(?<![a-z])fra(?![a-z]))"#
        case .europe:
            return #"(?i)(欧洲|歐洲|法国|法國|荷兰|荷蘭|瑞士|意大利|瑞典|芬兰|爱尔兰|波兰|西班牙|europe|france|paris|netherlands|amsterdam|switzerland|zurich|italy|sweden|finland|ireland|poland|spain|🇪🇺|🇫🇷|🇳🇱|🇨🇭|🇮🇹|🇸🇪|🇫🇮|🇮🇪)"#
        case .canada:
            return #"(?i)(加拿大|温哥华|多伦多|canada|vancouver|toronto|🇨🇦|(?<![a-z])ca(?![a-z]))"#
        case .australia:
            return #"(?i)(澳大利亚|澳洲|悉尼|墨尔本|australia|sydney|melbourne|🇦🇺|(?<![a-z])au(?![a-z]))"#
        }
    }

    public func matches(_ nodeName: String) -> Bool {
        nodeName.range(of: pattern, options: .regularExpression) != nil
    }

    public static func available(in names: [String]) -> [ProxyRegion] {
        let candidates = names.filter { !NodeFilter.isInfoNode($0) }
        return allCases.filter { region in
            candidates.contains { region.matches($0) }
        }
    }

    public static func matching(filter: String) -> ProxyRegion? {
        if filter == GroupStrategy.japanFilter { return .japan }
        return allCases.first { $0.pattern == filter }
    }
}
