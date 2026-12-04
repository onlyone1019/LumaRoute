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
        case .hongKong: return "香港"
        case .taiwan: return "台湾"
        case .japan: return "日本"
        case .singapore: return "新加坡"
        case .unitedStates: return "美国"
        case .southKorea: return "韩国"
        case .unitedKingdom: return "英国"
        case .germany: return "德国"
        case .europe: return "欧洲"
        case .canada: return "加拿大"
        case .australia: return "澳大利亚"
        }
    }

    public var pattern: String {
        switch self {
        case .hongKong:
            return #"(?i)(香港|hong\s*kong|🇭🇰|\bhk\b|\bhk\d|\bhkg\b)"#
        case .taiwan:
            return #"(?i)(台湾|台灣|台北|taiwan|taipei|🇹🇼|\btw\b|\btw\d|\btpe\b)"#
        case .japan:
            return #"(?i)(日本|东京|東京|大阪|japan|tokyo|osaka|🇯🇵|\bjp\b|\bjp\d|\bnrt\b|\bkix\b)"#
        case .singapore:
            return #"(?i)(新加坡|狮城|獅城|singapore|🇸🇬|\bsg\b|\bsg\d|\bsin\b)"#
        case .unitedStates:
            return #"(?i)(美国|美國|洛杉矶|硅谷|圣何塞|西雅图|纽约|达拉斯|芝加哥|united\s*states|america|los\s*angeles|san\s*jose|seattle|new\s*york|silicon\s*valley|🇺🇸|\bus\b|\bus\d|\busa\b|\blax\b|\bsjc\b)"#
        case .southKorea:
            return #"(?i)(韩国|韓國|首尔|首爾|korea|seoul|🇰🇷|\bkr\b|\bkr\d|\bicn\b)"#
        case .unitedKingdom:
            return #"(?i)(英国|英國|伦敦|倫敦|united\s*kingdom|britain|london|🇬🇧|\buk\b|\buk\d|\bgb\b|\blhr\b)"#
        case .germany:
            return #"(?i)(德国|德國|法兰克福|法蘭克福|germany|frankfurt|🇩🇪|\bde\b|\bde\d|\bfra\b)"#
        case .europe:
            return #"(?i)(欧洲|歐洲|法国|法國|荷兰|荷蘭|瑞士|意大利|瑞典|芬兰|爱尔兰|波兰|西班牙|europe|france|paris|netherlands|amsterdam|switzerland|zurich|italy|sweden|finland|ireland|poland|spain|🇪🇺|🇫🇷|🇳🇱|🇨🇭|🇮🇹|🇸🇪|🇫🇮|🇮🇪)"#
        case .canada:
            return #"(?i)(加拿大|温哥华|多伦多|canada|vancouver|toronto|🇨🇦|\bca\b|\bca\d)"#
        case .australia:
            return #"(?i)(澳大利亚|澳洲|悉尼|墨尔本|australia|sydney|melbourne|🇦🇺|\bau\b|\bau\d)"#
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
