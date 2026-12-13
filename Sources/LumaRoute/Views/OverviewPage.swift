import SwiftUI
import LumaRouteCore

struct OverviewPage:View {
    @EnvironmentObject var store:AppStore
    private var leafNode:ProxyNode? {
        var next = store.activeNode
        var visited:Set<String> = []
        while visited.insert(next).inserted,let node = store.proxies[next] {
            if !node.isGroup { return node }
            guard let current = node.now else { return nil }; next = current
        }
        return nil
    }
    private var hasProfile:Bool { store.activeProfile != nil }
    private var canUpdateActive:Bool {
        guard let profile = store.activeProfile else { return false }
        return profile.isRemote || profile.composition != nil
    }
    var body:some View {
        ScrollView {
            VStack(spacing:14) {
                PageHeader(title:L10n.t("nav.overview")) { }
                hero
                HStack(spacing:14) { nodeTile; serviceTile }
                traffic
                maintenance
            }.frame(maxWidth:.infinity)
        }.sheet(isPresented:$store.showingDiagnostics) { NetworkDiagnosticsSheet() }
    }
    private var hero:some View {
        Panel(padding:20) {
            VStack(alignment:.leading,spacing:18) {
                if hasProfile {
                    HStack(spacing:16) {
                        Image(systemName:store.connected ? "checkmark":"network")
                            .font(.system(size:24,weight:.semibold)).foregroundStyle(store.connected ? Color.white:LumaPalette.accent)
                            .frame(width:56,height:56).background(store.connected ? Color.green:LumaPalette.accent.opacity(0.14),in:Circle())
                        VStack(alignment:.leading,spacing:5) {
                            Text(store.recoveryStatus ?? (store.connected ? L10n.t("overview.status.connected") : store.coreReady ? L10n.t("overview.status.core_ready") : L10n.t("status.core_not_ready"))).font(.system(size:20,weight:.semibold))
                            Text(L10n.f("overview.current_profile", store.activeProfile?.name ?? L10n.t("overview.no_subscription"))).font(.system(size:13)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:12)
                        Button { store.toggleConnection() } label: {
                            Label(store.connected ? L10n.t("action.pause_connection") : L10n.t("action.connect"),systemImage:store.connected ? "pause.fill":"play.fill")
                        }.buttonStyle(.borderedProminent).disabled(store.busy || !store.coreReady)
                    }
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:18) {
                            modeControls
                            Spacer(minLength:8)
                            takeoverToggles
                        }
                        VStack(alignment:.leading,spacing:12) {
                            modeControls
                            takeoverToggles
                        }
                    }.font(.system(size:13)).padding(.horizontal,16).padding(.vertical,12)
                        .background(LumaPalette.tile,in:RoundedRectangle(cornerRadius:12,style:.continuous)).disabled(store.busy)
                } else {
                    HStack(spacing:16) {
                        Image(systemName:"tray.and.arrow.down.fill")
                            .font(.system(size:22,weight:.semibold)).foregroundStyle(LumaPalette.accent)
                            .frame(width:56,height:56).background(LumaPalette.accent.opacity(0.14),in:Circle())
                        VStack(alignment:.leading,spacing:5) {
                            Text(store.database.profiles.isEmpty ? L10n.t("overview.onboarding.title") : L10n.t("overview.no_active_profile")).font(.system(size:20,weight:.semibold))
                            Text(store.database.profiles.isEmpty ? L10n.t("overview.onboarding.subtitle") : L10n.t("overview.no_active_profile.subtitle")).font(.system(size:13)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:12)
                        Button {
                            store.page = .subscriptions
                            if store.database.profiles.isEmpty { store.addingSubscription = true }
                        } label: {
                            Label(store.database.profiles.isEmpty ? L10n.t("overview.onboarding.add_first") : L10n.t("overview.go_subscriptions"),systemImage:store.database.profiles.isEmpty ? "plus":"tray.full")
                        }.buttonStyle(.borderedProminent).disabled(store.busy)
                    }
                    HStack(spacing:18) {
                        onboardingStep(number:"1",text:store.database.profiles.isEmpty ? L10n.t("overview.onboarding.step1_import") : L10n.t("overview.onboarding.step1_enable"),done:!store.database.profiles.isEmpty)
                        Image(systemName:"chevron.right").font(.system(size:10,weight:.bold)).foregroundStyle(.tertiary)
                        onboardingStep(number:"2",text:L10n.t("overview.onboarding.step2"),done:store.connected)
                        Spacer(minLength:0)
                    }.font(.system(size:13)).padding(.horizontal,16).padding(.vertical,12)
                        .background(LumaPalette.tile,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                }
            }
        }
    }
    private var modeControls:some View {
        HStack(spacing:12) {
            Text(L10n.t("overview.proxy_mode")).foregroundStyle(.secondary)
            LumaSegmentedControl(
                L10n.t("overview.proxy_mode"),
                selection:Binding(get:{store.database.settings.mode},set:{store.setMode($0)}),
                options:RouteMode.allCases.map { .init($0.label,value:$0) }
            )
        }
    }
    private var takeoverToggles:some View {
        HStack(spacing:18) {
            Toggle(L10n.t("overview.system_proxy"),isOn:Binding(get:{store.database.settings.systemProxy},set:{store.setNetwork(systemProxy:$0)})).toggleStyle(.switch)
            Toggle(L10n.t("overview.tun_mode"),isOn:Binding(get:{store.database.settings.tun},set:{store.setNetwork(tun:$0)})).toggleStyle(.switch)
        }
    }
    private func onboardingStep(number:String,text:String,done:Bool)->some View {
        HStack(spacing:8) {
            Image(systemName:done ? "checkmark.circle.fill":"\(number).circle.fill")
                .foregroundStyle(done ? Color.green:LumaPalette.accent)
            Text(text).foregroundStyle(done ? .secondary:.primary)
        }
    }
    private var nodeTile:some View {
        Panel {
            HStack(spacing:14) {
                IconBadge(icon:"server.rack")
                VStack(alignment:.leading,spacing:5) {
                    Text(L10n.t("overview.current_node")).font(.system(size:12)).foregroundStyle(.secondary)
                    Text(hasProfile ? L10n.displayGroupName(leafNode?.name ?? store.activeNode) : L10n.t("overview.not_configured")).font(.system(size:16,weight:.semibold)).lineLimit(1)
                    HStack(spacing:8) {
                        if let delay = leafNode?.delay { LatencyChip(delay:delay) }
                        Text(hasProfile ? L10n.f("menu.mode.item", store.database.settings.mode.label) : L10n.t("overview.import_to_show")).font(.system(size:12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength:8)
                if hasProfile {
                    if let node = leafNode {
                        Button { store.testNodes([node]) } label: {
                            Image(systemName:"speedometer").font(.system(size:14)).frame(width:28,height:28).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                            .disabled(!store.coreReady || store.testRunning)
                            .help(L10n.t("overview.test_current_node")).accessibilityLabel(L10n.t("overview.test_current_node"))
                    }
                    Button(L10n.t("action.switch")) { store.page = .proxies }
                }
            }.frame(minHeight:64)
        }
    }
    private var serviceTile:some View {
        Panel {
            HStack(spacing:14) {
                IconBadge(icon:"gearshape.fill",tint:store.serviceRunning ? .green:.secondary)
                VStack(alignment:.leading,spacing:5) {
                    Text(L10n.t("overview.background_service")).font(.system(size:12)).foregroundStyle(.secondary)
                    HStack(spacing:7) { StatusDot(active:store.serviceRunning); Text(store.serviceRunning ? L10n.t("status.running") : store.serviceLabel).font(.system(size:16,weight:.semibold)).lineLimit(1) }
                }
                Spacer(minLength:8)
                Button(L10n.t("overview.open_settings")) { store.settingsTab = "网络"; store.page = .settings }
            }.frame(minHeight:64)
        }
    }
    private var traffic:some View {
        Panel(padding:20) {
            HStack(alignment:.top,spacing:28) {
                VStack(alignment:.leading,spacing:20) {
                    Text(L10n.t("overview.live_traffic")).font(.system(size:15,weight:.semibold))
                    rateBlock(L10n.t("traffic.download"),rate:store.traffic.down,total:store.traffic.downTotal ?? 0,color:LumaPalette.accent)
                    rateBlock(L10n.t("traffic.upload"),rate:store.traffic.up,total:store.traffic.upTotal ?? 0,color:LumaPalette.upload)
                }.frame(width:190,alignment:.leading)
                TrafficGraph(samples:store.trafficHistory).frame(height:208)
            }
        }
    }
    private var maintenance:some View {
        Panel {
            VStack(spacing:14) {
                HStack(spacing:14) {
                    IconBadge(icon:"tray.full",size:36)
                    VStack(alignment:.leading,spacing:4) {
                        Text(store.activeProfile?.name ?? L10n.t("overview.add_first_subscription_prompt")).font(.system(size:14,weight:.medium)).lineLimit(1)
                        if let profile = store.activeProfile {
                            HStack(spacing:8) {
                                if let updated = profile.lastUpdated {
                                    Text(L10n.f("overview.updated_at", updated.formatted(date:.abbreviated,time:.shortened)))
                                }
                                if let composition = profile.composition {
                                    Text(L10n.f("overview.composed_count", composition.profileIDs.count))
                                } else if let usage = profile.usage {
                                    Text(L10n.f("overview.used_bytes", Format.bytes(usage.usedBytes)+(usage.total.map { " / "+Format.bytes($0) } ?? "")))
                                        .monospacedDigit()
                                    if let expire = usage.expire {
                                        Text(L10n.f("overview.expires_at", expire.formatted(date:.abbreviated,time:.omitted)))
                                    }
                                }
                            }.font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                            if let fraction = profile.usage?.usedFraction {
                                UsageBar(fraction:fraction).frame(maxWidth:240)
                            }
                        }
                    }
                    Spacer()
                    if canUpdateActive {
                        Button(L10n.t("overview.update_subscription")) { store.perform(L10n.t("busy.updating_active_subscription")) { try await store.updateActiveSubscriptions() } }.disabled(store.busy)
                    } else {
                        Button(hasProfile ? L10n.t("overview.manage_subscriptions") : L10n.t("overview.add_subscription")) {
                            store.page = .subscriptions
                            if !hasProfile { store.addingSubscription = true }
                        }.disabled(store.busy)
                    }
                }
                RowDivider()
                HStack(spacing:14) {
                    IconBadge(icon:"checkmark.shield",size:36,tint:store.coreReady ? .green:.secondary)
                    VStack(alignment:.leading,spacing:2) {
                        Text(L10n.t("overview.network_check")).font(.system(size:14,weight:.medium))
                        Text(store.coreReady ? L10n.t("overview.core_reachable") : L10n.t("status.core_not_ready")).font(.system(size:12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.t("overview.recheck")) { Task { await store.recheck() } }
                    Button(L10n.t("action.network_diagnostics")) { store.showingDiagnostics = true }.disabled(store.busy)
                }
            }
        }
    }
    private func rateBlock(_ title:String,rate:Int64,total:Int64,color:Color)->some View {
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:6) { Circle().fill(color).frame(width:8,height:8); Text(title).font(.system(size:12)).foregroundStyle(.secondary) }
            RateText(text:Format.rate(rate))
            Text(L10n.f("traffic.session_total", Format.bytes(total))).font(.system(size:12)).foregroundStyle(.secondary)
        }
    }
}

/// Large number with a small unit, split at the first space of the formatted rate.
private struct RateText:View {
    var text:String
    var body:some View {
        let split = text.firstIndex(where:{ $0.isWhitespace })
        HStack(alignment:.firstTextBaseline,spacing:4) {
            Text(split.map { String(text[..<$0]) } ?? text).font(.system(size:28,weight:.semibold)).monospacedDigit()
            Text(split.map { String(text[text.index(after:$0)...]) } ?? "").font(.system(size:13,weight:.medium)).foregroundStyle(.secondary)
        }
    }
}
