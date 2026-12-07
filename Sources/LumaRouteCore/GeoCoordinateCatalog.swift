import Foundation

public struct GeoCoordinate: Sendable, Equatable, Hashable {
    public let lat: Double
    public let lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}

public struct GeoLocationMatch: Sendable, Equatable {
    public let coordinate: GeoCoordinate
    public let code: String
    public let label: String

    public init(coordinate: GeoCoordinate, code: String, label: String) {
        self.coordinate = coordinate
        self.code = code
        self.label = label
    }
}

public enum GeoCoordinateCatalog {
    public static func stripChainLandingPrefix(_ rawName: String) -> String {
        let text = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("链路落地 · ") {
            let rest = text.dropFirst("链路落地 · ".count)
            if let sep = rest.range(of: " · ") {
                return String(rest[sep.upperBound...])
            }
        }
        return text
    }

    public static func stripInternalNodeDecorations(_ rawName: String) -> String {
        let text = stripChainLandingPrefix(rawName)
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            let after = text[text.index(after: close)...].trimmingCharacters(in: .whitespaces)
            // Only strip `[alias]` when the remainder still has meaningful geographic/alphabetic tokens
            // (preserving `[香港] 01` or `[HK] 01` when `after` is purely numeric/serial).
            if !after.isEmpty && after.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) || (0x1F1E6...0x1F1FF).contains($0.value) }) {
                return after
            }
        }
        return text
    }

    public static func resolveNodeLocation(name: String, serverHost: String? = nil, mmdb: MMDBCountryReader = .shared) -> GeoLocationMatch? {
        let strippedLanding = stripChainLandingPrefix(name)
        guard !strippedLanding.isEmpty, !NodeFilter.isInfoNode(strippedLanding) else { return nil }

        // If prefixed with `[tag] body`, try `body` first so Composition `[US-Sub] 🇯🇵 Tokyo` resolves
        // to Tokyo instead of `US-Sub`, then fall back to `strippedLanding` so `[香港] IEPL-01` resolves `[香港]`.
        if strippedLanding.hasPrefix("["), let close = strippedLanding.firstIndex(of: "]") {
            let body = strippedLanding[strippedLanding.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if !body.isEmpty, let bodyMatch = matchTextLocation(body) {
                return bodyMatch
            }
        }
        if let fullMatch = matchTextLocation(strippedLanding) {
            return fullMatch
        }
        if let host = serverHost, let iso = mmdb.countryCode(for: host),
           let coord = countryCoordinate(forISO: iso) {
            return GeoLocationMatch(coordinate: coord, code: iso, label: localizedCountryName(forISO: iso))
        }
        return nil
    }

    private static func matchTextLocation(_ text: String) -> GeoLocationMatch? {
        let lower = text.lowercased()
        let flagISO = extractFlagEmojiISO(from: text)

        // 1. Explicit city names (constrained by flagISO if a flag emoji is present)
        if let cityByName = matchCityInText(lower, original: text, includeIATA: false, requiredISO: flagISO) {
            return cityByName
        }
        // 2. Airport IATA codes (only matching flagISO when a flag emoji is present, preventing `🇫🇷 FRA-Paris` -> DE)
        if let cityByIATA = matchCityInText(lower, original: text, includeIATA: true, requiredISO: flagISO) {
            return cityByIATA
        }
        // 3. Flag emoji country fallback
        if let flagISO, let coord = countryCoordinate(forISO: flagISO) {
            return GeoLocationMatch(coordinate: coord, code: flagISO, label: localizedCountryName(forISO: flagISO))
        }
        // 4. Country names & bounded ISO codes
        if let iso = matchCountryISO(in: lower, original: text),
           let coord = countryCoordinate(forISO: iso) {
            return GeoLocationMatch(coordinate: coord, code: iso, label: localizedCountryName(forISO: iso))
        }
        return nil
    }

    public static func countryLocation(forISO rawISO: String) -> GeoLocationMatch? {
        let code = rawISO.uppercased()
        guard let coord = countryCoordinate(forISO: code) else { return nil }
        return GeoLocationMatch(coordinate: coord, code: code, label: localizedCountryName(forISO: code))
    }

    public static func countryCoordinate(forISO rawISO: String) -> GeoCoordinate? {
        guard let pair = isoCountryCentroids[rawISO.uppercased()] else { return nil }
        return GeoCoordinate(lat: pair.0, lon: pair.1)
    }

    public static func localizedCountryName(forISO rawISO: String) -> String {
        let upper = rawISO.uppercased()
        if upper == "HK" { return L10n.t("region.hong_kong") }
        if upper == "TW" { return L10n.t("region.taiwan") }
        return L10n.currentLocale.localizedString(forRegionCode: upper) ?? upper
    }

    private static func extractFlagEmojiISO(from text: String) -> String? {
        let base: UInt32 = 0x1F1E6
        let end: UInt32 = 0x1F1FF
        var firstLetter: UInt32?
        for scalar in text.unicodeScalars {
            if (base...end).contains(scalar.value) {
                if let prev = firstLetter {
                    let c1 = Character(UnicodeScalar(65 + (prev - base))!)
                    let c2 = Character(UnicodeScalar(65 + (scalar.value - base))!)
                    let iso = String([c1, c2])
                    if isoCountryCentroids[iso] != nil { return iso }
                    firstLetter = nil
                } else {
                    firstLetter = scalar.value
                }
            } else {
                firstLetter = nil
            }
        }
        return nil
    }

    private static func containsBoundedASCII(_ text: String, token: String) -> Bool {
        let hay = Array(text.utf8)
        let needle = Array(token.utf8)
        guard !needle.isEmpty, hay.count >= needle.count else { return false }
        let limit = hay.count - needle.count
        var i = 0
        while i <= limit {
            if hay[i..<(i + needle.count)].elementsEqual(needle) {
                let leftAlpha = i > 0 && isASCIILetter(hay[i - 1])
                let rightAlpha = (i + needle.count < hay.count) && isASCIILetter(hay[i + needle.count])
                if !leftAlpha && !rightAlpha { return true }
            }
            i += 1
        }
        return false
    }

    @inline(__always)
    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    }

    private struct CityRule {
        let code: String
        let lat: Double
        let lon: Double
        let iataTokens: [String]
        let substrings: [String]
        let cityKey: String?
    }

    static func matchCityInText(
        _ lower: String,
        original: String,
        includeIATA: Bool = true,
        requiredISO: String? = nil
    ) -> GeoLocationMatch? {
        _ = original
        for rule in cityRules {
            if let requiredISO, rule.code != requiredISO { continue }
            let hit: Bool
            if includeIATA {
                hit = rule.iataTokens.contains(where: { containsBoundedASCII(lower, token: $0) })
            } else {
                hit = rule.substrings.contains(where: { sub in
                    // Require word boundaries for pure ASCII city tokens <= 5 chars (e.g. "rome") so "Chrome" never matches.
                    if sub.utf8.count <= 5 && sub.utf8.allSatisfy({ $0 < 128 }) {
                        return containsBoundedASCII(lower, token: sub)
                    }
                    return lower.contains(sub)
                })
            }
            if hit {
                let label = rule.cityKey.map { L10n.t("connections.map.city." + $0) } ?? localizedCountryName(forISO: rule.code)
                return GeoLocationMatch(coordinate: GeoCoordinate(lat: rule.lat, lon: rule.lon), code: rule.code, label: label)
            }
        }
        return nil
    }

    private static func matchCountryISO(in lower: String, original: String) -> String? {
        for (iso, substrings, lowerTokens, upperOnlyTokens) in countryKeywordRules {
            if substrings.contains(where: { lower.contains($0) }) ||
                lowerTokens.contains(where: { containsBoundedASCII(lower, token: $0) }) ||
                upperOnlyTokens.contains(where: { containsBoundedASCII(original, token: $0) }) {
                return iso
            }
        }
        return nil
    }

    private static let cityRules: [CityRule] = [
        .init(code: "HK", lat: 22.32, lon: 114.17, iataTokens: ["hkg"], substrings: ["香港", "hong kong", "hongkong"], cityKey: "hong_kong"),
        .init(code: "TW", lat: 25.03, lon: 121.56, iataTokens: ["tpe", "tsa", "khh"], substrings: ["台北", "臺北", "高雄", "新竹", "彰化", "taipei", "kaohsiung"], cityKey: "taipei"),
        .init(code: "JP", lat: 34.69, lon: 135.50, iataTokens: ["kix", "itm"], substrings: ["大阪", "osaka"], cityKey: nil),
        .init(code: "JP", lat: 35.68, lon: 139.77, iataTokens: ["nrt", "hnd", "tyo"], substrings: ["东京", "東京", "tokyo", "shinagawa"], cityKey: "tokyo"),
        .init(code: "KR", lat: 37.57, lon: 126.98, iataTokens: ["icn", "gmp", "sel"], substrings: ["首尔", "首爾", "春川", "seoul", "chuncheon"], cityKey: "seoul"),
        .init(code: "SG", lat: 1.35, lon: 103.82, iataTokens: ["sin"], substrings: ["新加坡", "狮城", "獅城", "singapore"], cityKey: "singapore"),
        .init(code: "CN", lat: 31.23, lon: 121.47, iataTokens: ["sha", "pvg"], substrings: ["上海", "shanghai"], cityKey: "shanghai"),
        .init(code: "CN", lat: 22.54, lon: 114.06, iataTokens: ["szx"], substrings: ["深圳", "深港", "shenzhen"], cityKey: "shenzhen"),
        .init(code: "CN", lat: 23.13, lon: 113.26, iataTokens: [], substrings: ["广州", "廣州", "广港", "莞港", "guangzhou"], cityKey: "guangzhou"),
        .init(code: "CN", lat: 39.90, lon: 116.40, iataTokens: ["pek", "pkx"], substrings: ["北京", "beijing"], cityKey: "beijing"),
        .init(code: "MY", lat: 3.14, lon: 101.69, iataTokens: ["kul"], substrings: ["吉隆坡", "kuala lumpur"], cityKey: nil),
        .init(code: "TH", lat: 13.76, lon: 100.50, iataTokens: ["bkk"], substrings: ["曼谷", "bangkok"], cityKey: nil),
        .init(code: "PH", lat: 14.60, lon: 120.98, iataTokens: ["mnl"], substrings: ["马尼拉", "馬尼拉", "manila"], cityKey: nil),
        .init(code: "ID", lat: -6.21, lon: 106.85, iataTokens: ["cgk"], substrings: ["雅加达", "雅加達", "jakarta"], cityKey: nil),
        .init(code: "IN", lat: 19.08, lon: 72.88, iataTokens: ["bom", "del", "blr"], substrings: ["孟买", "孟買", "新德里", "mumbai", "bangalore"], cityKey: nil),
        .init(code: "AE", lat: 25.20, lon: 55.27, iataTokens: ["dxb"], substrings: ["迪拜", "杜拜", "dubai"], cityKey: nil),
        .init(code: "AU", lat: -33.87, lon: 151.21, iataTokens: ["syd"], substrings: ["悉尼", "雪梨", "sydney"], cityKey: "sydney"),
        .init(code: "AU", lat: -37.81, lon: 144.96, iataTokens: ["mel"], substrings: ["墨尔本", "墨爾本", "melbourne"], cityKey: nil),
        .init(code: "US", lat: 34.05, lon: -118.24, iataTokens: ["lax", "bur", "sna"], substrings: ["洛杉矶", "洛杉磯", "美西", "los angeles", "us-west", "us west", "uswest"], cityKey: "los_angeles"),
        .init(code: "US", lat: 37.34, lon: -121.89, iataTokens: ["sjc", "sfo", "oak"], substrings: ["圣何塞", "聖荷西", "硅谷", "矽谷", "旧金山", "舊金山", "san jose", "silicon valley", "san francisco", "fremont"], cityKey: "san_francisco"),
        .init(code: "US", lat: 47.61, lon: -122.33, iataTokens: ["sea", "pdx"], substrings: ["西雅图", "西雅圖", "波特兰", "seattle", "portland"], cityKey: "seattle"),
        .init(code: "US", lat: 32.78, lon: -96.80, iataTokens: ["dfw", "dal", "iah"], substrings: ["达拉斯", "達拉斯", "休斯顿", "dallas", "houston"], cityKey: "dallas"),
        .init(code: "US", lat: 41.88, lon: -87.63, iataTokens: ["ord"], substrings: ["芝加哥", "chicago"], cityKey: "chicago"),
        .init(code: "US", lat: 40.71, lon: -74.01, iataTokens: ["nyc", "jfk", "ewr", "lga"], substrings: ["纽约", "紐約", "新泽西", "美东", "美東", "new york", "newark", "secaucus", "us-east", "us east", "useast"], cityKey: "new_york"),
        .init(code: "US", lat: 39.04, lon: -77.49, iataTokens: ["iad", "dca"], substrings: ["阿什本", "华盛顿", "華盛頓", "弗吉尼亚", "ashburn", "virginia", "washington"], cityKey: nil),
        .init(code: "US", lat: 25.76, lon: -80.19, iataTokens: ["mia", "atl"], substrings: ["迈阿密", "邁阿密", "亚特兰大", "miami", "atlanta"], cityKey: nil),
        .init(code: "US", lat: 33.45, lon: -112.07, iataTokens: ["phx", "las", "slc", "den"], substrings: ["凤凰城", "鳳凰城", "丹佛", "盐湖城", "phoenix", "denver"], cityKey: nil),
        .init(code: "CA", lat: 43.65, lon: -79.38, iataTokens: ["yyz", "yul"], substrings: ["多伦多", "多倫多", "蒙特利尔", "toronto", "montreal"], cityKey: "toronto"),
        .init(code: "CA", lat: 49.28, lon: -123.12, iataTokens: ["yvr"], substrings: ["温哥华", "溫哥華", "vancouver"], cityKey: nil),
        .init(code: "BR", lat: -23.55, lon: -46.63, iataTokens: ["gru"], substrings: ["圣保罗", "聖保羅", "sao paulo", "são paulo"], cityKey: "sao_paulo"),
        .init(code: "GB", lat: 51.51, lon: -0.13, iataTokens: ["lhr", "lon", "lgw", "man"], substrings: ["伦敦", "倫敦", "曼彻斯特", "london", "manchester"], cityKey: "london"),
        .init(code: "NL", lat: 52.37, lon: 4.90, iataTokens: ["ams"], substrings: ["阿姆斯特丹", "amsterdam"], cityKey: "amsterdam"),
        .init(code: "DE", lat: 50.11, lon: 8.68, iataTokens: ["fra", "muc"], substrings: ["法兰克福", "法蘭克福", "慕尼黑", "frankfurt", "munich"], cityKey: "frankfurt"),
        .init(code: "DE", lat: 52.52, lon: 13.40, iataTokens: ["ber"], substrings: ["柏林", "berlin"], cityKey: "berlin"),
        .init(code: "FR", lat: 48.86, lon: 2.35, iataTokens: ["cdg", "par", "ory", "mrs"], substrings: ["巴黎", "马赛", "paris", "marseille"], cityKey: "paris"),
        .init(code: "CH", lat: 47.37, lon: 8.54, iataTokens: ["zrh", "gva"], substrings: ["苏黎世", "蘇黎世", "日内瓦", "zurich", "zürich", "geneva"], cityKey: "zurich"),
        .init(code: "SE", lat: 59.33, lon: 18.07, iataTokens: ["arn", "sto"], substrings: ["斯德哥尔摩", "斯德哥爾摩", "stockholm"], cityKey: nil),
        .init(code: "IE", lat: 53.35, lon: -6.26, iataTokens: ["dub"], substrings: ["都柏林", "dublin"], cityKey: nil),
        .init(code: "ES", lat: 40.42, lon: -3.70, iataTokens: ["mad", "bcn"], substrings: ["马德里", "馬德里", "巴塞罗那", "madrid", "barcelona"], cityKey: nil),
        .init(code: "IT", lat: 45.46, lon: 9.19, iataTokens: ["mxp", "mil", "fco"], substrings: ["米兰", "米蘭", "罗马", "milan", "rome"], cityKey: nil),
        .init(code: "PL", lat: 52.23, lon: 21.01, iataTokens: ["waw"], substrings: ["华沙", "華沙", "warsaw"], cityKey: nil),
        .init(code: "AT", lat: 48.21, lon: 16.37, iataTokens: ["vie"], substrings: ["维也纳", "維也納", "vienna"], cityKey: nil),
        .init(code: "FI", lat: 60.17, lon: 24.94, iataTokens: ["hel"], substrings: ["赫尔辛基", "赫爾辛基", "helsinki"], cityKey: nil),
        .init(code: "TR", lat: 41.01, lon: 28.98, iataTokens: ["ist"], substrings: ["伊斯坦布尔", "伊斯坦堡", "istanbul"], cityKey: nil),
        .init(code: "RU", lat: 55.76, lon: 37.62, iataTokens: ["svo", "dme", "mow"], substrings: ["莫斯科", "moscow"], cityKey: nil)
    ]

    private static let countryKeywordRules: [(String, [String], [String], [String])] = [
        ("HK", ["香港", "hong kong"], ["hk"], ["HK"]),
        ("MO", ["澳门", "澳門", "macau", "macao"], [], ["MO"]),
        ("TW", ["台湾", "台灣", "臺灣", "taiwan"], ["tw"], ["TW"]),
        ("JP", ["日本", "japan"], ["jp", "jpn"], ["JP"]),
        ("KR", ["韩国", "韓國", "korea"], ["kr", "kor"], ["KR"]),
        ("SG", ["新加坡", "singapore"], ["sg", "sgp"], ["SG"]),
        ("US", ["美国", "美國", "united states", "america"], ["usa"], ["US"]),
        ("CA", ["加拿大", "canada"], ["can"], ["CA", "CAN"]),
        ("GB", ["英国", "英國", "united kingdom", "britain"], ["uk", "gb", "gbr"], ["UK", "GB"]),
        ("DE", ["德国", "德國", "germany"], ["deu"], ["DE"]),
        ("FR", ["法国", "法國", "france"], [], ["FR"]),
        ("NL", ["荷兰", "荷蘭", "netherlands"], ["nl", "nld"], ["NL"]),
        ("CH", ["瑞士", "switzerland"], ["che"], ["CH"]),
        ("SE", ["瑞典", "sweden"], ["swe"], ["SE"]),
        ("FI", ["芬兰", "芬蘭", "finland"], ["fin"], ["FI"]),
        ("NO", ["挪威", "norway"], ["nor"], ["NO"]),
        ("DK", ["丹麦", "丹麥", "denmark"], ["dk", "dnk"], ["DK"]),
        ("IE", ["爱尔兰", "愛爾蘭", "ireland"], ["irl"], ["IE"]),
        ("IT", ["意大利", "義大利", "italy"], ["ita"], ["IT"]),
        ("ES", ["西班牙", "spain"], ["esp"], ["ES"]),
        ("PT", ["葡萄牙", "portugal"], ["prt"], ["PT"]),
        ("PL", ["波兰", "波蘭", "poland"], ["pol"], ["PL"]),
        ("AT", ["奥地利", "奧地利", "austria"], ["aut"], ["AT"]),
        ("BE", ["比利时", "比利時", "belgium"], ["bel"], ["BE"]),
        ("CZ", ["捷克", "czech"], ["cz", "cze"], ["CZ"]),
        ("RO", ["罗马尼亚", "羅馬尼亞", "romania"], ["rou"], ["RO"]),
        ("IS", ["冰岛", "冰島", "iceland"], ["isl"], ["IS"]),
        ("TR", ["土耳其", "turkey", "türkiye"], ["tur"], ["TR"]),
        ("RU", ["俄罗斯", "俄羅斯", "russia"], ["ru", "rus"], ["RU"]),
        ("UA", ["乌克兰", "烏克蘭", "ukraine"], ["ua", "ukr"], ["UA"]),
        ("AU", ["澳大利亚", "澳洲", "australia"], ["aus"], ["AU"]),
        ("NZ", ["新西兰", "紐西蘭", "new zealand"], ["nz", "nzl"], ["NZ"]),
        ("IN", ["印度", "india"], ["ind"], ["IN"]),
        ("MY", ["马来西亚", "馬來西亞", "malaysia"], ["mys"], ["MY"]),
        ("TH", ["泰国", "泰國", "thailand"], ["tha"], ["TH"]),
        ("PH", ["菲律宾", "菲律賓", "philippines"], ["phl"], ["PH"]),
        ("ID", ["印尼", "印度尼西亚", "indonesia"], ["idn"], ["ID"]),
        ("VN", ["越南", "vietnam"], ["vn", "vnm"], ["VN"]),
        ("AE", ["阿联酋", "阿聯酋", "emirates"], ["are"], ["AE"]),
        ("IL", ["以色列", "israel"], ["isr"], ["IL"]),
        ("ZA", ["南非", "south africa"], ["za", "zaf"], ["ZA"]),
        ("BR", ["巴西", "brazil"], ["bra"], ["BR"]),
        ("AR", ["阿根廷", "argentina"], ["arg"], ["AR"]),
        ("CL", ["智利", "chile"], ["chl"], ["CL"]),
        ("MX", ["墨西哥", "mexico"], ["mex"], ["MX"]),
        ("CN", ["中国", "中國", "china"], ["cn", "chn"], ["CN"])
    ]

    /// Complete ISO-3166-1 alpha-2 country/territory representative centroids (zero (0, 0) entries).
    private static let isoCountryCentroids: [String: (Double, Double)] = [
        "AD": (42.55, 1.60), "AE": (25.20, 55.27), "AF": (34.53, 69.17), "AG": (17.12, -61.85),
        "AI": (18.22, -63.07), "AL": (41.33, 19.82), "AM": (40.18, 44.51), "AO": (-8.84, 13.23),
        "AQ": (-75.00, 0.00), "AR": (-34.60, -58.38), "AS": (-14.27, -170.70), "AT": (48.21, 16.37),
        "AU": (-33.87, 151.21), "AW": (12.52, -70.03), "AX": (60.10, 19.93), "AZ": (40.41, 49.87),
        "BA": (43.86, 18.41), "BB": (13.10, -59.62), "BD": (23.81, 90.41), "BE": (50.85, 4.35),
        "BF": (12.37, -1.52), "BG": (42.70, 23.32), "BH": (26.22, 50.59), "BI": (-3.38, 29.36),
        "BJ": (6.37, 2.39), "BM": (32.29, -64.78), "BN": (4.90, 114.94), "BO": (-16.50, -68.15),
        "BR": (-23.55, -46.63), "BS": (25.05, -77.35), "BT": (27.47, 89.64), "BW": (-24.63, 25.92),
        "BY": (53.90, 27.57), "BZ": (17.25, -88.77), "CA": (43.65, -79.38), "CD": (-4.32, 15.31),
        "CF": (4.36, 18.56), "CG": (-4.27, 15.28), "CH": (47.37, 8.54), "CI": (5.36, -4.01),
        "CL": (-33.45, -70.67), "CM": (3.85, 11.50), "CN": (31.23, 121.47), "CO": (4.71, -74.07),
        "CR": (9.93, -84.09), "CU": (23.11, -82.37), "CV": (14.93, -23.51), "CW": (12.12, -68.89),
        "CY": (35.19, 33.38), "CZ": (50.08, 14.44), "DE": (50.11, 8.68), "DJ": (11.59, 43.15),
        "DK": (55.68, 12.57), "DM": (15.30, -61.39), "DO": (18.49, -69.93), "DZ": (36.75, 3.06),
        "EC": (-0.18, -78.47), "EE": (59.44, 24.75), "EG": (30.04, 31.24), "ER": (15.32, 38.93),
        "ES": (40.42, -3.70), "ET": (9.03, 38.74), "EU": (50.11, 8.68), "FI": (60.17, 24.94),
        "FJ": (-18.14, 178.44), "FO": (62.01, -6.77), "FR": (48.86, 2.35), "GA": (0.42, 9.47),
        "GB": (51.51, -0.13), "GD": (12.06, -61.75), "GE": (41.72, 44.83), "GF": (4.94, -52.33),
        "GG": (49.45, -2.54), "GH": (5.60, -0.19), "GI": (36.14, -5.35), "GL": (64.18, -51.72),
        "GM": (13.45, -16.58), "GN": (9.64, -13.58), "GP": (16.24, -61.53), "GQ": (3.75, 8.78),
        "GR": (37.98, 23.73), "GT": (14.63, -90.51), "GU": (13.44, 144.79), "GW": (11.86, -15.60),
        "GY": (6.80, -58.16), "HK": (22.32, 114.17), "HN": (14.07, -87.19), "HR": (45.81, 15.98),
        "HT": (18.59, -72.31), "HU": (47.50, 19.04), "ID": (-6.21, 106.85), "IE": (53.35, -6.26),
        "IL": (32.09, 34.78), "IM": (54.15, -4.48), "IN": (19.08, 72.88), "IQ": (33.31, 44.37),
        "IR": (35.69, 51.39), "IS": (64.15, -21.94), "IT": (43.77, 11.25), "JE": (49.19, -2.11),
        "JM": (18.00, -76.79), "JO": (31.95, 35.93), "JP": (35.68, 139.77), "KE": (-1.29, 36.82),
        "KG": (42.87, 74.59), "KH": (11.56, 104.92), "KR": (37.57, 126.98), "KW": (29.38, 47.98),
        "KY": (19.31, -81.25), "KZ": (43.24, 76.89), "LA": (17.97, 102.63), "LB": (33.89, 35.50),
        "LC": (14.01, -60.99), "LI": (47.14, 9.52), "LK": (6.93, 79.86), "LR": (6.30, -10.80),
        "LS": (-29.32, 27.48), "LT": (54.69, 25.28), "LU": (49.61, 6.13), "LV": (56.95, 24.11),
        "LY": (32.89, 13.19), "MA": (33.57, -7.59), "MC": (43.74, 7.42), "MD": (47.01, 28.86),
        "ME": (42.44, 19.26), "MG": (-18.88, 47.51), "MK": (42.00, 21.43), "ML": (12.64, -8.00),
        "MM": (16.84, 96.17), "MN": (47.89, 106.91), "MO": (22.20, 113.54), "MP": (15.18, 145.75),
        "MQ": (14.61, -61.07), "MR": (18.07, -15.96), "MT": (35.90, 14.51), "MU": (-20.16, 57.50),
        "MV": (4.18, 73.51), "MW": (-13.96, 33.77), "MX": (19.43, -99.13), "MY": (3.14, 101.69),
        "MZ": (-25.97, 32.57), "NA": (-22.56, 17.08), "NC": (-22.27, 166.46), "NE": (13.51, 2.13),
        "NG": (6.52, 3.38), "NI": (12.11, -86.24), "NL": (52.37, 4.90), "NO": (59.91, 10.75),
        "NP": (27.72, 85.32), "NZ": (-36.85, 174.76), "OM": (23.59, 58.38), "PA": (8.98, -79.52),
        "PE": (-12.05, -77.04), "PF": (-17.53, -149.57), "PG": (-9.44, 147.18), "PH": (14.60, 120.98),
        "PK": (24.86, 67.00), "PL": (52.23, 21.01), "PR": (18.47, -66.11), "PS": (31.90, 35.20),
        "PT": (38.72, -9.14), "PY": (-25.26, -57.58), "QA": (25.29, 51.53), "RE": (-20.88, 55.45),
        "RO": (44.43, 26.10), "RS": (44.79, 20.45), "RU": (55.76, 37.62), "RW": (-1.94, 30.06),
        "SA": (24.71, 46.68), "SC": (-4.62, 55.45), "SD": (15.50, 32.56), "SE": (59.33, 18.07),
        "SG": (1.35, 103.82), "SI": (46.06, 14.51), "SK": (48.15, 17.11), "SL": (8.47, -13.23),
        "SM": (43.94, 12.46), "SN": (14.72, -17.47), "SO": (2.05, 45.32), "SR": (5.85, -55.20),
        "SS": (4.85, 31.58), "SV": (13.69, -89.22), "SY": (33.51, 36.28), "SZ": (-26.31, 31.13),
        "TD": (12.13, 15.06), "TG": (6.13, 1.22), "TH": (13.76, 100.50), "TJ": (38.56, 68.77),
        "TL": (-8.56, 125.56), "TM": (37.96, 58.33), "TN": (36.81, 10.18), "TR": (41.01, 28.98),
        "TT": (10.65, -61.50), "TW": (25.03, 121.56), "TZ": (-6.79, 39.21), "UA": (50.45, 30.52),
        "UG": (0.35, 32.58), "UK": (51.51, -0.13), "US": (38.90, -97.00), "UY": (-34.90, -56.16),
        "UZ": (41.30, 69.24), "VA": (41.90, 12.45), "VE": (10.48, -66.90), "VG": (18.42, -64.62),
        "VI": (18.34, -64.93), "VN": (21.03, 105.85), "VU": (-17.73, 168.32), "WS": (-13.83, -171.76),
        "XK": (42.66, 21.17), "YE": (15.37, 44.19), "ZA": (-26.20, 28.05), "ZM": (-15.39, 28.32),
        "ZW": (-17.83, 31.05)
    ]
}
