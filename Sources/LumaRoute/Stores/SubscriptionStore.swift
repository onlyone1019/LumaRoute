import Foundation
import LumaRouteCore

extension AppStore {
    func saveProfileOptions(
        _ profile: Profile,
        name: String,
        updateHours: Double? = nil,
        userAgent: String = "",
        downloadRoute: SubscriptionDownloadRoute? = nil,
        replacementAddress: String = ""
    ) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 60 else {
            throw LumaError.message(L10n.t("store.sub.invalid_name"))
        }
        guard let index = database.profiles.firstIndex(where: { $0.id == profile.id }),
              database.profiles[index].composition == nil else {
            throw LumaError.message(L10n.t("store.sub.not_found"))
        }
        var next = database
        next.profiles[index].name = trimmedName
        var addresses: [UUID:String] = [:]
        if next.profiles[index].isRemote {
            let agent = try SubscriptionFetcher.normalizedUserAgent(userAgent)
            next.profiles[index].userAgent = agent
            if let updateHours {
                guard updateHours >= 1, updateHours <= 168 else {
                    throw LumaError.message(L10n.t("store.sub.invalid_interval"))
                }
                next.profiles[index].updateHours = updateHours
            }
            if let downloadRoute {
                next.profiles[index].downloadRoute = downloadRoute
            }
            let address = replacementAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            if !address.isEmpty {
                let url = try SubscriptionFetcher.validatedURL(address)
                next.profiles[index].displaySource = SubscriptionFetcher.displayURL(url)
                next.profiles[index].lastError = nil
                addresses[profile.id] = address
            }
        }
        try await store.commitAsync(next, profiles: [:], subscriptionAddresses: addresses)
        database = next
        notice = L10n.t("store.sub.saved")
    }

    func deleteProfile(_ profile: Profile) async throws {
        guard !database.profiles.contains(where: { $0.composition?.profileIDs.contains(profile.id) == true }) else {
            throw LumaError.message(L10n.t("store.sub.in_composition"))
        }
        let previous = database
        let wasActive = previous.activeProfileID == profile.id
        _ = try await store.backupAsync(previous, automatic: true)
        var next = previous
        next.profiles.removeAll { $0.id == profile.id }
        next.groupStrategies?.removeAll { $0.profileID == profile.id }
        next.ruleSubscriptions?.removeAll { $0.profileID == profile.id }
        next.savedChoices.removeValue(forKey: SubscriptionComposition.choiceKey(profile.id))
        next.savedChoices.removeValue(forKey: SubscriptionComposition.choiceKey(profile.id, group: "GLOBAL"))
        var attemptedApply = false
        do {
            if wasActive {
                next.activeProfileID = nil
                next.settings.tun = false
                next.settings.systemProxy = false
                attemptedApply = true
                _ = try await applyConfiguration(
                    settings: next.settings,
                    profileID: nil,
                    configuration: next,
                    persistNodeSources: false,
                    preserveLiveSelection: false
                )
                next.settings = database.settings
            }
            try await store.commitAsync(next, profiles: [:], removingProfiles: [profile.id])
            database = next
            await store.cleanRuleSubscriptionCacheAsync(next)
            notice = wasActive
                ? L10n.f("store.sub.deleted_stopped", profile.name)
                : L10n.f("store.sub.deleted", profile.name)
        } catch {
            database = previous
            if attemptedApply {
                _ = try? await applyConfiguration(configuration: previous)
            }
            throw error
        }
    }
}
