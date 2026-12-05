import XCTest
@testable import LumaRouteCore

final class LiveConnectionTests:XCTestCase {
    private let sample:[String:Any] = ["id":"connection","metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","sourceIP":"127.0.0.1","sourcePort":"1234","network":"tcp","type":"HTTP","process":"Browser","processPath":"/Applications/Browser","processSource":"kernel"],"download":10,"upload":20,"start":"2026-11-12T00:00:00Z","chains":["node","group"],"rule":"Domain","rulePayload":"example.test"]
    private func decode(_ fields:[String:Any])throws->LiveConnection {
        try JSONDecoder().decode(LiveConnection.self,from:JSONSerialization.data(withJSONObject:fields))
    }
    func testEquivalentSnapshotsCompareEqual()throws {
        XCTAssertEqual(try decode(sample),try decode(sample))
    }
    func testEveryDisplayedAndDetailFieldInvalidatesSnapshot()throws {
        let original=try decode(sample)
        for key in ["id","download","upload","start","chains","rule","rulePayload"] {
            var changed=sample
            changed[key] = ["download","upload"].contains(key) ? 99:key == "chains" ? ["other"]:"changed"
            XCTAssertNotEqual(original,try decode(changed),key)
        }
        let metadata=try XCTUnwrap(sample["metadata"] as? [String:String])
        for key in metadata.keys {
            var changed=sample,fields=metadata;fields[key]="changed";changed["metadata"]=fields
            XCTAssertNotEqual(original,try decode(changed),key)
            fields[key]=nil;changed["metadata"]=fields
            XCTAssertNotEqual(original,try decode(changed),"missing "+key)
        }
    }
    func testRemoteLANConnectionDisplaysDeviceIPAndSkipsApplicationRule()throws {
        let lanIPv4 = try decode([
            "id":"lan-v4",
            "metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","sourceIP":"192.168.1.88","sourcePort":"51234","network":"tcp","type":"HTTP"],
            "download":10,"upload":20
        ])
        let lanMapped = try decode([
            "id":"lan-mapped",
            "metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","sourceIP":"::ffff:192.168.1.99","sourcePort":"51235","network":"tcp","type":"SOCKS5"],
            "download":10,"upload":20
        ])
        let localUnknown = try decode([
            "id":"local-unknown",
            "metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","sourceIP":"192.168.1.24","sourcePort":"51236","network":"tcp","type":"HTTP"],
            "download":10,"upload":20
        ])
        let resolved = ConnectionProcesses.resolve([lanIPv4,lanMapped,localUnknown],mixedPort:19790,localAddresses:["192.168.1.24"])
        XCTAssertEqual(resolved[0].processName,L10n.f("connection.lan_device", "192.168.1.88"))
        XCTAssertEqual(resolved[0].metadata.processSource,"局域网设备")
        XCTAssertNil(resolved[0].metadata.process)
        XCTAssertNil(resolved[0].metadata.processPath)
        for (language, term) in [("en", "LAN"), ("zh-Hans", "局域网"), ("zh-Hant", "區域網路")] {
            L10n.withLanguage(language) { XCTAssertTrue(resolved[0].matches(term)) }
        }
        XCTAssertTrue(resolved[0].matches("192.168.1.88"))
        XCTAssertThrowsError(try RoutingTools.applicationRule(for:resolved[0]))

        XCTAssertEqual(resolved[1].processName,L10n.f("connection.lan_device", "192.168.1.99"))
        XCTAssertEqual(resolved[1].metadata.processSource,"局域网设备")

        XCTAssertEqual(resolved[2].processName,L10n.t("connection.unknown_process"))
        XCTAssertNil(resolved[2].metadata.processSource)

        let lanIPv6 = try decode([
            "id":"lan-v6",
            "metadata":["host":"example.test","destinationIP":"2001:db8::2","destinationPort":"443","sourceIP":"fe80::99%en0","sourcePort":"51237","network":"tcp","type":"HTTP"],
            "download":10,"upload":20
        ])
        let existingProcess = try decode([
            "id":"has-process",
            "metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","sourceIP":"192.168.1.88","sourcePort":"51238","network":"tcp","type":"HTTP","process":"curl"],
            "download":10,"upload":20
        ])
        let localTun = try decode([
            "id":"local-tun",
            "metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","sourceIP":"198.18.0.1","sourcePort":"51239","network":"tcp","type":"TUN"],
            "download":10,"upload":20
        ])
        let missingSource = try decode([
            "id":"missing-source",
            "metadata":["host":"example.test","destinationIP":"192.0.2.1","destinationPort":"443","network":"tcp","type":"HTTP"],
            "download":10,"upload":20
        ])
        let edgeResolved = ConnectionProcesses.resolve([lanIPv6,existingProcess,localTun,missingSource],mixedPort:19790,localAddresses:["192.168.1.24","198.18.0.1"])
        XCTAssertEqual(edgeResolved[0].processName,L10n.f("connection.lan_device", "fe80::99"))
        XCTAssertEqual(edgeResolved[0].metadata.processSource,"局域网设备")
        XCTAssertEqual(edgeResolved[1].processName,"curl")
        XCTAssertNil(edgeResolved[1].metadata.processSource)
        XCTAssertEqual(edgeResolved[2].processName,L10n.t("connection.unknown_process"))
        XCTAssertNil(edgeResolved[2].metadata.processSource)
        XCTAssertEqual(edgeResolved[3].processName,L10n.t("connection.unknown_process"))
        XCTAssertNil(edgeResolved[3].metadata.processSource)

        // When local interface lookup fails (empty set), conservatively keep unknown instead of misclassifying local traffic.
        let fallbackResolved = ConnectionProcesses.resolve([lanIPv4],mixedPort:19790,localAddresses:[])
        XCTAssertEqual(fallbackResolved[0].processName,L10n.t("connection.unknown_process"))
        XCTAssertNil(fallbackResolved[0].metadata.processSource)

        // Pure LAN batch hits early-exit path without scanning local PIDs.
        let pureLAN = ConnectionProcesses.resolve([lanIPv4,lanIPv6],mixedPort:19790,localAddresses:["192.168.1.24"])
        XCTAssertEqual(pureLAN.map(\.processName),["192.168.1.88","fe80::99"].map { L10n.f("connection.lan_device", $0) })
    }
}
