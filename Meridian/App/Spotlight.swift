import AppKit
import Carbon.HIToolbox
import MeridianCore
import Observation
import SwiftUI

/// Opt-in registration. Carbon only receives this key combination, not a stream of keystrokes.
@MainActor final class Shortcut {
    private final class Box {
        weak var owner: Shortcut?
        init(_ owner: Shortcut) { self.owner = owner }
    }
    nonisolated(unsafe) private var reference: EventHotKeyRef?
    nonisolated(unsafe) private var handler: EventHandlerRef?
    nonisolated(unsafe) private var box: Unmanaged<Box>?
    private var action: (() -> Void)?
    private static let signature: UInt32 = 0x4D52444E

    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        unregister()
        self.action = action
        let retained = Unmanaged.passRetained(Box(self))
        self.box = retained
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x4D52444E, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let holder = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { holder.owner?.action?() }
            return noErr
        }, 1, &spec, retained.toOpaque(), &handler)
        let key = EventHotKeyID(signature: Self.signature, id: 1)
        guard installed == noErr,
              RegisterEventHotKey(keyCode, modifiers, key, GetApplicationEventTarget(), 0, &reference) == noErr
        else { unregister(); return false }
        return true
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
        box?.release()
        reference = nil
        handler = nil
        box = nil
        action = nil
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
        box?.release()
    }
}

private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class SpotlightHost: NSObject, NSWindowDelegate {
    private var panel: CommandPanel?
    private var model: CommandsModel?
    nonisolated(unsafe) private var monitor: Any?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func toggle(_ store: AppStore) {
        if panel != nil { dismiss(); return }
        guard store.sheet == nil, NSApp.modalWindow == nil else { return }
        let model = CommandsModel(store: store)
        self.model = model
        let panel = CommandPanel(contentRect: .init(x: 0, y: 0, width: 520, height: 402),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.panel = panel
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.identifier = NSUserInterfaceItemIdentifier("meridian-spotlight")
        panel.contentView = NSHostingView(rootView: CommandView(model: model))
        if let frame = (store.window?.isKeyWindow == true ? store.window?.frame :
                         NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }?.visibleFrame)
                        ?? NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(.init(x: round(frame.midX - 260), y: round(frame.minY + (frame.height-402)*0.62)))
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            switch event.keyCode {
            case 53: self.dismiss()
            case 126: model.move(-1)
            case 125: model.move(1)
            case 36, 76: model.perform()
            case 40 where event.modifierFlags.contains(.command): self.dismiss()
            default: return event
            }
            return nil
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if let sender = notification.object as? NSPanel, sender === panel { dismiss() }
    }

    func dismiss() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        model?.stopObserving()
        model = nil
        let closing = panel
        panel = nil
        closing?.delegate = nil
        closing?.orderOut(nil)
        closing?.contentView = nil
    }
}

@MainActor @Observable private final class CommandsModel {
    let store: AppStore
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            index = 0
            scrollTarget = nil
            rebuildOptions()
        }
    }
    var index = 0
    var scrollTarget: String?
    private(set) var options: [Option] = []

    @ObservationIgnored private var isObserving = true
    @ObservationIgnored private var observationTicket = 0

    struct Option: Identifiable {
        let id: String
        let title: String
        let meta: String
        let words: String
        let isNode: Bool
        let opensWindow: Bool
        let action: () -> Void
    }

    init(store: AppStore) {
        self.store = store
        rebuildOptions()
    }

    private static let pageKeywords: [Page: String] = [
        .overview: "overview home map shijie shouye",
        .proxies: "nodes proxies jiedian daili",
        .subscriptions: "profiles subscriptions dingyue",
        .connections: "connections flows lianjie",
        .rules: "rules policies guize fenliu",
        .logs: "logs console rizhi",
        .unlock: "unlock media streaming jiesuo"
    ]

    func stopObserving() {
        isObserving = false
        observationTicket &+= 1
    }

    func rebuildOptions() {
        guard isObserving else { return }
        observationTicket &+= 1
        let ticket = observationTicket
        let currentQuery = query
        let built: [Option] = withObservationTracking {
            buildOptions(for: currentQuery)
        } onChange: { [weak self] in
            Task { @MainActor in self?.refreshOptions(ticket: ticket) }
        }
        options = built
        if options.isEmpty {
            index = 0
            scrollTarget = nil
        } else if !options.indices.contains(index) {
            index = 0
        }
    }

    private func refreshOptions(ticket: Int) {
        guard isObserving, observationTicket == ticket else { return }
        rebuildOptions()
    }

    private func buildOptions(for currentQuery: String) -> [Option] {
        let store = store
        let favorites = store.favoriteNodeIDs
        let activeID = store.activeID
        let filteredNodes: [FlightNode] = store.canRoute ? SpotlightRanking.filteredNodes(
            in: store.pool,
            query: currentQuery,
            canRoute: true,
            favorites: favorites,
            recent: store.recentNodeIDs,
            activeID: activeID,
            index: store.nodeSearch
        ) : []
        var rows: [Option] = []
        if let staged = store.visibleReadyUpdate {
            rows.append(Option(
                id: "applyUpdate",
                title: "✦  立即重启并切换至 WQClash v\(staged.manifest.version)",
                meta: "新版本已验签就绪",
                words: "update upgrade 更新 升级 重启 新版",
                isNode: false,
                opensWindow: true
            ) {
                store.applyStagedUpdate(staged)
            })
        }
        rows += [
            Option(id: "smart", title: "✦  智能规划最优航线", meta: "智能动作", words: "优选 best auto zhineng",
                   isNode: false, opensWindow: false, action: store.smartPick),
            Option(id: "refreshSub", title: "↻  更新当前订阅", meta: "订阅同步",
                   words: "update refresh sub 更新 订阅 刷新 gengxin dingyue",
                   isNode: false, opensWindow: false, action: store.refreshCurrentSubscription)
        ]
        let nodeOptions: [Option] = filteredNodes.map { node in
            let star = favorites.contains(node.id) ? "★ " : (node.id == activeID ? "✓ " : "")
            return Option(id: "node/" + node.id,
                          title: node.flag + "  " + star + node.displayTitle,
                          meta: node.displayMeta + " · " + node.latencyLabel,
                          words: node.name, isNode: true, opensWindow: false) {
                store.selectNode(node, returnToOverview: store.window?.isVisible == true)
            }
        }

        var commands: [Option] = []
        commands.append(Option(id: "theme", title: "切换 晴日海雾 / 午夜航图", meta: "主题切换",
                               words: "dark light theme 深色 浅色 外观 zhuti", isNode: false, opensWindow: false) {
            let effectiveDark = store.theme == .midnight ||
                (store.theme == .system && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            store.theme = effectiveDark ? .daylight : .midnight
        })
        for mode in RouteMode.allCases {
            commands.append(Option(id: "mode/" + mode.rawValue, title: "切换至" + mode.title + "模式",
                                   meta: "出站模式", words: mode.rawValue + " mode moshi", isNode: false, opensWindow: false) {
                store.changeMode(mode)
            })
        }
        for item in Page.allCases {
            commands.append(Option(id: "page/" + item.rawValue, title: "打开" + item.rawValue,
                                   meta: "导航", words: Self.pageKeywords[item] ?? "", isNode: false, opensWindow: true) {
                store.navigate(item)
            })
        }
        commands.append(Option(id: "source", title: store.demo ? "切换至真实 Mihomo 内核" : "切换至演示数据",
                               meta: "数据源", words: "mock 演示 demo real live neihe", isNode: false, opensWindow: true) {
            store.switchSource(store.demo ? .live : .demo)
        })
        commands.append(Option(id: "checkUpdate", title: "检查云端版本更新", meta: "GitHub Releases",
                               words: "update upgrade version 检查 更新 版本", isNode: false, opensWindow: true) {
            store.checkForUpdates(manual: true)
        })
        commands.append(Option(id: "prefs", title: "WQClash 设置", meta: "⌘,",
                               words: "settings preferences shezhi", isNode: false, opensWindow: true) {
            store.openSettings()
        })

        return SpotlightRanking.arrange(
            query: currentQuery,
            leadingCommands: rows,
            nodeOptions: nodeOptions,
            trailingCommands: commands
        ) { row, tokens in
            tokens.allSatisfy { term in
                (row.title + " " + row.meta + " " + row.words).localizedCaseInsensitiveContains(term)
            }
        }
    }

    func move(_ direction: Int) {
        let entries = options
        let count = entries.count
        guard count > 0 else { index = 0; return }
        index = (index + direction + count) % count
        scrollTarget = entries[index].id
    }

    func perform() {
        let entries = options
        guard entries.indices.contains(index) else { return }
        let entry = entries[index]
        store.spotlight.dismiss()
        if entry.opensWindow || store.window?.isVisible == true {
            store.showWindow()
        }
        entry.action()
    }
}

private struct CommandView: View {
    @Bindable var model: CommandsModel
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.ui(16, .medium)).foregroundStyle(P.sky).accessibilityHidden(true)
                TextField("直飞任意城市节点、切换模式、或切午夜航图…", text: $model.query)
                    .focused($focused).font(.ui(14))
                    .accessibilityLabel("搜索节点或命令")
                    .accessibilityIdentifier("spotlight.query")
                Button("ESC") { model.store.spotlight.dismiss() }
                    .focusable(false)
                    .focusEffectDisabled()
                    .font(.telemetry(11)).foregroundStyle(P.inkTertiary)
                    .padding(.horizontal, 5).padding(.vertical, 3).background(P.recessed, in: RoundedRectangle(cornerRadius: 4))
            }.padding(.horizontal, 16).frame(height: 50)
            Hairline()
            let rows = model.options
            if rows.isEmpty {
                EmptyState(icon: "magnifyingglass", title: "未找到匹配项")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, option in
                                Button {
                                    model.index = i
                                    model.perform()
                                } label: {
                                    HStack {
                                        Text(option.title).font(.ui(13, .medium)).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(option.meta).font(.telemetry(11.5)).foregroundStyle(P.inkSecondary).lineLimit(1)
                                    }.padding(.horizontal, 12).frame(height: 36)
                                    .background(model.index == i ? P.skyWash : .clear, in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                                }
                                .id(option.id)
                                .focusEffectDisabled()
                                .onHover { if $0 && model.index != i { model.index = i } }
                            }
                        }.padding(8)
                    }
                    .onChange(of: model.scrollTarget) { _, target in
                        if let target { proxy.scrollTo(target) }
                    }
                    .onChange(of: model.query) { _, _ in
                        if let top = rows.first { proxy.scrollTo(top.id,anchor:.top) }
                    }
                }
            }
            Hairline()
            HStack {
                Text("↑↓ 选择  ·  ⏎ 直飞").foregroundStyle(P.inkTertiary)
                Spacer()
                Button("返回主窗") { model.store.spotlight.dismiss(); model.store.showWindow() }.foregroundStyle(P.skyInk)
            }.padding(.horizontal, 16).frame(height: 36)
        }
        .frame(width: 520,height: 402)
        .meridianGlass(.popover, cornerRadius: 18)
        .visualBase()
        .preferredColorScheme(model.store.theme.scheme)
        .environment(\.meridianThemeScheme, model.store.theme.scheme)
        .task {
            try? await Task.sleep(for:.milliseconds(45))
            guard !Task.isCancelled else { return }
            focused = true
        }
    }
}
