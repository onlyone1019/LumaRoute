import Foundation

public struct UsageDay: Codable, Equatable, Sendable {
    public var date: Date
    public var upload: Int64 = 0
    public var download: Int64 = 0
    public var ranking = [String:[String:Int64]]()
    public init(_ date: Date) { self.date = date }

    mutating func add(_ bytes: Int64, _ dimension: String, _ name: String) {
        guard bytes > 0 else { return }
        let key = String(name.prefix(100))
        let overflow = (ranking[dimension]?.count ?? 0) >= 250 && ranking[dimension]?[key] == nil
        ranking[dimension,default:[:]][overflow ? "…" : key,default:0] += bytes
    }
}

/// Global totals include short-lived connections. Per-connection breakdowns
/// only count observed deltas and never retain hosts or destination addresses.
public struct UsageMeter: Sendable {
    private var last: (up:Int64,down:Int64)?
    private var counters = [String:Int64]()
    public init() {}
    public mutating func record(_ response: ConnectionsResponse, into day: inout UsageDay, profile: String) {
        let up = response.uploadTotal, down = response.downloadTotal
        defer { last = (up,down) }
        let prior = counters
        counters.removeAll(keepingCapacity:true)
        let valid = last.map { up >= $0.up && down >= $0.down } ?? false
        if let last, valid {
            day.upload += up-last.up
            day.download += down-last.down
            day.add(up-last.up + (down-last.down),"profile",profile)
        }
        for row in (response.connections ?? []).prefix(10000) {
            let bytes = row.upload + row.download
            counters[row.id] = bytes
            guard valid else { continue }
            let delta = bytes - (prior[row.id] ?? 0)
            let node = row.chains?.first ?? "?"
            day.add(delta,"app",row.processName)
            day.add(delta,"node",node)
            day.add(delta,"route",node == "DIRECT" ? "DIRECT" : node == "?" ? "?" : "PROXY")
        }
    }
}

public struct QualitySample: Codable, Sendable {
    public let date: Date
    public let delay: Int
    public init(_ delay: Int, date: Date = Date()) { self.date = date; self.delay = delay }
}

public struct NodeQuality: Sendable {
    public let count: Int
    public let percent: Int
    public let latency: Int?
    public let jitter: Int?
    public init(_ samples: [QualitySample]) {
        count = samples.count
        let values = samples.map(\.delay).filter { $0 > 0 }
        percent = 100 * values.count / max(1,samples.count)
        latency = values.isEmpty ? nil : values.reduce(0,+) / values.count
        let differences = zip(values,values.dropFirst()).map { abs($0-$1) }
        jitter = differences.isEmpty ? nil : differences.reduce(0,+) / differences.count
    }
}

public actor NetworkHistory {
    private var database: SQLiteDatabase?
    private let root: URL
    public init(root: URL) { self.root = root }
    private func open() throws -> SQLiteDatabase {
        if let database { return database }
        let db = try SQLiteDatabase(file:root.appendingPathComponent("activity.sqlite"))
        try db.execute("CREATE TABLE IF NOT EXISTS activity (name TEXT PRIMARY KEY, value BLOB NOT NULL)")
        database = db
        return db
    }
    public func load<T: Decodable & Sendable>(_ type: T.Type, key: String) throws -> T? {
        guard let data = try open().rows("SELECT value FROM activity WHERE name=?", [.text(key)]).first?.first else { return nil }
        return try JSONDecoder().decode(type,from:data)
    }
    public func save<T: Encodable & Sendable>(_ value: T, key: String) throws {
        try open().execute("INSERT OR REPLACE INTO activity VALUES (?,?)",[.text(key),.blob(try JSONEncoder().encode(value))])
    }
}
