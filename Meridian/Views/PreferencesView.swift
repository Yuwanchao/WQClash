import SwiftUI
import MeridianCore

struct PreferencesView: View {
    @Bindable var store: AppStore
    @State private var port = ""
    @State private var portIssue: String?
    private var portChanged: Bool { port != String(store.proxyPort) }
    private var portBusy: Bool { store.busy || store.switching || store.profileBusy }

    private func savePort(closeAfter: Bool = false) {
        guard !portBusy, store.pendingPort == nil else { return }
        store.settingsTab = .network
        portIssue = nil
        store.issue = nil
        do {
            let value = try LocalEndpoint.parse(port)
            try store.applyPort(value, closeAfter: closeAfter)
            port = String(value)
        } catch MeridianError.occupied(let target) {
            store.inspectPort(target, intent:.apply(closeAfter:closeAfter))
        } catch {
            portIssue = error.localizedDescription
        }
    }

    var body: some View {
        VStack(spacing:0) {
            if let request = store.portConflict {
                PortConflictView(request:request, canApply:!portBusy) {
                    store.portConflict = nil
                } onApply: {
                    store.portConflict = nil
                    port = String(request.port)
                    switch request.intent {
                    case .inspect: break
                    case .apply(let closeAfter): savePort(closeAfter:closeAfter)
                    case .start(let id, let useSystemProxy):
                        store.launchLive(profile:id, useSystemProxy:useSystemProxy)
                    }
                } onWait: { initial in
                    port = String(store.proxyPort)
                    store.waitForPort(request.port,initial:initial,intent:request.intent)
                }
                .id(request.id)
            } else {
                form
            }
        }
        .onAppear {
            port = String(store.proxyPort)
            if store.portConflict != nil { store.settingsTab = .network }
        }
        .onDisappear {
            store.portConflict = nil
            store.originTask?.cancel()
            store.detectedOrigin = nil
        }
        .onChange(of:store.proxyPort) { _, value in port = String(value) }
    }

    private var form: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:9) {
                MeridianMark().frame(width:26,height:26)
                Text("WQClash 设置").font(.ui(17,.semibold))
                Spacer()
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "WQClash")
                    .font(.telemetry(12)).foregroundStyle(P.inkTertiary)
            }
            SlidingPill(items:SettingsTab.allCases,selected:store.settingsTab,label:{ $0.rawValue },
                        height:30,itemWidth:116) { store.settingsTab = $0 }
                .frame(maxWidth:.infinity)
                .accessibilityIdentifier("settings.tab")
            Group {
                switch store.settingsTab {
                case .general: general
                case .network: network
                }
            }
            .frame(maxWidth: .infinity, minHeight: 506, maxHeight: 506, alignment: .top)
            if let error = store.issue {
                Text(error).foregroundStyle(P.roseInk).fixedSize(horizontal:false,vertical:true)
                    .announceStatus(error, priority: .alert)
            }
            HStack {
                Button("管理订阅") { store.issue = nil; store.sheet = nil; store.navigate(.subscriptions) }
                    .buttonStyle(OutlineAction())
                Spacer()
                if portChanged {
                    Button("放弃修改") {
                        port = String(store.proxyPort)
                        store.issue = nil
                    }.buttonStyle(OutlineAction()).disabled(portBusy)
                }
                Button(portChanged ? "应用并完成" : "完成") {
                    if portChanged { savePort(closeAfter: true) }
                    else { store.issue = nil; store.sheet = nil }
                }
                .buttonStyle(OutlineAction(filled: true)).keyboardShortcut(.defaultAction)
                .disabled(portChanged && portBusy)
            }
        }
        .font(.ui(12)).padding(24).frame(width:520)
        .alert("确认出发城市", isPresented: Binding(
            get: { store.detectedOrigin != nil },
            set: { if !$0 { store.detectedOrigin = nil } }
        ), presenting: store.detectedOrigin) { city in
            Button("使用\(city.name)") { store.origin = city }
            Button("保留\(store.origin.name)", role: .cancel) {}
        } message: { city in
            Text("公网 IP 对应「\(city.name)」。VPN、TUN 或路由器代理可能改变识别结果。如果与你所在的城市不符，请保留当前起点并手动选择。")
        }
        .onExitCommand { store.issue = nil; store.sheet = nil }
    }

    private var updateStatusSubtitle: String {
        switch store.updateStatus {
        case .idle:
            return "当前 v\(store.currentAppVersion)（Build \(store.currentAppBuild)）· 发现新版后自动后台下载并经 Ed25519 验签，就绪后再提示重启。"
        case .checking:
            return "正在连接 GitHub Releases 检查最新版本…"
        case .downloading(let manifest, let progress, _):
            let pct = Int((progress * 100).rounded())
            return "发现 v\(manifest.version)，正在后台静默准备（\(pct)%）…"
        case .ready(let staged):
            return "新版本 v\(staged.manifest.version)（Build \(staged.manifest.build)）已下载并通过 Ed25519 签名校验，随时可切换。"
        case .installing(let manifest):
            return "正在归还系统代理并切换至 v\(manifest.version)…"
        case .upToDate(let checkedAt):
            let fmt = checkedAt.formatted(.dateTime.hour().minute())
            return "当前 v\(store.currentAppVersion) 已是最新版本（\(fmt) 检查 · 源 \(store.updateRepository)）。"
        case .failed(let reason):
            return reason
        }
    }

    private var general: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Label("外观",systemImage:"circle.lefthalf.filled").font(.ui(13,.medium))
                Spacer()
                SlidingPill(items:Theme.allCases,selected:store.theme,label:{ $0.title },
                            height:30,itemWidth:87) { store.theme = $0 }
            }
            Hairline()
            HStack {
                Label("全局聚光灯",systemImage:"magnifyingglass").font(.ui(13,.medium))
                Spacer()
                SlidingPill(items:SpotlightPreset.allCases,selected:store.shortcutPreset,label:{ $0.title },
                            height:30,itemWidth:71) { store.setGlobalShortcut(store.shortcutGlobal,preset:$0) }
                ToggleCapsule(enabled:store.shortcutGlobal,title:"") { store.setGlobalShortcut(!store.shortcutGlobal) }
                    .accessibilityLabel("全局聚光灯").accessibilityIdentifier("settings.globalShortcut")
            }
            Text("应用内使用 ⌘K。开启后，在其他应用中按 \(store.shortcutPreset.title) 可唤起 WQClash。")
                .foregroundStyle(P.inkSecondary)
            Hairline()
            HStack {
                Label("出发城市",systemImage:"mappin.and.ellipse").font(.ui(13,.medium))
                Spacer()
                Picker("出发城市",selection:Binding(get:{store.origin},set:{store.origin = $0})) {
                    if !OriginCity.presets.contains(store.origin) {
                        Text(store.origin.name).tag(store.origin)
                    }
                    ForEach(OriginCity.presets) { city in Text(city.name).tag(city) }
                }.labelsHidden().pickerStyle(.menu).frame(width:120).accessibilityIdentifier("settings.origin")
                    .disabled(store.locatingOrigin)
                Button(store.locatingOrigin ? "识别中…" : "自动识别") { store.detectOrigin() }
                    .buttonStyle(OutlineAction(height:27)).disabled(store.locatingOrigin)
                    .accessibilityIdentifier("settings.detectOrigin")
            }
            Text("仅在点击时直连 IPPure，服务方可见公网 IP。VPN 可能影响结果，确认后才会更改起点。")
                .foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
            Hairline()
            HStack(spacing: 10) {
                Label("自动静默更新", systemImage: "arrow.triangle.2.circlepath.circle").font(.ui(13, .medium))
                Spacer()
                if case .ready(let staged) = store.updateStatus {
                    Button("重启切换 v\(staged.manifest.version)") {
                        store.applyStagedUpdate(staged)
                    }
                    .buttonStyle(OutlineAction(filled: true, height: 27))
                    .accessibilityIdentifier("settings.applyUpdate")
                } else {
                    if store.updateStatus.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button(store.updateStatus.isBusy ? "准备中…" : "检查更新") {
                        store.checkForUpdates(manual: true)
                    }
                    .buttonStyle(OutlineAction(height: 27))
                    .disabled(store.updateStatus.isBusy)
                    .accessibilityIdentifier("settings.checkUpdate")
                }
                ToggleCapsule(enabled: store.automaticUpdates, title: "") {
                    store.automaticUpdates.toggle()
                }
                .accessibilityLabel("自动静默更新")
                .accessibilityIdentifier("settings.autoUpdate")
            }
            Text(updateStatusSubtitle)
                .foregroundStyle(
                    {
                        if case .failed = store.updateStatus { return P.coralInk }
                        if case .ready = store.updateStatus { return P.jadeInk }
                        return P.inkSecondary
                    }()
                )
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Hairline()
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .foregroundStyle(P.jadeInk)
                Text("所有订阅链接与覆写配置均以 0600 权限离线保存在本机沙盒中。")
                    .font(.ui(11.3))
                    .foregroundStyle(P.inkTertiary)
                Spacer(minLength: 0)
            }
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).meridianGlass(.deckCard,cornerRadius:17)
    }

    private var network: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("数据来源",systemImage:"waveform.path.ecg").font(.ui(13,.medium))
                Spacer()
                if store.switching { ProgressView().controlSize(.small) }
                SlidingPill(items:Source.allCases,selected:store.apiSource,label:{ $0.rawValue },
                            height:30,itemWidth:88,onSelect:store.switchSource)
                    .disabled(store.switching || store.busy || store.profileBusy)
                    .accessibilityIdentifier("settings.source")
            }
            sourceStatus
            Hairline()
            portEditor
            Hairline()
            HStack {
                Label("系统代理",systemImage:"network").font(.ui(13,.medium))
                Spacer()
                Text(store.usesSubscription ? store.accessLabel : "启用订阅后可用").foregroundStyle(P.inkSecondary)
                Group {
                    if !store.proxyStatus.managed && store.canAdoptSystemProxy {
                        Button("接管系统代理", action: store.toggleAccess).buttonStyle(OutlineAction(filled: true, height: 25))
                    } else {
                        ToggleCapsule(enabled: store.proxyStatus.connected || store.proxyPaused, title: "", action: store.toggleAccess)
                            .accessibilityLabel("系统代理")
                    }
                }
                .accessibilityIdentifier("settings.systemProxy").disabled(!store.usesSubscription || portBusy)
            }
            if store.usesSubscription {
                Text(store.accessHint).foregroundStyle(store.proxyStatus.interruption == nil ? P.inkSecondary : P.coralInk)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if store.proxyStatus.hasDeferredRestore {
                Label("已保留其他网络位置的设置，回到原位置后再恢复。",systemImage:"clock.arrow.circlepath")
                    .font(.ui(11.5)).foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("settings.deferredProxy")
            }
            HStack {
                Label("代理被清空时自动恢复一次",systemImage:"arrow.clockwise.circle").font(.ui(13,.medium))
                Spacer()
                ToggleCapsule(enabled:store.recoverClearedProxy,title:"") {
                    store.recoverClearedProxy.toggle()
                }.accessibilityLabel("代理被清空时自动恢复一次").accessibilityIdentifier("settings.recoverProxy")
            }
            Text("仅在本次接管的网络上，三个地址均被清空且线路检测通过后恢复。其他代理已接管时不会切回。")
                .foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
            if let event = store.lastProxyEvent {
                HStack(spacing: 6) {
                    Text("最近变化")
                    Text(event.time, format: .dateTime.month().day().hour().minute().second())
                    Text(event.title).fontWeight(.medium)
                }.font(.ui(11.5)).foregroundStyle(P.inkSecondary)
            }
            Hairline()
            HStack {
                Label("自动定位当前出口",systemImage:"location.circle").font(.ui(13,.medium))
                Spacer()
                ToggleCapsule(enabled:store.automaticLocation,title:"") {
                    store.setAutomaticLocation(!store.automaticLocation)
                }.accessibilityLabel("自动定位当前出口").accessibilityIdentifier("settings.autoLocation")
            }
            Text("通过当前节点向 IPPure、IP.SB 或 Net.Coffee 查询出口 IP。上次位置保留 24 小时，备选航点的空心圆仅代表名称预估。")
                .foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .meridianGlass(.deckCard,cornerRadius:17)
    }

    @ViewBuilder private var sourceStatus: some View {
        if store.demo && !store.switching {
            Text("演示数据仅供预览。启用真实订阅后，重启会恢复上次的本机内核，系统代理需手动开启。")
                .foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
        } else {
            HStack(spacing:8) {
                Circle().fill(store.proxyEnabled && !store.switching ? P.jade : P.coral).frame(width:7,height:7)
                VStack(alignment:.leading,spacing:3) {
                    Text(store.currentProfile?.name ?? "正在准备内核").font(.ui(12.5,.medium))
                        .lineLimit(1).truncationMode(.middle).help(store.currentProfile?.name ?? store.liveStatus)
                    Text(store.liveStatus + (store.switching ? "" : " · Mihomo " + store.version))
                        .font(.ui(11.5)).foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer()
                if !store.switching {
                    if store.activeProfileID != nil {
                        Button(store.proxyEnabled ? "停止内核" : "启动内核") { store.toggleProxy() }
                            .buttonStyle(OutlineAction(height:27)).disabled(portBusy)
                            .accessibilityIdentifier("core.toggle")
                    } else {
                        Button("选择订阅") { store.chooseSubscription() }.buttonStyle(OutlineAction(height:27))
                    }
                }
            }
        }
    }

    @ViewBuilder private var portEditor: some View {
        HStack(spacing: 9) {
            Label("本机代理端口", systemImage:"cable.connector").font(.ui(13,.medium))
            Spacer()
            Text("127.0.0.1").font(.telemetry(12)).foregroundStyle(P.inkSecondary)
            TextField("端口", text: $port)
                .font(.telemetry(13)).textFieldStyle(.roundedBorder).frame(width:72)
                .accessibilityLabel("本机代理端口").accessibilityIdentifier("settings.port")
                .onChange(of:port) { _, _ in portIssue = nil }
                .onSubmit {
                    if portChanged { savePort(closeAfter: true) }
                    else { store.issue = nil; store.sheet = nil }
                }
            Button(portChanged ? "应用" : "检测") {
                if portChanged { savePort() }
                else { store.inspectPort(store.proxyPort, intent:.inspect) }
            }.buttonStyle(OutlineAction(height:27)).accessibilityIdentifier("settings.port.apply")
        }
        .disabled(portBusy || store.pendingPort != nil)
        if let pending = store.pendingPort {
            HStack(spacing:9) {
                Image(systemName:"clock.arrow.circlepath").foregroundStyle(P.skyInk)
                VStack(alignment:.leading,spacing:4) {
                    Text(pending.profile == nil
                         ? "后台切换  \(String(store.proxyPort)) → \(String(pending.port))"
                         : "等待启动  \(String(pending.port))")
                        .font(.ui(12,.semibold))
                    Text(pending.progress).foregroundStyle(P.inkSecondary)
                        .lineLimit(2).truncationMode(.middle).help(pending.progress)
                    Text("可关闭设置，空闲后\(pending.intent.whenFree ?? "自动应用")。")
                        .foregroundStyle(P.inkSecondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:0)
                if pending.hasOwner {
                    Button("查看") { store.inspectPort(pending.port,intent:.inspect) }
                        .buttonStyle(OutlineAction(height:27)).accessibilityIdentifier("port.details")
                }
                Button("取消等待") { store.cancelPortWait() }
                    .buttonStyle(OutlineAction(height:27)).accessibilityIdentifier("port.cancelWait")
            }
            .padding(10).washed(.sky,radius:10)
        } else if let portIssue {
            Label(portIssue,systemImage:"exclamationmark.circle.fill")
                .foregroundStyle(P.roseInk).fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("settings.port.error")
                .announceStatus(portIssue, priority: .alert)
        } else {
            Text("HTTP 与 SOCKS5 共用此端口。默认 \(String(LocalEndpoint.defaultPort))，可选 1–65535。检测可查看占用 TCP 和 UDP 的程序。")
                .foregroundStyle(P.inkSecondary).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }
    }
}
