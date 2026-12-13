import XCTest
@testable import LumaRouteCore

@MainActor
final class NodeSourceCompatibilityTests: XCTestCase {
    func testHysteria2IPv6PortHoppingAndEscapedCredentialsInComposition() async throws {
        guard let path = ProcessInfo.processInfo.environment["LUMAROUTE_NODE_SOURCE_TEST_DECODER"] else {
            throw XCTSkip("Set LUMAROUTE_NODE_SOURCE_TEST_DECODER to the built NodeSource utility")
        }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("work/single-group-tests/" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let loader = ConfigurationLoader(nodeSourceDecoder: URL(fileURLWithPath: path))
        let first = Profile(name: "A", isRemote: false)
        let second = Profile(name: "B", isRemote: false)
        var group = Profile(name: "Combined", isRemote: false)
        var composition = SubscriptionComposition()
        composition.profileIDs = [first.id, second.id]
        group.composition = composition
        var database = AppDatabase()
        database.profiles = [first, second, group]
        database.activeProfileID = group.id
        let link = "hy2://demo%40a%2Bb%252F@[2001:db8::21]:443,8010-8020/?sni=example.test#hop"
        try store.commit(database, profiles: [
            first.id: Data(link.utf8).base64EncodedString(),
            second.id: "http://127.0.0.1:38081#local"
        ])
        let source = try await loader.source(configuration: database, store: store)
        let document = try ConfigComposer.parse(XCTUnwrap(source))
        let proxies = try XCTUnwrap(document["proxies"] as? [[String: Any]])
        let node = try XCTUnwrap(proxies.first { $0["type"] as? String == "hysteria2" })
        XCTAssertEqual(node["server"] as? String, "2001:db8::21")
        XCTAssertEqual(node["ports"] as? String, "443,8010-8020")
        XCTAssertEqual(node["password"] as? String, "demo@a+b%2F")
    }
}
