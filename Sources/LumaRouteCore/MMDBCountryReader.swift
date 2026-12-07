import Foundation
import Darwin
import os

/// Pure-Swift, zero-dependency MaxMind DB v2 reader for bundled/runtime `geoip.metadb`.
/// Supports `Meta-geoip0`, `sing-geoip`, and `GeoLite2-Country` leaf formats strictly offline.
public final class MMDBCountryReader: Sendable {
    public static let shared = MMDBCountryReader()

    private struct LoadedDatabase {
        let url: URL
        let modificationDate: Date?
        let data: Data
        let nodeCount: Int
        let recordSize: Int
        let ipVersion: Int
        let treeByteSize: Int
        let dataSectionStart: Int
        let ipv4StartNode: Int
    }

    private struct State {
        var explicitURL: URL?
        var loaded: LoadedDatabase?
        var lastProbeTime: TimeInterval = 0
        var cache: [String: String?] = [:]
    }

    private static let metadataMarker = Data([0xAB, 0xCD, 0xEF] + Array("MaxMind.com".utf8))
    private static let cacheLimit = 4096
    private static let maxAllowedNodeCount = 32_000_000
    private static let maxDecodeSteps = 256
    private let lock: OSAllocatedUnfairLock<State>

    public init(databaseURL: URL? = nil) {
        self.lock = OSAllocatedUnfairLock(initialState: State(explicitURL: databaseURL))
    }

    /// Rejects loopback, RFC1918 LAN, link-local, CGNAT, Mihomo Fake-IP (`198.18.0.0/15`),
    /// documentation ranges, multicast, and unspecified addresses so they never plot on the map.
    public static func isRoutablePublicIP(_ raw: String) -> Bool {
        guard let parsed = parseIPBytes(raw) else { return false }
        if parsed.count == 4 {
            return isPublicIPv4(parsed[0], parsed[1], parsed[2], parsed[3])
        }
        if parsed.count == 16 {
            // IPv4-mapped IPv6 ::ffff:a.b.c.d
            if parsed[0..<10].allSatisfy({ $0 == 0 }) && parsed[10] == 0xFF && parsed[11] == 0xFF {
                return isPublicIPv4(parsed[12], parsed[13], parsed[14], parsed[15])
            }
            if parsed.allSatisfy({ $0 == 0 }) { return false } // ::
            if parsed[0..<15].allSatisfy({ $0 == 0 }) && parsed[15] == 1 { return false } // ::1
            if (parsed[0] & 0xFE) == 0xFC { return false } // fc00::/7 ULA
            if parsed[0] == 0xFE && (parsed[1] & 0xC0) == 0x80 { return false } // fe80::/10 link-local
            if parsed[0] == 0xFF { return false } // ff00::/8 multicast
            if parsed[0] == 0x20 && parsed[1] == 0x01 && parsed[2] == 0x0D && parsed[3] == 0xB8 { return false } // 2001:db8::/32
            if parsed[0] == 0x01 && parsed[1] == 0x00 && parsed[2..<8].allSatisfy({ $0 == 0 }) { return false } // 100::/64 discard
            return true
        }
        return false
    }

    private static func isPublicIPv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Bool {
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
        if a == 100 && (b & 0xC0) == 64 { return false } // 100.64.0.0/10 CGNAT
        if a == 169 && b == 254 { return false } // 169.254.0.0/16 link-local
        if a == 172 && (16...31).contains(b) { return false } // 172.16.0.0/12
        if a == 192 && b == 168 { return false } // 192.168.0.0/16
        if a == 192 && b == 0 && (c == 0 || c == 2) { return false } // 192.0.0.0/24, 192.0.2.0/24
        if a == 198 && (b == 18 || b == 19) { return false } // 198.18.0.0/15 Fake-IP / benchmark
        if a == 198 && b == 51 && c == 100 { return false } // 198.51.100.0/24
        if a == 203 && b == 0 && c == 113 { return false } // 203.0.113.0/24
        _ = d
        return true
    }

    public static func normalizedIP(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            trimmed.removeFirst()
            trimmed.removeLast()
        }
        if let zoneIndex = trimmed.firstIndex(of: "%") {
            trimmed = String(trimmed[..<zoneIndex])
        }
        return trimmed.lowercased()
    }

    private static func parseIPBytes(_ raw: String) -> [UInt8]? {
        let cleaned = normalizedIP(raw)
        guard !cleaned.isEmpty else { return nil }
        var addr4 = in_addr()
        if inet_pton(AF_INET, cleaned, &addr4) == 1 {
            return withUnsafeBytes(of: &addr4) { Array($0) }
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
                return Array(bytes[12..<16])
            }
            return bytes
        }
        return nil
    }

    public func countryCode(for rawIP: String) -> String? {
        let key = Self.normalizedIP(rawIP)
        guard !key.isEmpty, let ipBytes = Self.parseIPBytes(key) else { return nil }
        let isPublic = ipBytes.count == 4
            ? Self.isPublicIPv4(ipBytes[0], ipBytes[1], ipBytes[2], ipBytes[3])
            : Self.isRoutablePublicIP(key)
        guard isPublic else { return nil }

        return lock.withLock { state in
            ensureDatabaseLoaded(&state)
            if let hit = state.cache[key] {
                return hit
            }
            guard let db = state.loaded else { return nil }
            let resolved = Self.lookupCountry(ipBytes: ipBytes, in: db)
            if state.cache.count >= Self.cacheLimit {
                state.cache.removeAll(keepingCapacity: true)
            }
            state.cache[key] = resolved
            return resolved
        }
    }

    private func ensureDatabaseLoaded(_ state: inout State) {
        let now = ProcessInfo.processInfo.systemUptime
        if state.loaded != nil && (now - state.lastProbeTime) < 5.0 {
            return
        }
        state.lastProbeTime = now
        guard let candidate = state.explicitURL ?? Self.locateDefaultDatabase() else { return }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: candidate.path)[.modificationDate]) as? Date
        if let current = state.loaded, current.url == candidate, current.modificationDate == mtime {
            return
        }
        if let parsed = Self.openDatabase(at: candidate, modificationDate: mtime) {
            state.loaded = parsed
            state.cache.removeAll(keepingCapacity: true)
        }
    }

    private static func locateDefaultDatabase() -> URL? {
        let appRoot = LocalStore.applicationRoot()
        var candidates: [URL] = [
            appRoot.appendingPathComponent("runtime/geoip.metadb"),
            appRoot.appendingPathComponent("cores/geoip.metadb"),
            appRoot.appendingPathComponent("geoip.metadb")
        ]
        if let mainRes = Bundle.main.resourceURL {
            candidates.append(mainRes.appendingPathComponent("GeoData/geoip.metadb"))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Resources/GeoData/geoip.metadb"))
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(sourceRoot.appendingPathComponent("Resources/GeoData/geoip.metadb"))
        let existing = candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return nil }
        // Pick the newest modificationDate so upgraded app bundles beat stale user-space copies,
        // while fresher in-app GEO updates in runtime/ beat older bundled files.
        return existing.enumerated().max { lhs, rhs in
            let lDate = ((try? FileManager.default.attributesOfItem(atPath: lhs.element.path)[.modificationDate]) as? Date) ?? .distantPast
            let rDate = ((try? FileManager.default.attributesOfItem(atPath: rhs.element.path)[.modificationDate]) as? Date) ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            return lhs.offset > rhs.offset
        }?.element
    }

    private static func openDatabase(at url: URL, modificationDate: Date?) -> LoadedDatabase? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 64 else { return nil }
        let searchStart = max(0, data.count - 131_072)
        guard let markerRange = data.range(of: metadataMarker, options: .backwards, in: searchStart..<data.count) else {
            return nil
        }
        var offset = markerRange.upperBound
        var metaBudget = maxDecodeSteps
        guard let metaValue = decodeValue(in: data, at: &offset, baseOffset: markerRange.upperBound, depth: 0, budget: &metaBudget),
              case .map(let meta) = metaValue,
              let nodeCount = meta["node_count"]?.intValue,
              let recordSize = meta["record_size"]?.intValue,
              nodeCount > 0, nodeCount <= maxAllowedNodeCount,
              [24, 28, 32].contains(recordSize) else {
            return nil
        }
        let ipVersion = meta["ip_version"]?.intValue ?? 6
        let treeByteSize = (nodeCount * recordSize * 2) / 8
        let dataSectionStart = treeByteSize + 16
        guard dataSectionStart < markerRange.lowerBound else { return nil }

        var ipv4Start = 0
        if ipVersion == 6 {
            var node = 0
            for _ in 0..<96 {
                guard node < nodeCount else { break }
                node = readRecord(in: data, node: node, bit: 0, recordSize: recordSize)
            }
            ipv4Start = node
        }
        return LoadedDatabase(
            url: url,
            modificationDate: modificationDate,
            data: data,
            nodeCount: nodeCount,
            recordSize: recordSize,
            ipVersion: ipVersion,
            treeByteSize: treeByteSize,
            dataSectionStart: dataSectionStart,
            ipv4StartNode: ipv4Start
        )
    }

    private static func lookupCountry(ipBytes: [UInt8], in db: LoadedDatabase) -> String? {
        if ipBytes.count == 16 && db.ipVersion == 4 { return nil }
        var node = (ipBytes.count == 4 && db.ipVersion == 6) ? db.ipv4StartNode : 0
        let totalBits = ipBytes.count * 8
        for bitIndex in 0..<totalBits {
            if node >= db.nodeCount { break }
            let byte = ipBytes[bitIndex >> 3]
            let bit = Int((byte >> (7 - (bitIndex & 7))) & 1)
            node = readRecord(in: db.data, node: node, bit: bit, recordSize: db.recordSize)
        }
        guard node > db.nodeCount else { return nil }
        let (rawOffset, overflow) = db.treeByteSize.addingReportingOverflow(node - db.nodeCount)
        guard !overflow else { return nil }
        var dataOffset = rawOffset
        var leafBudget = maxDecodeSteps
        guard dataOffset >= db.dataSectionStart && dataOffset < db.data.count,
              let decoded = decodeValue(in: db.data, at: &dataOffset, baseOffset: db.dataSectionStart, depth: 0, budget: &leafBudget) else {
            return nil
        }
        return extractISOCountry(from: decoded)
    }

    private static func readRecord(in data: Data, node: Int, bit: Int, recordSize: Int) -> Int {
        return data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let count = raw.count
            switch recordSize {
            case 24:
                let pos = node * 6 + bit * 3
                guard pos + 2 < count else { return 0 }
                return (Int(base[pos]) << 16) | (Int(base[pos + 1]) << 8) | Int(base[pos + 2])
            case 28:
                let pos = node * 7
                guard pos + 6 < count else { return 0 }
                let mid = Int(base[pos + 3])
                if bit == 0 {
                    return ((mid & 0xF0) << 20) | (Int(base[pos]) << 16) | (Int(base[pos + 1]) << 8) | Int(base[pos + 2])
                }
                return ((mid & 0x0F) << 24) | (Int(base[pos + 4]) << 16) | (Int(base[pos + 5]) << 8) | Int(base[pos + 6])
            case 32:
                let pos = node * 8 + bit * 4
                guard pos + 3 < count else { return 0 }
                return (Int(base[pos]) << 24) | (Int(base[pos + 1]) << 16) | (Int(base[pos + 2]) << 8) | Int(base[pos + 3])
            default:
                return 0
            }
        }
    }

    private enum MMDBValue {
        case string(String)
        case uint(Int)
        case array([MMDBValue])
        case map([String: MMDBValue])
        case other

        var intValue: Int? {
            if case .uint(let v) = self { return v }
            return nil
        }
    }

    private static func extractISOCountry(from value: MMDBValue) -> String? {
        switch value {
        case .string(let s):
            let code = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return GeoCoordinateCatalog.countryCoordinate(forISO: code) != nil ? code : nil
        case .array(let items):
            for item in items {
                if let match = extractISOCountry(from: item) { return match }
            }
            return nil
        case .map(let dict):
            if let country = dict["country"], let match = extractISOCountry(from: country) { return match }
            if let registered = dict["registered_country"], let match = extractISOCountry(from: registered) { return match }
            if let iso = dict["iso_code"], let match = extractISOCountry(from: iso) { return match }
            return nil
        case .uint, .other:
            return nil
        }
    }

    private static func decodeValue(in data: Data, at offset: inout Int, baseOffset: Int, depth: Int, budget: inout Int) -> MMDBValue? {
        guard budget > 0, depth < 12, offset >= baseOffset, offset < data.count else { return nil }
        budget -= 1
        let ctrl = Int(data[offset])
        offset += 1
        var typeNum = (ctrl >> 5) & 0x07
        let sizeField = ctrl & 0x1F

        if typeNum == 1 {
            let ptrSize = (sizeField >> 3) & 0x03
            let high = sizeField & 0x07
            let ptrOffset: Int
            switch ptrSize {
            case 0:
                guard offset < data.count else { return nil }
                ptrOffset = (high << 8) | Int(data[offset])
                offset += 1
            case 1:
                guard offset + 1 < data.count else { return nil }
                ptrOffset = ((high << 16) | (Int(data[offset]) << 8) | Int(data[offset + 1])) + 2048
                offset += 2
            case 2:
                guard offset + 2 < data.count else { return nil }
                ptrOffset = ((high << 24) | (Int(data[offset]) << 16) | (Int(data[offset + 1]) << 8) | Int(data[offset + 2])) + 526_336
                offset += 3
            default:
                guard offset + 3 < data.count else { return nil }
                let u32 = (UInt64(data[offset]) << 24) | (UInt64(data[offset + 1]) << 16) | (UInt64(data[offset + 2]) << 8) | UInt64(data[offset + 3])
                ptrOffset = Int(u32)
                offset += 4
            }
            let (targetSum, ptrOverflow) = baseOffset.addingReportingOverflow(ptrOffset)
            guard !ptrOverflow, targetSum >= baseOffset, targetSum < data.count else { return nil }
            var target = targetSum
            return decodeValue(in: data, at: &target, baseOffset: baseOffset, depth: depth + 1, budget: &budget)
        }

        if typeNum == 0 {
            guard offset < data.count else { return nil }
            typeNum = 7 + Int(data[offset])
            offset += 1
        }

        if typeNum == 14 { return .other } // boolean uses sizeField as value (0 bytes)

        let size: Int
        if sizeField < 29 {
            size = sizeField
        } else if sizeField == 29 {
            guard offset < data.count else { return nil }
            size = 29 + Int(data[offset])
            offset += 1
        } else if sizeField == 30 {
            guard offset + 1 < data.count else { return nil }
            size = 285 + ((Int(data[offset]) << 8) | Int(data[offset + 1]))
            offset += 2
        } else {
            guard offset + 2 < data.count else { return nil }
            size = 65_821 + ((Int(data[offset]) << 16) | (Int(data[offset + 1]) << 8) | Int(data[offset + 2]))
            offset += 3
        }

        switch typeNum {
        case 2: // UTF-8 string
            guard offset + size <= data.count else { return nil }
            let str = String(decoding: data[offset..<(offset + size)], as: UTF8.self)
            offset += size
            return .string(str)
        case 3: // double (8 bytes)
            guard offset + 8 <= data.count else { return nil }
            offset += 8
            return .other
        case 15: // float (4 bytes)
            guard offset + 4 <= data.count else { return nil }
            offset += 4
            return .other
        case 5, 6, 9: // uint16, uint32, uint64
            guard size <= 8, offset + size <= data.count else { return nil }
            var val: UInt64 = 0
            for i in 0..<size {
                val = (val << 8) | UInt64(data[offset + i])
            }
            offset += size
            return .uint(val > UInt64(Int.max) ? Int.max : Int(val))
        case 4, 8, 10: // bytes, int32, uint128
            guard offset + size <= data.count else { return nil }
            offset += size
            return .other
        case 7: // map
            guard size <= maxDecodeSteps else { return nil }
            var dict: [String: MMDBValue] = [:]
            dict.reserveCapacity(min(size, 32))
            for _ in 0..<size {
                guard let keyVal = decodeValue(in: data, at: &offset, baseOffset: baseOffset, depth: depth + 1, budget: &budget),
                      case .string(let key) = keyVal,
                      let val = decodeValue(in: data, at: &offset, baseOffset: baseOffset, depth: depth + 1, budget: &budget) else {
                    return nil
                }
                dict[key] = val
            }
            return .map(dict)
        case 11: // array / slice
            guard size <= maxDecodeSteps else { return nil }
            var arr: [MMDBValue] = []
            arr.reserveCapacity(min(size, 16))
            for _ in 0..<size {
                guard let item = decodeValue(in: data, at: &offset, baseOffset: baseOffset, depth: depth + 1, budget: &budget) else {
                    return nil
                }
                arr.append(item)
            }
            return .array(arr)
        default:
            guard offset + size <= data.count else { return nil }
            offset += size
            return .other
        }
    }
}
