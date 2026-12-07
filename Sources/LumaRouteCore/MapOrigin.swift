import Foundation

public enum MapOriginRegion: String, CaseIterable, Sendable {
    case asiaPacific
    case americas
    case europeMiddleEast

    public var labelKey: String {
        switch self {
        case .asiaPacific: return "connections.map.origin.region.apac"
        case .americas: return "connections.map.origin.region.americas"
        case .europeMiddleEast: return "connections.map.origin.region.emea"
        }
    }
}

public struct MapOriginCity: Identifiable, Sendable, Equatable {
    public let id: String
    public let region: MapOriginRegion
    public let coordinate: GeoCoordinate
    public var label: String { L10n.t("connections.map.city." + id) }

    public init(id: String, region: MapOriginRegion, coordinate: GeoCoordinate) {
        self.id = id
        self.region = region
        self.coordinate = coordinate
    }
}

public enum MapOriginMode: Equatable, Hashable, Sendable {
    case automatic
    case hidden
    case city(String)

    public static let preferenceKey = "LumaRouteMapOriginMode"

    public var rawStorageValue: String {
        switch self {
        case .automatic: return "auto"
        case .hidden: return "hidden"
        case .city(let id): return "city:" + id
        }
    }

    public init(rawStorageValue: String) {
        if rawStorageValue == "hidden" {
            self = .hidden
        } else if rawStorageValue.hasPrefix("city:") {
            let id = String(rawStorageValue.dropFirst("city:".count))
            if GeoCoordinateCatalog.presetCities.contains(where: { $0.id == id }) {
                self = .city(id)
            } else {
                self = .automatic
            }
        } else {
            self = .automatic
        }
    }

    public static func currentPreference(defaults: UserDefaults = .standard) -> MapOriginMode {
        guard let raw = defaults.string(forKey: preferenceKey) else { return .automatic }
        return MapOriginMode(rawStorageValue: raw)
    }

    public static func setPreference(_ mode: MapOriginMode, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawStorageValue, forKey: preferenceKey)
    }
}

extension GeoCoordinateCatalog {
    public static let presetCities: [MapOriginCity] = [
        // Asia-Pacific
        MapOriginCity(id: "shanghai", region: .asiaPacific, coordinate: GeoCoordinate(lat: 31.23, lon: 121.47)),
        MapOriginCity(id: "beijing", region: .asiaPacific, coordinate: GeoCoordinate(lat: 39.90, lon: 116.40)),
        MapOriginCity(id: "shenzhen", region: .asiaPacific, coordinate: GeoCoordinate(lat: 22.54, lon: 114.06)),
        MapOriginCity(id: "guangzhou", region: .asiaPacific, coordinate: GeoCoordinate(lat: 23.13, lon: 113.26)),
        MapOriginCity(id: "hong_kong", region: .asiaPacific, coordinate: GeoCoordinate(lat: 22.32, lon: 114.17)),
        MapOriginCity(id: "taipei", region: .asiaPacific, coordinate: GeoCoordinate(lat: 25.03, lon: 121.56)),
        MapOriginCity(id: "tokyo", region: .asiaPacific, coordinate: GeoCoordinate(lat: 35.68, lon: 139.77)),
        MapOriginCity(id: "seoul", region: .asiaPacific, coordinate: GeoCoordinate(lat: 37.57, lon: 126.98)),
        MapOriginCity(id: "singapore", region: .asiaPacific, coordinate: GeoCoordinate(lat: 1.35, lon: 103.82)),
        MapOriginCity(id: "sydney", region: .asiaPacific, coordinate: GeoCoordinate(lat: -33.87, lon: 151.21)),
        // Americas
        MapOriginCity(id: "san_francisco", region: .americas, coordinate: GeoCoordinate(lat: 37.77, lon: -122.42)),
        MapOriginCity(id: "los_angeles", region: .americas, coordinate: GeoCoordinate(lat: 34.05, lon: -118.24)),
        MapOriginCity(id: "seattle", region: .americas, coordinate: GeoCoordinate(lat: 47.61, lon: -122.33)),
        MapOriginCity(id: "dallas", region: .americas, coordinate: GeoCoordinate(lat: 32.78, lon: -96.80)),
        MapOriginCity(id: "chicago", region: .americas, coordinate: GeoCoordinate(lat: 41.88, lon: -87.63)),
        MapOriginCity(id: "new_york", region: .americas, coordinate: GeoCoordinate(lat: 40.71, lon: -74.01)),
        MapOriginCity(id: "toronto", region: .americas, coordinate: GeoCoordinate(lat: 43.65, lon: -79.38)),
        MapOriginCity(id: "sao_paulo", region: .americas, coordinate: GeoCoordinate(lat: -23.55, lon: -46.63)),
        // Europe & Middle East
        MapOriginCity(id: "london", region: .europeMiddleEast, coordinate: GeoCoordinate(lat: 51.51, lon: -0.13)),
        MapOriginCity(id: "paris", region: .europeMiddleEast, coordinate: GeoCoordinate(lat: 48.86, lon: 2.35)),
        MapOriginCity(id: "frankfurt", region: .europeMiddleEast, coordinate: GeoCoordinate(lat: 50.11, lon: 8.68)),
        MapOriginCity(id: "berlin", region: .europeMiddleEast, coordinate: GeoCoordinate(lat: 52.52, lon: 13.40)),
        MapOriginCity(id: "amsterdam", region: .europeMiddleEast, coordinate: GeoCoordinate(lat: 52.37, lon: 4.90)),
        MapOriginCity(id: "zurich", region: .europeMiddleEast, coordinate: GeoCoordinate(lat: 47.37, lon: 8.54))
    ]

    public static func resolveOrigin(mode: MapOriginMode, timeZone: TimeZone = .current) -> GeoLocationMatch? {
        switch mode {
        case .hidden:
            return nil
        case .city(let id):
            if let preset = presetCities.first(where: { $0.id == id }) {
                return GeoLocationMatch(coordinate: preset.coordinate, code: id.uppercased(), label: preset.label)
            }
            return resolveAutomaticTimeZone(timeZone)
        case .automatic:
            return resolveAutomaticTimeZone(timeZone)
        }
    }

    static func resolveAutomaticTimeZone(_ timeZone: TimeZone) -> GeoLocationMatch {
        let id = timeZone.identifier
        if let entry = ianaTimeZones[id] {
            let label = entry.cityKey.map { L10n.t("connections.map.city." + $0) } ?? localizedCountryName(forISO: entry.iso)
            return GeoLocationMatch(coordinate: GeoCoordinate(lat: entry.lat, lon: entry.lon), code: entry.iso, label: label)
        }
        let parts = id.split(separator: "/")
        if let tail = parts.last {
            let humanCity = tail.replacingOccurrences(of: "_", with: " ")
            if let cityHit = matchCityInText(humanCity.lowercased(), original: humanCity) {
                return cityHit
            }
        }
        let hours = Double(timeZone.secondsFromGMT()) / 3600.0
        let approxLon = max(-175.0, min(175.0, hours * 15.0))
        let continent = parts.first.map(String.init) ?? ""
        let approxLat: Double
        switch continent {
        case "Europe": approxLat = 50.0
        case "America": approxLat = hours >= -5.5 ? 25.0 : 38.0
        case "Asia": approxLat = 31.0
        case "Australia": approxLat = -33.8
        case "Africa": approxLat = 6.5
        case "Pacific": approxLat = -36.8
        default: approxLat = 35.0
        }
        return GeoLocationMatch(coordinate: GeoCoordinate(lat: approxLat, lon: approxLon), code: "MAC", label: L10n.t("connections.map.node.local_mac"))
    }

    private struct TimeZoneEntry {
        let lat: Double
        let lon: Double
        let iso: String
        let cityKey: String?
    }

    private static let ianaTimeZones: [String: TimeZoneEntry] = [
        "Asia/Shanghai": .init(lat: 31.23, lon: 121.47, iso: "CN", cityKey: "shanghai"),
        "Asia/Chongqing": .init(lat: 29.56, lon: 106.55, iso: "CN", cityKey: "shanghai"),
        "Asia/Harbin": .init(lat: 45.80, lon: 126.53, iso: "CN", cityKey: "beijing"),
        "Asia/Urumqi": .init(lat: 43.82, lon: 87.62, iso: "CN", cityKey: nil),
        "Asia/Hong_Kong": .init(lat: 22.32, lon: 114.17, iso: "HK", cityKey: "hong_kong"),
        "Asia/Macau": .init(lat: 22.20, lon: 113.54, iso: "MO", cityKey: nil),
        "Asia/Taipei": .init(lat: 25.03, lon: 121.56, iso: "TW", cityKey: "taipei"),
        "Asia/Tokyo": .init(lat: 35.68, lon: 139.77, iso: "JP", cityKey: "tokyo"),
        "Asia/Seoul": .init(lat: 37.57, lon: 126.98, iso: "KR", cityKey: "seoul"),
        "Asia/Singapore": .init(lat: 1.35, lon: 103.82, iso: "SG", cityKey: "singapore"),
        "Asia/Kuala_Lumpur": .init(lat: 3.14, lon: 101.69, iso: "MY", cityKey: nil),
        "Asia/Bangkok": .init(lat: 13.76, lon: 100.50, iso: "TH", cityKey: nil),
        "Asia/Ho_Chi_Minh": .init(lat: 10.82, lon: 106.63, iso: "VN", cityKey: nil),
        "Asia/Saigon": .init(lat: 10.82, lon: 106.63, iso: "VN", cityKey: nil),
        "Asia/Jakarta": .init(lat: -6.21, lon: 106.85, iso: "ID", cityKey: nil),
        "Asia/Manila": .init(lat: 14.60, lon: 120.98, iso: "PH", cityKey: nil),
        "Asia/Kolkata": .init(lat: 19.08, lon: 72.88, iso: "IN", cityKey: nil),
        "Asia/Calcutta": .init(lat: 19.08, lon: 72.88, iso: "IN", cityKey: nil),
        "Asia/Dubai": .init(lat: 25.20, lon: 55.27, iso: "AE", cityKey: nil),
        "Asia/Riyadh": .init(lat: 24.71, lon: 46.68, iso: "SA", cityKey: nil),
        "Asia/Jerusalem": .init(lat: 32.09, lon: 34.78, iso: "IL", cityKey: nil),
        "Asia/Almaty": .init(lat: 43.24, lon: 76.89, iso: "KZ", cityKey: nil),
        "Australia/Sydney": .init(lat: -33.87, lon: 151.21, iso: "AU", cityKey: "sydney"),
        "Australia/Melbourne": .init(lat: -37.81, lon: 144.96, iso: "AU", cityKey: nil),
        "Australia/Brisbane": .init(lat: -27.47, lon: 153.03, iso: "AU", cityKey: nil),
        "Australia/Perth": .init(lat: -31.95, lon: 115.86, iso: "AU", cityKey: nil),
        "Pacific/Auckland": .init(lat: -36.85, lon: 174.76, iso: "NZ", cityKey: nil),
        "Pacific/Honolulu": .init(lat: 21.31, lon: -157.86, iso: "US", cityKey: nil),
        "America/Los_Angeles": .init(lat: 37.77, lon: -122.42, iso: "US", cityKey: "san_francisco"),
        "America/Vancouver": .init(lat: 49.28, lon: -123.12, iso: "CA", cityKey: nil),
        "America/Tijuana": .init(lat: 32.51, lon: -117.04, iso: "MX", cityKey: nil),
        "America/Phoenix": .init(lat: 33.45, lon: -112.07, iso: "US", cityKey: nil),
        "America/Denver": .init(lat: 39.74, lon: -104.99, iso: "US", cityKey: nil),
        "America/Edmonton": .init(lat: 53.54, lon: -113.49, iso: "CA", cityKey: nil),
        "America/Chicago": .init(lat: 41.88, lon: -87.63, iso: "US", cityKey: "chicago"),
        "America/Winnipeg": .init(lat: 49.90, lon: -97.14, iso: "CA", cityKey: nil),
        "America/Mexico_City": .init(lat: 19.43, lon: -99.13, iso: "MX", cityKey: nil),
        "America/New_York": .init(lat: 40.71, lon: -74.01, iso: "US", cityKey: "new_york"),
        "America/Detroit": .init(lat: 42.33, lon: -83.05, iso: "US", cityKey: nil),
        "America/Toronto": .init(lat: 43.65, lon: -79.38, iso: "CA", cityKey: "toronto"),
        "America/Montreal": .init(lat: 45.50, lon: -73.57, iso: "CA", cityKey: nil),
        "America/Halifax": .init(lat: 44.65, lon: -63.58, iso: "CA", cityKey: nil),
        "America/Bogota": .init(lat: 4.71, lon: -74.07, iso: "CO", cityKey: nil),
        "America/Lima": .init(lat: -12.05, lon: -77.04, iso: "PE", cityKey: nil),
        "America/Santiago": .init(lat: -33.45, lon: -70.67, iso: "CL", cityKey: nil),
        "America/Sao_Paulo": .init(lat: -23.55, lon: -46.63, iso: "BR", cityKey: "sao_paulo"),
        "America/Argentina/Buenos_Aires": .init(lat: -34.60, lon: -58.38, iso: "AR", cityKey: nil),
        "America/Buenos_Aires": .init(lat: -34.60, lon: -58.38, iso: "AR", cityKey: nil),
        "Europe/London": .init(lat: 51.51, lon: -0.13, iso: "GB", cityKey: "london"),
        "Europe/Dublin": .init(lat: 53.35, lon: -6.26, iso: "IE", cityKey: nil),
        "Europe/Lisbon": .init(lat: 38.72, lon: -9.14, iso: "PT", cityKey: nil),
        "Europe/Madrid": .init(lat: 40.42, lon: -3.70, iso: "ES", cityKey: nil),
        "Europe/Paris": .init(lat: 48.86, lon: 2.35, iso: "FR", cityKey: "paris"),
        "Europe/Brussels": .init(lat: 50.85, lon: 4.35, iso: "BE", cityKey: nil),
        "Europe/Amsterdam": .init(lat: 52.37, lon: 4.90, iso: "NL", cityKey: "amsterdam"),
        "Europe/Berlin": .init(lat: 52.52, lon: 13.40, iso: "DE", cityKey: "berlin"),
        "Europe/Zurich": .init(lat: 47.37, lon: 8.54, iso: "CH", cityKey: "zurich"),
        "Europe/Vienna": .init(lat: 48.21, lon: 16.37, iso: "AT", cityKey: nil),
        "Europe/Rome": .init(lat: 41.90, lon: 12.50, iso: "IT", cityKey: nil),
        "Europe/Prague": .init(lat: 50.08, lon: 14.44, iso: "CZ", cityKey: nil),
        "Europe/Warsaw": .init(lat: 52.23, lon: 21.01, iso: "PL", cityKey: nil),
        "Europe/Budapest": .init(lat: 47.50, lon: 19.04, iso: "HU", cityKey: nil),
        "Europe/Copenhagen": .init(lat: 55.68, lon: 12.57, iso: "DK", cityKey: nil),
        "Europe/Oslo": .init(lat: 59.91, lon: 10.75, iso: "NO", cityKey: nil),
        "Europe/Stockholm": .init(lat: 59.33, lon: 18.07, iso: "SE", cityKey: nil),
        "Europe/Helsinki": .init(lat: 60.17, lon: 24.94, iso: "FI", cityKey: nil),
        "Europe/Athens": .init(lat: 37.98, lon: 23.73, iso: "GR", cityKey: nil),
        "Europe/Bucharest": .init(lat: 44.43, lon: 26.10, iso: "RO", cityKey: nil),
        "Europe/Istanbul": .init(lat: 41.01, lon: 28.98, iso: "TR", cityKey: nil),
        "Europe/Kyiv": .init(lat: 50.45, lon: 30.52, iso: "UA", cityKey: nil),
        "Europe/Kiev": .init(lat: 50.45, lon: 30.52, iso: "UA", cityKey: nil),
        "Europe/Moscow": .init(lat: 55.76, lon: 37.62, iso: "RU", cityKey: nil),
        "Africa/Cairo": .init(lat: 30.04, lon: 31.24, iso: "EG", cityKey: nil),
        "Africa/Johannesburg": .init(lat: -26.20, lon: 28.05, iso: "ZA", cityKey: nil),
        "Africa/Lagos": .init(lat: 6.52, lon: 3.38, iso: "NG", cityKey: nil),
        "Africa/Nairobi": .init(lat: -1.29, lon: 36.82, iso: "KE", cityKey: nil)
    ]
}
