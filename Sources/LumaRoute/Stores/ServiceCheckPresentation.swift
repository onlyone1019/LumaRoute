import Foundation
import LumaRouteCore

extension ServiceCheck.Status {
    var countsAsAccessible: Bool { self == .reachable || self == .sample }
}

struct RouteSummary {
    let services: [ServiceCheck]
    let latest: Date?
    let primary: String?
    let hasTrace: Bool
    var accessible = 0
    var uncertain = 0
    var restricted = 0
    var limited = 0
    var network = 0
    var remaining = 0

    init(category: ServiceCheck.Category?, results: [CheckKey:ProbeResult]) {
        let all = ServiceCheck.allCases
        services = all.filter { category == nil || $0.category == category }
        let routes = all.compactMap { results[CheckKey(target:nil,service:$0)] }
        latest = routes.map(\.date).max()
        let paths = routes.compactMap(\.path.last).filter { !$0.isEmpty }
        hasTrace = !paths.isEmpty
        let counts = Dictionary(grouping:paths,by:{ $0 })
        primary = counts.first { $0.value.count > paths.count / 2 }?.key
        for service in services {
            guard let status = results[CheckKey(target:nil,service:service)]?.verdict.status else {
                remaining += 1
                continue
            }
            if status.countsAsAccessible { accessible += 1; continue }
            switch status {
            case .restricted: restricted += 1
            case .limited: limited += 1
            case .network: network += 1
            default: uncertain += 1
            }
        }
    }

    func exception(_ result: ProbeResult) -> String? {
        guard let name = result.path.last, !name.isEmpty else {
            return result.verdict.status == .unconfirmed ? nil : ServiceCheck.Status.unconfirmed.title
        }
        guard name != primary else { return nil }
        let label = L10n.displayGroupName(name)
        return primary == nil ? label : L10n.f("check.split",label)
    }
}

struct CheckSort: Equatable {
    var service: ServiceCheck?
    var reversed = false

    func ordered(_ targets: [ProbeTarget], scores: [ProbeTarget:Int],
                 results: [CheckKey:ProbeResult]) -> [ProbeTarget] {
        // Swift's stable sort keeps the original selection order for ties.
        let ranked = targets.map { target in
            let count = scores[target,default:0]
            let rank = service.map {
                results[CheckKey(target:target,service:$0)]?.verdict.status.countsAsAccessible == true ? 1 : 0
            } ?? count
            return (target,rank,count)
        }
        return ranked.sorted {
            if $0.1 != $1.1 { return reversed ? $0.1 < $1.1 : $0.1 > $1.1 }
            return $0.2 > $1.2
        }.map(\.0)
    }
}

struct CheckFilters: Equatable {
    var search = ""
    var status: ServiceCheck.Status?
    var service: ServiceCheck?
}

@MainActor
extension ServiceCheckManager {
    var selectedServices: [ServiceCheck] { ServiceCheck.allCases.filter(services.contains) }
    var visibleServices: [ServiceCheck] { filters.service.map { [$0] } ?? selectedServices }
    var orderedTargets: [ProbeTarget] {
        if running && comparing { return frozenOrder }
        return sort.ordered(targets,scores:scores,results:results)
    }
    var visibleTargets: [ProbeTarget] {
        guard filters != CheckFilters() else { return orderedTargets }
        let matches = Set(matching(service:filters.service,status:filters.status,search:filters.search))
        return orderedTargets.filter(matches.contains)
    }

    func sortBy(_ service: ServiceCheck?) {
        sort = CheckSort(service:service,reversed:service != nil && sort.service == service && !sort.reversed)
        if running { frozenOrder = sort.ordered(targets,scores:scores,results:results) }
    }

    func resetScores() {
        scores.removeAll(keepingCapacity:true)
        for (key,value) in results where services.contains(key.service) && value.verdict.status.countsAsAccessible {
            if let target = key.target { scores[target,default:0] += 1 }
        }
    }
}
