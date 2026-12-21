import SwiftUI
import LumaRouteCore

struct ProbeSelectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: ServiceCheckManager
    @State var chosen: Set<ProbeTarget>
    @State var services: Set<ServiceCheck>
    @State private var search = ""

    private var changed: Bool { chosen != Set(model.targets) || services != model.services }

    private var visible: [ProbeTarget] {
        model.choices.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("check.selection")).font(.title2.bold())
            HStack(alignment:.top,spacing:16) {
                VStack(spacing:10) {
                    header("check.exit",items:visible,selected:$chosen)
                    SearchField(placeholder:L10n.t("check.search"),text:$search)
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(visible) { exit in
                                option(exit.title,value:exit,selected:$chosen)
                                RowDivider()
                            }
                        }.padding(.horizontal,12)
                    }.background(LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius))
                }.frame(maxWidth:.infinity)
                VStack(spacing:10) {
                    header("check.services",items:ServiceCheck.allCases,selected:$services)
                    ScrollView {
                        VStack(spacing:12) {
                            ForEach(ServiceCheck.Category.allCases,id:\.self) { category in
                                SettingsGroup(title:category.title) {
                                    let list = ServiceCheck.allCases.filter { $0.category == category }
                                    ForEach(list) { item in
                                        if item != list.first { RowDivider() }
                                        option(item.title,value:item,selected:$services,service:item)
                                    }
                                }
                            }
                        }
                    }
                }.frame(width:260)
            }.frame(height:352)
            Text(L10n.t("check.chooseHint")).font(.system(size:12)).foregroundStyle(.secondary)
            HStack {
                Text(L10n.f("check.count",chosen.count,services.count,chosen.count*services.count)).font(.system(size:12))
                if changed { Text(L10n.t("rules.unsaved_changes")).font(.system(size:12)).foregroundStyle(.orange) }
                Spacer()
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("action.apply")) {
                    model.choose(model.choices.filter(chosen.contains),services:services)
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!changed || chosen.isEmpty || services.isEmpty || !chosen.isSubset(of:Set(model.choices)))
            }
        }.padding(24).frame(width:680)
        .onChange(of:model.choices) { _,choices in chosen.formIntersection(choices) }
    }

    private func header<T:Hashable>(_ title:String,items:[T],selected:Binding<Set<T>>) -> some View {
        HStack {
            Text(L10n.t(title)).font(.system(size:13,weight:.semibold))
            Spacer()
            Button(L10n.t("check.selectAll")) { selected.wrappedValue.formUnion(items) }
            Button(L10n.t("check.clear")) { selected.wrappedValue.removeAll() }
        }.buttonStyle(.link).font(.system(size:12))
    }

    private func option<T:Hashable>(_ title:String,value:T,selected:Binding<Set<T>>,service:ServiceCheck? = nil) -> some View {
        Toggle(isOn:Binding(get:{ selected.wrappedValue.contains(value) },set:{ enabled in
            if enabled { selected.wrappedValue.insert(value) } else { selected.wrappedValue.remove(value) }
        })) {
            HStack(spacing:7) {
                if let service { CheckServiceIcon(service:service,size:16) }
                Text(title).lineLimit(1).truncationMode(.middle).help(title)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.toggleStyle(.checkbox).font(.system(size:13)).padding(.vertical,8)
    }
}
