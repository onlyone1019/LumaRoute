import Foundation

/// Captures physical uplink route state so benign virtual interface churn (such as
/// utun creation/teardown or AirDrop interfaces) does not trigger connection resets.
public struct NetworkRouteSnapshot: Equatable, Sendable {
    public var satisfied: Bool
    public var primaryInterface: String?
    public var gateways: [String]

    public init(satisfied: Bool, primaryInterface: String?, gateways: [String]) {
        self.satisfied = satisfied
        self.primaryInterface = primaryInterface
        self.gateways = gateways
    }

    public static func primaryPhysicalInterface(from interfaceNames: [String]) -> String? {
        interfaceNames.first { !isVirtualInterface($0) }
    }

    public static func isVirtualInterface(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["utun", "lo", "awdl", "llw", "bridge", "anpi", "gif", "stf", "ipsec", "ap", "feth", "vmenet"]
            .contains { lower.hasPrefix($0) }
    }

    public static func shouldResetConnections(from previous: NetworkRouteSnapshot?, to current: NetworkRouteSnapshot) -> Bool {
        guard current.satisfied, let previous else { return false }
        if !previous.satisfied { return true }
        return previous.primaryInterface != current.primaryInterface || previous.gateways != current.gateways
    }
}
