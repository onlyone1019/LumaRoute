import SwiftUI
import LumaRouteCore

struct ProfileRow:View {
    @EnvironmentObject var store:AppStore
    @State private var showingOptions = false
    @State private var editingComposition = false
    @State private var showingChanges = false
    @State private var confirmingDelete = false
    var profile:Profile
    private var active:Bool { store.database.activeProfileID == profile.id }
    private var badge:(icon:String,tint:Color) {
        profile.composition != nil ? ("square.stack.3d.up.fill",.indigo):profile.isRemote ? ("link",LumaPalette.accent):("doc.fill",.teal)
    }
    var body:some View {
        Panel(emphasized:active) {
            HStack(alignment:.center,spacing:14) {
                IconBadge(icon:badge.icon,tint:badge.tint)
                info.frame(maxWidth:.infinity,alignment:.leading)
                usage.frame(width:170,alignment:.leading)
                actions
            }
        }
        .sheet(isPresented:$editingComposition) { CompositionSheet(profile:profile,profiles:store.database.profiles,activeID:store.database.activeProfileID) }
        .sheet(isPresented:$showingOptions) { SubscriptionOptionsSheet(profile:profile) }
        .sheet(isPresented:$showingChanges) { SubscriptionChangesSheet(profile:profile) }
        .alert(L10n.f("profile.delete.title", profile.name),isPresented:$confirmingDelete) {
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("action.delete"),role:.destructive) { store.perform { try await store.deleteProfile(profile) } }
        } message: {
            Text(active ? L10n.t("profile.delete.active_message") : L10n.t("profile.delete.message"))
        }
    }
    private var info:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                Text(profile.name).font(.system(size:15,weight:.semibold)).lineLimit(1)
                if active { StatusPill(text:L10n.t("profile.status.active")) }
            }
            Text(profile.displaySource).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
            Text((profile.lastUpdated.map { L10n.f("profile.last_updated", $0.formatted(date:.abbreviated,time:.shortened)) } ?? L10n.t("profile.never_updated"))+(profile.isRemote ? L10n.f("profile.update_interval", profile.updateHours.formatted()) : "")).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(2)
            if profile.composition != nil { Text(L10n.t("profile.composition.subtitle")).font(.system(size:12)).foregroundStyle(.secondary) }
            if profile.userAgent != nil { Label(L10n.t("profile.custom_ua"),systemImage:"slider.horizontal.3").font(.system(size:12)).foregroundStyle(.secondary) }
            if let error=profile.lastError { Label(L10n.f("profile.last_error", error),systemImage:"exclamationmark.triangle.fill").font(.system(size:12)).foregroundStyle(.orange).lineLimit(2) }
            if let change = profile.lastChange {
                Button(L10n.f("profile.view_changes", change.summary)) { showingChanges = true }.buttonStyle(.link).font(.system(size:12))
                if !change.selectedNodesRemoved.isEmpty { Label(L10n.t("profile.selected_removed"),systemImage:"exclamationmark.triangle.fill").font(.system(size:12)).foregroundStyle(.orange) }
            }
        }
    }
    private var usage:some View {
        VStack(alignment:.leading,spacing:7) {
            if let composition = profile.composition {
                Text(L10n.t("profile.composition.members")).font(.system(size:13,weight:.medium))
                Text(store.subscriptionProfiles.filter { composition.profileIDs.contains($0.id) }.map(\.name).joined(separator:", ")).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(2)
            } else if let used=profile.usage {
                Text(L10n.f("profile.used_label", Format.bytes(used.usedBytes)+(used.total.map { " / "+Format.bytes($0) } ?? ""))).font(.system(size:13,weight:.medium)).monospacedDigit()
                if let fraction=used.usedFraction { UsageBar(fraction:fraction) }
                Text(used.expire.map { L10n.f("profile.expires_label", $0.formatted(date:.abbreviated,time:.omitted)) } ?? L10n.t("profile.no_expire")).font(.system(size:12)).foregroundStyle(.secondary)
            } else { Text(L10n.t("profile.no_usage")).font(.system(size:13)).foregroundStyle(.secondary) }
        }
    }
    private var actions:some View {
        HStack(spacing:8) {
            if profile.composition != nil { Button(L10n.t("profile.edit_composition")) { editingComposition = true }.disabled(!store.initialized) }
            if profile.isRemote { Button(L10n.t("settings.maintenance.update")) { store.perform(L10n.f("busy.updating_profile", profile.name)) { try await store.update(profile,refreshMemberSources:true) } } }
            if !active { Button(L10n.t("profile.enable")) { store.perform(L10n.f("busy.switching_profile", profile.name)) { try await store.activate(profile) } }.buttonStyle(.borderedProminent) }
            Menu {
                if profile.isRemote { Button(L10n.t("profile.menu.options")) { showingOptions = true }; Divider() }
                else if profile.composition == nil { Button(L10n.t("profile.menu.rename")) { showingOptions = true }; Divider() }
                Button(L10n.t("action.delete"),role:.destructive) { confirmingDelete = true }
            } label:{ Image(systemName:"ellipsis").frame(width:28,height:28).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L10n.t("action.more"))
        }.fixedSize(horizontal:true,vertical:false).disabled(store.busy)
    }
}
