import Foundation

/// Resolve a frozen UI snapshot and compose subscriptions away from MainActor.
public actor ConfigurationLoader {
    private let nodeSourceDecoder: URL?
    private struct ProviderBatch {
        let sourceDigest: String
        let updates: [SingleGroupNodeSources.Update]
        let stale: [String]
        let nextCheck: Date?
        let files: [String:Data]
        let retainedKeys: Set<String>
        let draftID: UUID?
    }
    private var providerBatches: [UUID:ProviderBatch] = [:]
    private var providerChecks: [UUID:Date] = [:]
    private var importedFiles: [UUID:[String:Data]] = [:]
    public init(nodeSourceDecoder: URL? = nil) { self.nodeSourceDecoder = nodeSourceDecoder }

    public func source(_ id: UUID? = nil,configuration: AppDatabase,store: LocalStore,overrides: [UUID:String] = [:],providerRefresh: NodeSourceRefresh = .cached,localProxyPort: Int? = nil,nodeSourceDraftID: UUID? = nil,nodeSourceOperationID: UUID? = nil) async throws -> String? {
        try Task.checkCancellation()
        guard let id = id ?? configuration.activeProfileID else { return nil }
        let profile = configuration.profiles.first { $0.id == id }
        let result: String
        if let composition = profile?.composition {
            var contents: [UUID:String] = [:]
            for member in composition.profileIDs {
                try Task.checkCancellation()
                contents[member] = try overrides[member] ?? store.profileContent(member)
            }
            if composition.mode == .singleGroup {
                return try await singleGroup(id,composition:composition,configuration:configuration,contents:contents,
                    chains:profile?.proxyChains ?? [],store:store,refresh:providerRefresh,localProxyPort:localProxyPort,draftID:nodeSourceDraftID,operationID:nodeSourceOperationID)
            }
            result = try CompositionComposer.compose(composition,profiles:configuration.profiles,contents:contents,settings:configuration.settings,additionalTargets:(profile?.proxyChains ?? []).filter(\.enabled).map(\.groupName))
        } else { result = try overrides[id] ?? store.profileContent(id) }
        try Task.checkCancellation()
        return try ProxyChainComposer.compose(source:result,chains:profile?.proxyChains ?? [],settings:configuration.settings)
    }

    private func singleGroup(
        _ id: UUID,composition: SubscriptionComposition,configuration: AppDatabase,contents: [UUID:String],
        chains: [ProxyChain],store: LocalStore,refresh: NodeSourceRefresh,localProxyPort: Int?,draftID: UUID?,operationID: UUID?
    ) async throws -> String {
        try composition.validate(profiles:configuration.profiles)
        var documents: [UUID:[String:Any]] = [:]
        var updates: [SingleGroupNodeSources.Update] = []
        var stale: [String] = []
        var nextCheck: Date?
        var files: [String:Data] = [:]
        var retainedKeys: Set<String> = []
        let preview = Dictionary((draftID.flatMap { providerBatches[$0]?.updates } ?? []).map { ($0.key,$0) },
                                 uniquingKeysWith:{ _,latest in latest })
        for member in composition.profileIDs {
            guard let content = contents[member],let profile = configuration.profiles.first(where:{$0.id == member}) else {
                throw LumaError.message("组合中的订阅缓存不存在，请先更新订阅")
            }
            let parsed = try ConfigComposer.parse(content)
            let pending = draftID.flatMap { importedFiles[$0] } ?? [:]
            for descriptor in NodeSourceDefinition.definitions(in:parsed,profile:profile) {
                guard let key = try descriptor.snapshotKey() else { continue }
                retainedKeys.insert(key)
                if descriptor.type == "file",let data = pending[descriptor.id] { files[key] = data }
            }
            let expanded = try await SingleGroupNodeSources.expand(parsed,profile:profile,composition:composition,
                owner:id,store:store,refresh:refresh,localProxyPort:localProxyPort,decoder:nodeSourceDecoder,importedFiles:pending,preview:preview)
            documents[member] = expanded.document
            updates += expanded.updates
            stale += expanded.stale
            if let date = expanded.nextCheck { nextCheck = min(nextCheck ?? date,date) }
        }
        try Task.checkCancellation()
        let source = try SingleGroupComposer.compose(composition,profiles:configuration.profiles,documents:documents,chains:chains,
            selected:configuration.savedChoices[SingleGroupComposer.choiceKey(id)])
        providerBatches[operationID ?? id] = ProviderBatch(sourceDigest:CoreUpdates.digest(Data(source.utf8)),updates:updates,stale:stale,nextCheck:nextCheck,files:files,retainedKeys:retainedKeys,draftID:draftID)
        return source
    }

    /// Hand validated snapshots back to the caller for the same SQLite commit as its configuration.
    public func takeNodeSources(profileID: UUID,source: String,operationID: UUID? = nil) throws -> (changes:NodeSourceChanges?,stale:[String]) {
        let key = operationID ?? profileID
        guard let batch = providerBatches[key],batch.sourceDigest == CoreUpdates.digest(Data(source.utf8)) else { return (nil,[]) }
        var snapshots = batch.files
        for update in batch.updates {
            snapshots[update.key] = try JSONEncoder().encode(update.snapshot)
        }
        providerChecks[profileID] = batch.nextCheck
        providerBatches.removeValue(forKey:key)
        return (NodeSourceChanges(snapshots:snapshots,retainedKeys:batch.retainedKeys),batch.stale)
    }

    public func discardNodeSourceBatch(_ operationID: UUID) {
        providerBatches.removeValue(forKey:operationID)
    }

    public func nodeSourcesDue(profileID: UUID) -> Bool {
        providerChecks[profileID].map { $0 <= Date() } ?? false
    }

    public func retryNodeSources(profileID: UUID) {
        providerChecks[profileID] = Date().addingTimeInterval(60)
    }

    public func nodeSources(for composition: SubscriptionComposition,profiles: [Profile],store: LocalStore,owner: UUID? = nil) throws -> [SingleGroupNodeSource] {
        try composition.profileIDs.flatMap { member in
            guard let profile = profiles.first(where:{$0.id == member}) else { return [SingleGroupNodeSource]() }
            let document = try ConfigComposer.parse(store.profileContent(member))
            return try NodeSourceDefinition.definitions(in:document,profile:profile).map { definition in
                var info = definition.info
                if info.isFile,let owner,let key = try definition.snapshotKey() {
                    info.hasSavedFile = try store.hasNodeSourceSnapshot(profileID:owner,key:key)
                }
                return info
            }
        }
    }

    public func stageNodeSource(_ url: URL,draftID: UUID,sourceID: String) throws {
        importedFiles[draftID,default:[:]][sourceID] = try SingleGroupNodeSources.readFile(url)
    }

    public func discardNodeSourceDraft(_ draftID: UUID) {
        importedFiles.removeValue(forKey:draftID)
        providerBatches = providerBatches.filter { $0.value.draftID != draftID }
    }

    public func previewSingleGroupOutlets(
        profile: Profile,configuration: AppDatabase,store: LocalStore,localProxyPort: Int?,draftID: UUID
    ) async throws -> [String:String] {
        var snapshot = configuration
        var candidate = profile
        candidate.proxyChains = nil
        snapshot.profiles.removeAll { $0.id == profile.id }
        snapshot.profiles.append(candidate)
        guard let yaml = try await source(candidate.id,configuration:snapshot,store:store,localProxyPort:localProxyPort,nodeSourceDraftID:draftID,nodeSourceOperationID:draftID) else { return [:] }
        return try ConfigComposer.parse(yaml)[SingleGroupComposer.manifestKey] as? [String:String] ?? [:]
    }
}
