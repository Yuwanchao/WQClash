import AppKit
import SwiftUI
import MeridianCore

@main enum MeridianEntry {
    static var dataRoot: URL {
        let folder = ProcessInfo.processInfo.environment["MERIDIAN_TEST_DIRECTORY"]
        let base: URL
        if let folder, folder.hasPrefix("/"), folder.contains("/work/") {
            base = URL(fileURLWithPath: folder)
        } else {
            base = .applicationSupportDirectory
        }
        return base.appendingPathComponent("local.meridian.client")
    }

    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--watch-system-proxy", let id = UUID(uuidString: args[2]) {
            SystemProxy.watch(root: dataRoot, id: id)
            return
        }
        MeridianApp.main()
    }
}

struct MeridianApp: App {
    @NSApplicationDelegateAdaptor(MeridianDelegate.self) private var delegate

    var body: some Scene {
        Window("WQClash", id: "meridian") {
            Workspace(store: delegate.store)
                .frame(minWidth: 940, minHeight: 680 - delegate.store.titlebarInset)
                .ignoresSafeArea()
                .preferredColorScheme(delegate.store.theme.scheme)
                .environment(\.meridianThemeScheme, delegate.store.theme.scheme)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    delegate.store.showWindow()
                    delegate.store.checkForUpdates(manual: true)
                }
                .disabled(delegate.store.installingUpdate)
            }
            CommandGroup(replacing: .appSettings) {
                Button("WQClash 设置…") { delegate.store.showWindow(); delegate.store.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("航线") {
                Button("查找…") {
                    delegate.store.showWindow()
                    delegate.store.searchFocusTick &+= 1
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(delegate.store.sheet != nil || [.overview, .subscriptions, .unlock].contains(delegate.store.page))
                Button("聚光灯") { delegate.store.spotlight.toggle(delegate.store) }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(delegate.store.sheet != nil)
                Button("菜单栏速览") {
                    let wasVisible = delegate.store.window?.isVisible == true
                    delegate.store.showWindow()
                    if wasVisible {
                        delegate.store.showQuick.toggle()
                    } else {
                        DispatchQueue.main.async { delegate.store.showQuick = true }
                    }
                }
                .keyboardShortcut("m",modifiers:[.shift,.command])
                .disabled(delegate.store.sheet != nil)
                Button("智能优选") { delegate.store.smartPick() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(delegate.store.sheet != nil)
                Button("更新当前订阅") { delegate.store.refreshCurrentSubscription() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(delegate.store.sheet != nil || delegate.store.profileBusy || delegate.store.switching)
                Button("复制终端代理命令") { delegate.store.copyShellProxyCommand() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.offset) { index, page in
                    Button(page.rawValue) {
                        delegate.store.showWindow()
                        delegate.store.navigate(page)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(delegate.store.sheet != nil)
                }
                Divider()
                ForEach(Theme.allCases) { theme in
                    Button(theme.title) { delegate.store.theme = theme }
                }
            }
        }
        MenuBarExtra {
            MenuExtra(store: delegate.store)
                .preferredColorScheme(delegate.store.theme.scheme)
                .environment(\.meridianThemeScheme, delegate.store.theme.scheme)
        } label: {
            let warning = delegate.store.proxyWarning
            Image(systemName: warning == nil ? "globe.asia.australia" : "exclamationmark.triangle.fill")
                .accessibilityLabel(warning.map { "WQClash · " + $0.title } ?? "WQClash")
                .help(warning?.title ?? "WQClash")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor final class MeridianDelegate: NSObject, NSApplicationDelegate {
    let store = AppStore()
    private let status = StatusItemBridge()

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.start()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.65) { [weak self] in
            guard let self else { return }
            self.status.connect(self.store)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if store.window?.isVisible != true { store.showWindow() }
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store.stoppedForUpdate { return .terminateNow }
        Task {
            let stopped = await store.stop()
            sender.reply(toApplicationShouldTerminate: stopped)
        }
        return .terminateLater
    }
}

private struct WindowBridge: NSViewRepresentable {
    let store: AppStore
    final class Host: NSView {
        weak var store: AppStore?
        private weak var observedWindow: NSWindow?
        deinit { NotificationCenter.default.removeObserver(self) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else {
                if store?.window === observedWindow { store?.window = nil }
                observedWindow = nil
                return
            }
            observedWindow = window
            store?.window = window
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = false
            window.isRestorable = false
            window.tabbingMode = .disallowed
            window.titlebarSeparatorStyle = .none
            for name in [NSWindow.didResizeNotification,
                         NSWindow.didExitFullScreenNotification,
                         NSWindow.didEndSheetNotification,
                         NSWindow.didBecomeKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowDidUpdate(_:)), name: name, object: window)
            }
            scheduleAlign()
        }

        @objc private func windowDidUpdate(_ notification: Notification) {
            scheduleAlign()
        }
        private func scheduleAlign() {
            DispatchQueue.main.async { [weak self] in
                if let window = self?.window {
                    let inset = window.frame.height - window.contentLayoutRect.height
                    if (20...50).contains(inset) { self?.store?.titlebarInset = inset }
                }
                self?.alignControls()
            }
        }
        private func alignControls() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let bar = close.superview, let container = bar.superview,
                  let frame = container.superview, frame.bounds.height > 56,
                  container.frame.height >= 24 && container.frame.height <= 56 else { return }
            let center = close.convert(CGPoint(x:close.bounds.midX,y:close.bounds.midY),to:nil)
            let delta = window.frame.height - 25 - center.y
            guard abs(delta) > 0.4 && abs(delta) < 26 else { return }
            var origin = container.frame.origin
            origin.y += frame.isFlipped ? -delta : delta
            container.setFrameOrigin(origin)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.store = store
        return host
    }
    func updateNSView(_ nsView: Host, context: Context) {}
}

private struct TitleDrag: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
                if action == "None" { return }
                if action == "Minimize" { window?.performMiniaturize(nil); return }
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

extension Page {
    var dockSymbol: String {
        switch self {
        case .overview: "globe.asia.australia"
        case .proxies: "point.topleft.down.curvedto.point.bottomright.up"
        case .subscriptions: "doc.text"
        case .connections: "arrow.up.arrow.down"
        case .rules: "slider.horizontal.3"
        case .logs: "terminal"
        case .unlock: "checkmark.shield"
        }
    }
}

struct Workspace: View {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let onOverview = store.page == .overview

        ZStack(alignment: .topLeading) {
            WorkspaceMapLayer(store: store)

            TitleDrag()
                .frame(maxWidth: .infinity)
                .frame(height: 52)

            if onOverview {
                Overview(store: store)
                    .transition(.opacity)
            } else {
                VStack(spacing: 12) {
                    WorkspaceProxyWarningSlot(store: store, overviewOnly: false)
                    Group {
                        switch store.page {
                        case .overview: EmptyView()
                        case .proxies: NodesPage(store: store)
                        case .subscriptions: ProfilesPage(store: store)
                        case .connections: ConnectionsPage(store: store)
                        case .rules: RulesPage(store: store)
                        case .logs: LogsPage(store: store)
                        case .unlock: UnlockPage(store: store)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .padding(22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .meridianGlass(.workspaceSheet, cornerRadius: 24)
                .padding(.leading, 78)
                .padding(.trailing, 20)
                .padding(.top, 52)
                .padding(.bottom, 20)
                .transition(.opacity)
            }

            NavigationDock(store: store)
                .padding(.leading, 16)
                .padding(.top, 52)

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                WorkspaceProxyWarningSlot(store: store, overviewOnly: true)
                UpdateReadyCapsule(store: store)
                TopRightSpatialCapsule(store: store)
            }
            .padding(.leading, 420)
            .padding(.trailing, 20)
            .padding(.top, 12)
        }
        .overlay(alignment: .top) {
            WorkspaceToastOverlay(store: store)
        }
        .background(Atmosphere())
        .background(WindowBridge(store: store))
        .background(WorkspacePresentationHost(store: store))
        .visualBase()
        .onAppear {
            let id = "meridian"
            store.openMain = { openWindow(id: id) }
        }
    }
}

private struct WorkspaceMapLayer: View {
    let store: AppStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = scheme == .dark
        let onOverview = store.page == .overview
        let media = store.groups.first { $0.name.contains("流媒体") || $0.name.lowercased().contains("stream") }?.selected

        FlightMap(
            nodes: store.pool,
            selected: store.active,
            mediaID: media,
            origin: store.origin,
            mode: store.mode,
            enabled: store.proxyEnabled,
            lens: store.lens,
            previewID: store.hoveredID,
            ripple: store.ripple,
            isBackground: !onOverview,
            select: { store.selectNode($0) }
        )
        .blur(radius: (!onOverview && !reduceTransparency) ? 10 : 0)
        .scaleEffect((!onOverview && !reduceTransparency) ? 1.024 : 1.0)
        .overlay {
            if !onOverview {
                Color(rgb: dark ? 0x070C16 : 0xF3F7FC, opacity: dark ? 0.34 : 0.16)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: onOverview)
        .ignoresSafeArea()
    }
}

private struct WorkspaceProxyWarningSlot: View {
    let store: AppStore
    let overviewOnly: Bool

    var body: some View {
        if let reason = store.proxyWarning {
            if overviewOnly {
                if store.page == .overview {
                    ProxyWarningBar(store: store, reason: reason)
                        .frame(maxWidth: 460)
                }
            } else {
                ProxyWarningBar(store: store, reason: reason)
            }
        }
    }
}

private struct WorkspaceToastOverlay: View {
    let store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let text = store.message {
            HStack(spacing: 8) {
                Circle().fill(P.jade).frame(width: 7.5, height: 7.5)
                Text(text).font(.ui(12, .medium)).lineLimit(2)
            }
            .padding(.horizontal, 14).padding(.vertical, 8.5)
            .meridianGlass(.popover, cornerRadius: 18)
            .padding(.top, 12)
            .transition(reduceMotion ? AnyTransition.opacity : .move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }
}

private struct WorkspacePresentationHost: View {
    @Bindable var store: AppStore

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .sheet(item: $store.sheet) { sheet in
                Group {
                    switch sheet {
                    case .preferences: PreferencesView(store: store)
                    case .add: ProfileForm(store: store)
                    case .subscriptionLink(let item): SubscriptionLinkView(store: store, profile: item)
                    case .editor(let record): OverrideEditor(store: store, profile: record)
                    case .sample(let index): OverrideEditor(store: store, sampleIndex: index)
                    }
                }
                .visualBase()
                .background(Atmosphere().ignoresSafeArea())
                .preferredColorScheme(store.theme.scheme)
                .environment(\.meridianThemeScheme, store.theme.scheme)
            }
            .alert("WQClash", isPresented: Binding(get: { store.issue != nil && store.sheet == nil },
                                                  set: { if !$0 { store.issue = nil } })) {
                Button("好") { store.issue = nil }
            } message: { Text(store.issue ?? "") }
    }
}

struct ProxyWarningBar: View {
    let store: AppStore
    let reason: ProxyInterruption
    var compact = false
    var onClose: () -> Void = {}

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(P.coralInk)
            if compact {
                VStack(alignment: .leading, spacing: 3) {
                    title
                    timestamp
                }
            } else {
                timestamp
                title
                Text(reason.hint).font(.ui(11.5)).foregroundStyle(P.inkSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(store.canReconnect ? "重新接入" : "查看设置") {
                if store.canReconnect { store.toggleAccess() }
                else {
                    store.showQuick = false
                    onClose()
                    store.showWindow()
                    store.openSettings(.network)
                }
            }
            .buttonStyle(OutlineAction(tone: .coral, height: 25))
            .disabled(store.busy || store.switching || store.profileBusy)
            .accessibilityIdentifier("proxy.warning.action")
            Button { store.proxyNoticeDismissed = true } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(P.inkSecondary).frame(width: 18, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(SoftPress()).accessibilityLabel("已知晓，收起提醒")
        }
        .padding(.horizontal, compact ? 9 : 12).padding(.vertical, compact ? 10 : 6)
        .washed(.coral, radius: 12).help(reason.hint)
        .accessibilityElement(children: .contain).accessibilityIdentifier("proxy.warning")
        .announceStatus("\(reason.title)。\(reason.hint)", priority: .alert)
    }

    private var title: some View {
        Text(reason.title).font(.ui(12, .semibold)).foregroundStyle(P.coralInk)
            .lineLimit(1).minimumScaleFactor(0.86)
    }

    @ViewBuilder private var timestamp: some View {
        if let event = store.lastProxyEvent, event.title == reason.title {
            Text(event.time, format: .dateTime.hour().minute().second()).font(.telemetry(11))
                .foregroundStyle(P.inkSecondary)
        }
    }
}

struct AccessToggle: View {
    let store: AppStore
    var switchOnly = false

    var body: some View {
        let title = switchOnly ? "" : (store.demo ? "演示" : store.usesSubscription ? "系统代理" : "选择订阅")
        let isOn = store.usesSubscription ? (store.proxyStatus.connected || store.proxyPaused) : store.proxyEnabled
        Group {
            if !store.proxyStatus.managed && store.canAdoptSystemProxy {
                Button(switchOnly ? "接管" : "接管系统代理", action: store.toggleAccess)
                    .buttonStyle(OutlineAction(filled: true, height: switchOnly ? 24 : 28))
            } else {
                ToggleCapsule(
                    enabled: isOn,
                    title: title,
                    action: store.toggleAccess
                )
            }
        }
        .disabled(store.switching || store.busy || store.profileBusy)
        .help(store.accessLabel + " · " + store.accessHint)
        .accessibilityIdentifier(store.usesSubscription ? "systemProxy.toggle" : "proxy.toggle")
    }
}

private struct NavigationDock: View {
    @Bindable var store: AppStore
    @State private var hoveredPage: Page?
    @State private var hoveredAction: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = scheme == .dark
        VStack(spacing: 5) {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, item in
                let selected = store.page == item
                let hovered = hoveredPage == item && !selected
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        store.navigate(item)
                    }
                } label: {
                    ZStack {
                        if selected {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(P.dockActiveGradient)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(.white.opacity(dark ? 0.24 : 0.20), lineWidth: 0.65)
                                )
                                .shadow(color: .black.opacity(dark ? 0.34 : 0.16), radius: 4, y: 1.5)
                        } else if hovered {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(P.recessed)
                        }
                        Image(systemName: item.dockSymbol)
                            .font(.system(size: 14.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.white : (hovered ? P.inkPrimary : P.inkSecondary))
                    }
                    .frame(width: 34, height: 34)
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .onHover { enter in
                    if enter { hoveredPage = item }
                    else if hoveredPage == item { hoveredPage = nil }
                }
                .help("\(item.rawValue) ⌘\(index + 1)")
                .accessibilityLabel(item.rawValue)
                .accessibilityIdentifier("dock." + item.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }

            Rectangle()
                .fill(P.hairline)
                .frame(width: 20, height: 0.8)
                .padding(.vertical, 2)

            Button {
                store.spotlight.toggle(store)
            } label: {
                Text("⌘K")
                    .font(.telemetry(10.5, .bold))
                    .foregroundStyle(hoveredAction == "spotlight" ? P.inkPrimary : P.inkSecondary)
                    .frame(width: 34, height: 28)
                    .background(
                        P.recessed.opacity(hoveredAction == "spotlight" ? 1 : 0.68),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(SoftPress())
            .focusEffectDisabled()
            .onHover { hoveredAction = $0 ? "spotlight" : (hoveredAction == "spotlight" ? nil : hoveredAction) }
            .help("聚光灯搜索与快捷直飞 ⌘K")
            .accessibilityLabel("打开聚光灯")
            .accessibilityIdentifier("dock.spotlight")

            Button {
                store.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(hoveredAction == "settings" ? P.inkPrimary : P.inkSecondary)
                    .frame(width: 34, height: 32)
                    .background(
                        hoveredAction == "settings" ? P.recessed : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(SoftPress())
            .focusEffectDisabled()
            .onHover { hoveredAction = $0 ? "settings" : (hoveredAction == "settings" ? nil : hoveredAction) }
            .help("设置 · 切换演示数据、真实内核和主题 ⌘,")
            .accessibilityLabel("设置")
            .accessibilityIdentifier("preferences")
            .meridianPopover(isPresented: Binding(get: { store.showQuick }, set: { store.showQuick = $0 }), arrowEdge: .trailing, scheme: store.theme.scheme) {
                MenuExtra(store: store)
            }
        }
        .padding(.vertical, 10)
        .frame(width: 50)
        .meridianGlass(.spatialSheet, cornerRadius: 18)
    }
}

private struct TopRightSpatialCapsule: View {
    @Bindable var store: AppStore
    @State private var showModeMenu = false
    @Environment(\.colorScheme) private var scheme

    private func modeTitle(_ mode: RouteMode) -> String {
        switch mode {
        case .rule: "规则分流"
        case .global: "全局代理"
        case .direct: "直接连接"
        }
    }

    var body: some View {
        let dark = scheme == .dark
        if store.page == .overview {
            SlidingPill(
                items: MapLens.allCases,
                selected: store.lens,
                label: { $0.title(dark: dark) },
                height: 34,
                itemWidth: 68,
                lens: true
            ) { store.lens = $0 }
            .fixedSize()
        } else {
            let healthy = store.proxyEnabled && !store.locationFailed && store.proxyWarning == nil
            HStack(spacing: 10) {
                Button {
                    store.navigate(.overview)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(healthy ? P.jade : P.coral)
                            .frame(width: 6, height: 6)
                        Text("\(store.origin.name) ✈ \(store.routeLabel)")
                            .font(.ui(11.6, .medium))
                            .foregroundStyle(P.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 206, alignment: .leading)
                        if let ms = store.active?.latency {
                            Text("\(ms) ms")
                                .font(.telemetry(11.2, .semibold))
                                .foregroundStyle(ms <= 80 ? P.jadeInk : (ms <= 155 ? P.skyInk : P.coralInk))
                                .fixedSize()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .help("返回全屏视界航图 ⌘1")

                Rectangle().fill(P.hairline).frame(width: 0.8, height: 12)

                Button {
                    showModeMenu.toggle()
                } label: {
                    HStack(spacing: 3.5) {
                        Text(modeTitle(store.mode))
                            .font(.ui(11.6, .semibold))
                            .foregroundStyle(P.skyInk)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(P.inkTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .disabled(store.switching || store.busy || (!store.proxyEnabled && !store.demo))
                .meridianPopover(isPresented: $showModeMenu, arrowEdge: .bottom, scheme: store.theme.scheme) {
                    VStack(spacing: 2) {
                        ForEach(RouteMode.allCases, id: \.self) { item in
                            GhostRow(title: modeTitle(item), selected: store.mode == item) {
                                store.changeMode(item)
                                showModeMenu = false
                            }
                        }
                    }
                    .padding(6).frame(width: 142)
                    .meridianGlass(.popover, cornerRadius: 12)
                    .visualBase()
                    .focusEffectDisabled()
                }

                Rectangle().fill(P.hairline).frame(width: 0.8, height: 12)

                Button {
                    store.openSettings(.network)
                } label: {
                    let proxyText: String = {
                        if store.demo {
                            return store.proxyEnabled ? "系统代理 · 7897" : "代理已暂停"
                        }
                        return store.accessLabel.isEmpty ? "本机 · \(store.effectivePort)" : store.accessLabel
                    }()
                    let proxyColor: Color = {
                        if store.proxyWarning != nil { return P.coralInk }
                        if store.demo { return store.proxyEnabled ? P.jadeInk : P.inkSecondary }
                        return store.proxyStatus.connected ? P.jadeInk : (store.proxyEnabled ? P.skyInk : P.coralInk)
                    }()
                    HStack(spacing: 5) {
                        if store.checkingProxy {
                            ProgressView().controlSize(.mini)
                        }
                        Text(proxyText)
                            .font(.telemetry(11.2, .semibold))
                            .foregroundStyle(proxyColor)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .help(store.accessHint)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("proxy.status")
            }
            .padding(.horizontal, 14)
            .frame(height: 33)
            .meridianGlass(.spatialSheet, cornerRadius: 16.5)
        }
    }
}

struct MenuExtra: View {
    let store: AppStore
    var onClose: () -> Void = {}
    var onHeightChange: ((CGFloat) -> Void)? = nil
    @Environment(\.dismiss) private var dismissMenu
    private func closeMenu() {
        dismissMenu()
        onClose()
    }
    var body: some View {
        let quick = store.menuAlternatives
        VStack(spacing:10) {
            HStack(spacing: 8) {
                Circle().fill(store.proxyWarning != nil ? P.coral : store.proxyStatus.connected ? P.jade : store.proxyEnabled ? P.sky : P.coral)
                    .frame(width: 8, height: 8)
                VStack(alignment:.leading,spacing:3) {
                    Text(store.routeLabel).font(.ui(13,.semibold))
                        .lineLimit(1).minimumScaleFactor(0.88).truncationMode(.middle)
                    Text(store.active?.displayMeta ?? store.liveStatus).font(.ui(11.5))
                        .foregroundStyle(P.inkSecondary).lineLimit(1)
                }.help("\(store.origin.name) → \(store.routeLabel)")
                Spacer()
                AccessToggle(store: store).fixedSize()
            }
            SlidingPill(items:RouteMode.allCases,selected:store.mode,label:{ $0.title },
                        height:26,itemWidth:91,onSelect:store.changeMode)
                .disabled(store.switching || store.busy || (!store.proxyEnabled && !store.demo))
                .accessibilityIdentifier("menu.mode")
            if let reason = store.proxyWarning {
                ProxyWarningBar(store: store, reason: reason, compact: true, onClose: closeMenu)
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(store.quality.address(masked: store.ipMasked)).font(.telemetry(13, .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Text(meta).foregroundStyle(P.inkSecondary)
                    }
                    Spacer()
                    if let score = store.quality.score {
                        Tag(title: score >= 85 ? "纯净" : "已测", tone: score >= 85 ? .jade : .coral)
                    }
                }
                .padding(12).washed(.sky, radius: 12)
            }
            if quick.isEmpty {
                Text("暂无其他备选线路").foregroundStyle(P.inkSecondary).frame(height:32)
            } else {
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(quick) { node in
                            CandidateLabel(store:store,node:node,inMenu:true)
                        }
                    }
                }
                .frame(height:CGFloat(min(5,quick.count))*34)
                .scrollIndicators(.automatic)
                .accessibilityIdentifier("menu.alternatives")
            }
            Hairline()
            HStack(spacing: 10) {
                Button("展开全景视窗 →") {
                    store.showQuick = false
                    closeMenu()
                    store.navigate(.overview)
                    store.showWindow()
                }.foregroundStyle(P.skyInk).font(.ui(12, .medium))
                Spacer()
                let copied = store.message == store.shellCopyMessage
                Text(copied ? "已复制" : store.accessLabel).font(.ui(11))
                    .foregroundStyle(copied ? P.jadeInk : P.inkTertiary).lineLimit(1)
                Button { store.refreshCurrentSubscription() } label: {
                    ZStack {
                        if store.profileBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .disabled(store.profileBusy || store.switching)
                .accessibilityLabel("更新当前订阅")
                .help("更新当前订阅 ⇧⌘R")
                Button { store.copyShellProxyCommand() } label: {
                    Image(systemName:copied ? "checkmark.circle.fill" : "terminal")
                        .foregroundStyle(copied ? P.jadeInk : P.inkPrimary)
                        .frame(width:18,height:18).contentShape(Rectangle())
                }
                    .accessibilityLabel("复制终端代理命令").accessibilityIdentifier("menu.copyProxy")
                    .help(copied ? store.shellCopyMessage : "复制终端代理命令")
                Button { store.showQuick = false; closeMenu(); store.showWindow(); store.openSettings() } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("设置")
                    .help("设置")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .accessibilityLabel("退出 WQClash")
                    .help("退出 WQClash")
            }
        }
        .padding(16).frame(width: 312).visualBase().focusEffectDisabled().background(Atmosphere())
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            onHeightChange?(height)
        }
    }

    private var meta: String {
        let quality = store.quality
        let type = quality.residential.map { $0 ? "住宅 IP" : "非住宅 IP" }
        return [type, quality.score.map { "质量 \($0)" }, store.active?.latency.map { "\($0) ms" }]
            .compactMap { $0 }.joined(separator: " · ").nonempty ?? store.liveStatus
    }
}

extension String {
    var nonempty: String? { isEmpty ? nil : self }
}
