import Foundation

public struct NetworkInterfaceDescriptor: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case wiredEthernet, wifi, cellular, loopback, other
    }
    public var name: String
    public var kind: Kind
    public init(name: String, kind: Kind) { self.name = name; self.kind = kind }
}

/// Captures physical uplink route state so benign virtual interface churn (such as
/// utun creation/teardown or AirDrop interfaces) does not trigger connection resets.
public struct NetworkRouteSnapshot: Equatable, Sendable {
    public var satisfied: Bool
    public var primaryInterface: String?
    public var primaryKind: NetworkInterfaceDescriptor.Kind?
    public var gateways: [String]

    public init(satisfied: Bool, primaryInterface: String?, primaryKind: NetworkInterfaceDescriptor.Kind? = nil, gateways: [String]) {
        self.satisfied = satisfied
        self.primaryInterface = primaryInterface
        self.primaryKind = primaryKind
        self.gateways = gateways
    }

    public static func primaryPhysicalInterface(from interfaceNames: [String]) -> String? {
        interfaceNames.first { !isVirtualInterface($0) }
    }

    public static func primaryPhysicalInterface(from interfaces: [NetworkInterfaceDescriptor]) -> NetworkInterfaceDescriptor? {
        // Prefer real physical interface types reported by NWPath (in route-priority order),
        // skipping utun/loopback/virtual adapters even when they appear first.
        if let typed = interfaces.first(where: { [.wiredEthernet, .wifi, .cellular].contains($0.kind) && !isVirtualInterface($0.name) }) {
            return typed
        }
        return interfaces.first { !isVirtualInterface($0.name) }
    }

    public static func isVirtualInterface(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["utun", "lo", "awdl", "llw", "bridge", "anpi", "gif", "stf", "ipsec", "ap", "feth", "vmenet"]
            .contains { lower.hasPrefix($0) }
    }

    public static func shouldResetConnections(from previous: NetworkRouteSnapshot?, to current: NetworkRouteSnapshot) -> Bool {
        guard current.satisfied, let previous else { return false }
        if !previous.satisfied { return true }
        return previous.primaryInterface != current.primaryInterface
            || previous.primaryKind != current.primaryKind
            || previous.gateways != current.gateways
    }

    public static func shouldScheduleRecovery(
        previousFingerprint: String?,
        currentFingerprint: String,
        previousRoute: NetworkRouteSnapshot?,
        currentRoute: NetworkRouteSnapshot
    ) -> (schedule: Bool, resetConnections: Bool) {
        guard currentRoute.satisfied, let previousFingerprint else { return (false, false) }
        let reset = shouldResetConnections(from: previousRoute, to: currentRoute)
        return (previousFingerprint != currentFingerprint || reset, reset)
    }
}
