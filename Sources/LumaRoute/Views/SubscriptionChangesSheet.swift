import SwiftUI
import LumaRouteCore

struct SubscriptionChangesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let profile: Profile
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("sub_changes.title")).font(.title2.bold())
            if let change = profile.lastChange {
                Text(profile.name+" · "+change.date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(.secondary)
                Text(change.summary).font(.system(size:14,weight:.semibold))
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        if !change.selectedNodesRemoved.isEmpty { Text(L10n.f("sub_changes.selected_removed", change.selectedNodesRemoved.map(L10n.displayGroupName).joined(separator:", "))).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
                        names(L10n.t("sub_changes.added_nodes"),change.addedNodes)
                        names(L10n.t("sub_changes.removed_nodes"),change.removedNodes)
                        names(L10n.t("sub_changes.changed_nodes"),change.changedNodes)
                        names(L10n.t("sub_changes.added_groups"),change.addedGroups)
                        names(L10n.t("sub_changes.removed_groups"),change.removedGroups)
                        names(L10n.t("sub_changes.changed_providers"),change.changedProviders)
                        if change.containsProviders { Text(L10n.t("sub_changes.providers_note")).font(.system(size:12)).foregroundStyle(.secondary) }
                        if change.uriNamesOnly { Text(L10n.t("sub_changes.uri_note")).font(.system(size:12)).foregroundStyle(.secondary) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(minHeight:200,maxHeight:380)
            }
            HStack { Spacer(); Button(L10n.t("action.close")) { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width:620)
    }
    @ViewBuilder private func names(_ title: String,_ values: [String]) -> some View {
        if !values.isEmpty {
            VStack(alignment:.leading,spacing:5) {
                Text(L10n.f("sub_changes.section_count", title, values.count)).font(.system(size:14,weight:.semibold))
                ForEach(Array(values.prefix(250).enumerated()),id:\.offset) { _,name in Text(L10n.displayGroupName(name)).font(.system(size:13)).textSelection(.enabled) }
                if values.count > 250 { Text(L10n.f("sub_changes.more_items", values.count-250)).foregroundStyle(.secondary) }
            }
        }
    }
}
