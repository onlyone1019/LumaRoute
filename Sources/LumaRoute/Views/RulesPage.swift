import SwiftUI
import LumaRouteCore

struct RulesPage:View {
    @EnvironmentObject var store:AppStore
    @State private var draft:[CustomRule]=[]
    @State private var lastSyncedRules:[CustomRule]=[]
    @State private var search=""
    @State private var tab="custom"
    @State private var addAppTrigger=0
    @State private var addProviderTrigger=0
    @State private var initialized=false
    private var hasUnsavedCustomRules:Bool { draft != lastSyncedRules }
    private var scopeSubtitle:String {
        if store.activeProfile == nil { return "启用订阅后可配置规则" }
        return store.isComposition
            ? "当前组合独立生效"
            : "自定义规则全局共享 · 规则订阅按配置保存"
    }
    var body:some View {
        VStack(spacing:16) {
            PageHeader(title:"规则",subtitle:scopeSubtitle) {
                if tab == "custom" {
                    Button("添加规则") { draft.append(CustomRule()); tab="custom" }.buttonStyle(.borderedProminent)
                } else if tab == "apps" {
                    Button("添加应用") { addAppTrigger += 1 }
                        .buttonStyle(.borderedProminent).disabled(store.busy || store.activeProfile == nil)
                } else if tab == "providers" {
                    Button("更新全部规则集") { store.perform("正在更新全部规则集…") { try await store.updateAllRuleSubscriptions() } }
                        .disabled(store.busy || store.currentRuleSubscriptions.isEmpty)
                    Button("添加规则订阅") { addProviderTrigger += 1 }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.busy || store.database.activeProfileID == nil || store.currentRuleSubscriptions.count >= RuleCatalogEntry.all.count)
                }
            }
            HStack(spacing:12) {
                SearchField(placeholder:"搜索域名、IP、应用或策略",text:$search)
                Picker("规则分类",selection:$tab) { Text("自定义规则").tag("custom"); Text("应用分流").tag("apps"); Text("规则订阅").tag("providers"); Text("生效规则").tag("live") }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if tab != "custom" && hasUnsavedCustomRules {
                HStack(spacing:10) {
                    Image(systemName:"exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text("「自定义规则」还有未应用的修改").font(.system(size:12))
                    Spacer()
                    Button("返回应用") { tab = "custom" }
                }.padding(.horizontal,14).padding(.vertical,8)
                    .background(Color.orange.opacity(0.10),in:RoundedRectangle(cornerRadius:10,style:.continuous))
            }
            if tab == "custom" { custom }
            else if tab == "apps" { ApplicationRoutingView(search:search,addTrigger:addAppTrigger) }
            else if tab == "providers" { RuleSubscriptionsView(search:search,addTrigger:addProviderTrigger) }
            else { live }
        }.onAppear {
            if !initialized {
                draft = store.currentCustomRules
                lastSyncedRules = store.currentCustomRules
                initialized = true
            }
        }
         .onChange(of:store.database.activeProfileID) { _,_ in
             draft = store.currentCustomRules
             lastSyncedRules = store.currentCustomRules
         }
         .onChange(of:store.currentCustomRules) { _,rules in
             if draft == lastSyncedRules {
                 draft = rules
             } else {
                 draft = mergeExternalRules(rules,previous:lastSyncedRules,draft:draft)
             }
             lastSyncedRules = rules
         }
    }
    private func mergeExternalRules(_ latest:[CustomRule],previous:[CustomRule],draft:[CustomRule]) -> [CustomRule] {
        let previousByID = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        let latestByID = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
        let draftIDs = Set(draft.map(\.id))
        var merged: [CustomRule] = []
        for item in draft {
            if let old = previousByID[item.id] {
                if item == old {
                    if let updated = latestByID[item.id] { merged.append(updated) }
                } else {
                    merged.append(item)
                }
            } else {
                merged.append(item)
            }
        }
        let addedExternally = latest.filter { previousByID[$0.id] == nil && !draftIDs.contains($0.id) }
        return addedExternally + merged
    }
    private func payloadPlaceholder(for type: String) -> String {
        switch type {
        case "DOMAIN": return "例如 example.com"
        case "DOMAIN-SUFFIX": return "例如 google.com（含子域名）"
        case "DOMAIN-KEYWORD": return "例如 openai"
        case "IP-CIDR": return "例如 192.168.1.0/24"
        case "IP-CIDR6": return "例如 2001:db8::/32"
        case "GEOIP": return "例如 CN 或 LAN"
        case "GEOSITE": return "例如 cn 或 google"
        case "PROCESS-NAME": return "例如 curl 或 Telegram"
        case "PROCESS-PATH": return "例如 /Applications/App.app/Contents/MacOS/App"
        default: return "匹配内容"
        }
    }
    private var custom:some View {
        VStack(spacing:14) {
            HStack(spacing:8) { Text("启用").frame(width:30); Text("类型").frame(width:140,alignment:.leading); Text("匹配内容").frame(maxWidth:.infinity,alignment:.leading); Text("目标策略").frame(width:200,alignment:.leading); Spacer().frame(width:90) }
                .font(.system(size:12)).foregroundStyle(.secondary).padding(.horizontal,14)
            // Native List treats clicks outside the text glyphs as row selection.
            // A scrolling stack lets the whole text field accept editing clicks.
            ScrollView {
                LazyVStack(spacing:6) {
                    ForEach($draft) { $rule in
                        if search.isEmpty || rule.payload.localizedCaseInsensitiveContains(search) || rule.target.localizedCaseInsensitiveContains(search) || rule.type.localizedCaseInsensitiveContains(search) {
                            HStack(spacing:8) {
                                Toggle("启用规则",isOn:$rule.enabled).labelsHidden().toggleStyle(.checkbox).frame(width:30)
                                LumaPicker("规则类型",selection:$rule.type,value:CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type) {
                                    Text("域名").tag("DOMAIN"); Text("域名后缀").tag("DOMAIN-SUFFIX"); Text("域名关键词").tag("DOMAIN-KEYWORD"); Text("IP 网段").tag("IP-CIDR"); Text("IPv6 网段").tag("IP-CIDR6"); Text("国家/地区 IP (GEOIP)").tag("GEOIP"); Text("域名集合 (GEOSITE)").tag("GEOSITE"); Text("进程名称").tag("PROCESS-NAME"); Text("进程路径").tag("PROCESS-PATH")
                                }.frame(width:140)
                                TextField(payloadPlaceholder(for:rule.type),text:$rule.payload).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("规则匹配内容")
                                LumaPicker("目标策略",selection:$rule.target,value:store.routingTargets.first { $0.name == rule.target }?.label ?? rule.target) {
                                    ForEach(store.routingTargets,id:\.name) { Text($0.label).tag($0.name) }
                                    if !store.routingTargets.contains(where:{$0.name == rule.target}) { Text("已失效："+rule.target).tag(rule.target) }
                                }.frame(width:200)
                                RuleOrderButtons(canMoveUp:search.isEmpty && draft.first?.id != rule.id,canMoveDown:search.isEmpty && draft.last?.id != rule.id,moveUp:{ moveRule(rule.id,direction:-1) },moveDown:{ moveRule(rule.id,direction:1) })
                                Button { draft.removeAll { $0.id==rule.id } } label:{ Image(systemName:"trash").frame(width:28,height:LumaControl.height) }.buttonStyle(.borderless).help("删除规则").accessibilityLabel("删除规则")
                            }.padding(.horizontal,14).padding(.vertical,8)
                            .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                        }
                    }
                }.padding(.vertical,3)
            }
                .overlay {
                    if draft.isEmpty { EmptyMessage(icon:"list.bullet.rectangle",title:"暂无自定义规则",detail:"使用“添加规则”创建规则；订阅规则仍会正常生效。") }
                }
            orderPanel
            HStack(spacing:8) {
                Text(hasUnsavedCustomRules ? "有未应用的修改":"修改已应用").font(.system(size:12)).foregroundStyle(hasUnsavedCustomRules ? .orange : .secondary)
                Spacer(); Button("撤销") { draft=store.currentCustomRules }.disabled(store.busy || !hasUnsavedCustomRules)
                Button("应用更改") { let rules=draft; store.perform("正在应用自定义规则…") { try await store.applyRules(rules) } }.buttonStyle(.borderedProminent).disabled(store.busy || !hasUnsavedCustomRules)
            }
        }
    }
    private var orderPanel:some View {
        let steps = store.isComposition ? ["自定义规则","规则订阅","内置国内直连 (LAN/CN)","主代理"]:["自定义规则","优先规则订阅","机场原规则","补充规则订阅","机场兜底规则"]
        return Panel {
            VStack(alignment:.leading,spacing:12) {
                Text("规则执行顺序").font(.system(size:14,weight:.semibold))
                FlowLayout(spacing:6) {
                    ForEach(Array(steps.enumerated()),id:\.offset) { index,step in
                        HStack(spacing:6) {
                            if index > 0 { Image(systemName:"chevron.right").font(.system(size:10,weight:.bold)).foregroundStyle(.tertiary) }
                            Text(step).font(.system(size:12,weight:.medium)).padding(.horizontal,10).padding(.vertical,5).background(LumaPalette.tile,in:Capsule())
                        }
                    }
                }
                Text(store.isComposition
                     ? "首个匹配生效。组合配置中，自定义规则与规则订阅均在内置国内直连之前匹配，未命中时兜底走主代理。"
                     : "首个匹配生效。规则订阅默认只在机场原规则未匹配时补充；自定义规则和规则订阅会在机场更新后保留。").font(.system(size:12)).foregroundStyle(.secondary)
            }
        }
    }
    private var live:some View {
        LiveRulesTableView(rows:store.liveRules.filter { search.isEmpty || $0.payload.localizedCaseInsensitiveContains(search) || $0.proxy.localizedCaseInsensitiveContains(search) })
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
    }
    func moveRule(_ id:UUID,direction:Int) {
        guard let index=draft.firstIndex(where:{$0.id == id}),draft.indices.contains(index+direction) else { return }
        draft.swapAt(index,index+direction)
    }
}
