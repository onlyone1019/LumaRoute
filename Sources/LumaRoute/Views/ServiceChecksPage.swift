import SwiftUI
import LumaRouteCore

struct ServiceChecksPage: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var model: ServiceCheckManager
    @State private var routing = false
    @State private var choosing = false

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            PageHeader(title:L10n.t("check.title")) {
                Button(L10n.t("nm.smart")) { routing = true }.disabled(model.running)
                LumaSegmentedControl(L10n.t("check.title"),selection:$model.comparing,options:[
                    .init(L10n.t("check.route"),value:false), .init(L10n.t("check.compare"),value:true)
                ]).disabled(model.running)
            }
            let summary = RouteSummary(category:model.category,results:model.results)
            HStack(spacing:10) {
                if model.comparing {
                    Button(L10n.t("check.choose")) { choosing = true }.disabled(model.running)
                    Text(L10n.f("check.count",model.targets.count,model.services.count,model.count))
                } else {
                    routeInfo(summary)
                }
                Spacer(minLength:4)
                if model.running {
                    Button(L10n.t("check.stop")) { model.cancel() }.disabled(model.stopped)
                } else {
                    Button(model.comparing ? L10n.t("check.start") : L10n.t("check.all")) {
                        model.start(store)
                    }.buttonStyle(.borderedProminent)
                        .disabled(!store.coreReady || store.busy || model.count == 0)
                }
            }.font(.system(size:13))
            progress
            if model.comparing {
                comparison
            } else {
                CheckRouteGrid(model:model,summary:summary)
            }
        }
        .onAppear { model.refresh(store) }
        .sheet(isPresented:$routing) { SmartSheet(checks:model,model:store.management) }
        .sheet(isPresented:$choosing) {
            ProbeSelectionSheet(model:model,chosen:Set(model.targets),services:model.services)
        }
    }

    @ViewBuilder private func routeInfo(_ summary:RouteSummary) -> some View {
        if let time = summary.latest {
            let label = summary.primary.map { L10n.f("check.primary",L10n.displayGroupName($0)) }
                ?? L10n.t(summary.hasTrace ? "check.multiple" : "check.status.unconfirmed")
            Text(label).lineLimit(1).truncationMode(.middle).help(label)
            Text(time,style:.time).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .help(L10n.t("check.latest"))
            Image(systemName:"info.circle").foregroundStyle(.secondary)
                .help(L10n.t("check.scope")).accessibilityLabel(L10n.t("check.scope"))
        } else {
            Text(L10n.t("check.scope")).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }
    }

    @ViewBuilder private var progress: some View {
        Group {
            if model.cleanupFailed {
                Text(L10n.t("check.cleanup")).foregroundStyle(.red)
            } else if !store.coreReady {
                Text(L10n.t("check.offline")).foregroundStyle(.orange)
            } else if model.total > 0 && (model.running || model.stopped) {
                HStack(spacing:10) {
                    if model.single { Text(L10n.t("check.retest")) }
                    Text(L10n.t(model.stopped ? "check.stopped" : "check.running"))
                    Text(L10n.f("check.progress",model.completed,model.total)).monospacedDigit()
                    if !model.stopped {
                        ProgressView(value:Double(model.completed),total:Double(model.total)).progressViewStyle(.linear)
                    }
                }.foregroundStyle(.secondary)
            }
        }.font(.system(size:12))
    }

    @ViewBuilder private var comparison: some View {
        if model.targets.isEmpty {
            EmptyMessage(icon:"checkmark.shield",title:L10n.t("check.empty"),detail:L10n.t("check.chooseHint"))
        } else {
            let rows = model.visibleTargets
            HStack(spacing:10) {
                SearchField(placeholder:L10n.t("check.search"),text:$model.filters.search)
                LumaPicker(L10n.t("check.services"),selection:$model.filters.service,
                           value:model.filters.service?.title ?? L10n.t("check.anyService")) {
                    Text(L10n.t("check.anyService")).tag(ServiceCheck?.none)
                    ForEach(model.selectedServices) { Text($0.title).tag(Optional($0)) }
                }.frame(width:168)
                LumaPicker(L10n.t("check.state"),selection:$model.filters.status,
                           value:model.filters.status?.title ?? L10n.t("check.anyState")) {
                    Text(L10n.t("check.anyState")).tag(ServiceCheck.Status?.none)
                    ForEach(ServiceCheck.Status.allCases,id:\.self) { Text($0.title).tag(Optional($0)) }
                }.frame(width:168)
            }
            HStack {
                Text(L10n.f("check.found",rows.count))
                Spacer()
                if model.filters != CheckFilters() {
                    Button(L10n.t("check.resetFilters")) { model.filters = CheckFilters() }.buttonStyle(.link)
                }
            }.font(.system(size:12)).foregroundStyle(.secondary)
            if rows.isEmpty {
                EmptyMessage(icon:"magnifyingglass",title:L10n.t("check.noMatches"),detail:L10n.t("check.resetFilters"))
            } else {
                CheckMatrix(store:store,model:model,rows:rows,columns:model.visibleServices)
                    .background(LumaPalette.card).clipShape(RoundedRectangle(cornerRadius:LumaPalette.cardRadius))
            }
        }
    }
}
