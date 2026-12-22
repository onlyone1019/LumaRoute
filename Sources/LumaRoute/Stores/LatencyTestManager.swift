import Foundation
import LumaRouteCore

// Keep a named result: the tuple variant crashes TaskGroup completion in the
// Release AppStore regression on the current toolchain (check_latency_batch.py).
private struct NodeTestResult: Sendable {
    let name: String
    let delay: Int?
    let error: String?
}

@MainActor
final class LatencyTestManager {
    var testGeneration = UUID()

    func testNodes(_ app: AppStore, _ nodes: [ProxyNode]) {
        app.testTask?.cancel(); app.testProgress = 0; app.testTotal = nodes.count; app.nodeErrors = [:]
        let generation = UUID(); self.testGeneration = generation; app.testRunning = !nodes.isEmpty
        let client = app.api; let settings = app.database.settings
        app.testTask = Task {
            defer { if self.testGeneration == generation { app.testRunning = false; app.testTask = nil } }
            var changes: [String:ProxyNode] = [:]
            var lastPublication = ContinuousClock.now
            @MainActor func publish() {
                guard !changes.isEmpty, self.testGeneration == generation else { return }
                app.management.measure(changes)
                app.runtime.proxies.merge(changes) { _, updated in updated }
                app.menuStateDidChange.send()
                changes.removeAll(keepingCapacity:true)
                lastPublication = .now
            }
            await withTaskGroup(of:NodeTestResult.self) { group in
                var iterator = nodes.makeIterator()
                func enqueue(_ node: ProxyNode) {
                    group.addTask {
                        do { return NodeTestResult(name:node.name,delay:try await client.latency(node:node,testURL:settings.testURL,timeout:settings.testTimeout),error:nil) }
                        catch { return NodeTestResult(name:node.name,delay:nil,error:Redactor.clean(error.localizedDescription)) }
                    }
                }
                for _ in 0..<max(1,min(settings.testConcurrency,16)) { if let node = iterator.next() { enqueue(node) } }
                while let result = await group.next() {
                    if Task.isCancelled || self.testGeneration != generation { group.cancelAll(); break }
                    app.testProgress += 1
                    if let failure = result.error { app.nodeErrors[result.name] = failure }
                    if var node = app.proxies[result.name] {
                        node.alive = result.delay != nil
                        node.history = Array(((node.history ?? []) + [DelaySample(time:Date().ISO8601Format(),delay:result.delay ?? 0)]).suffix(10))
                        changes[result.name] = node
                        if lastPublication.duration(to:.now) >= .milliseconds(100) { publish() }
                    }
                    if let node = iterator.next() { enqueue(node) }
                }
            }
            if self.testGeneration == generation { publish(); await app.refresh() }
        }
    }
    func cancelTests(_ app: AppStore) { app.testTask?.cancel(); app.testTask = nil; app.testRunning = false; self.testGeneration = UUID() }
}
