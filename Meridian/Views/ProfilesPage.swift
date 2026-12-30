import SwiftUI
import MeridianCore

struct ProfilesPage: View {
    @Bindable var store: AppStore
    @State private var deleting: ProfileRecord?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)

    private var summaryMetrics: (profiles: Int, nodes: Int, used: Double?, total: Double?, activeName: String, latestSync: String) {
        if store.demo && store.profiles.isEmpty {
            let activeName = store.sampleProfile == 0 ? "主订阅 · 全球专线" : "备用 · 日本住宅落地"
            return (2, 40, 44.2, 300.0, activeName, relative(store.sampleUpdate))
        }
        let totalNodes = store.profiles.reduce(0) { $0 + $1.count }
        let quotas = store.profiles.compactMap(\.quota)
        let used = quotas.isEmpty ? nil : quotas.reduce(0) { $0 + $1.0 }
        let total = quotas.isEmpty ? nil : quotas.reduce(0) { $0 + $1.1 }
        let activeName: String = {
            if !store.demo, store.proxyEnabled, let current = store.currentProfile {
                return current.name
            }
            return store.demo ? "演示模式" : "未启用订阅"
        }()
        let latest = store.profiles.map(\.updated).max().map(relative) ?? "暂无记录"
        return (store.profiles.count, totalNodes, used, total, activeName, latest)
    }

    var body: some View {
        let updatable = store.profiles.filter { $0.remote && !$0.needsLink }
        let metrics = summaryMetrics

        VStack(alignment: .leading, spacing: 16) {
            summaryBanner(metrics: metrics, updatable: updatable)

            if !store.demo && store.profiles.isEmpty {
                EmptyState(
                    icon: "tray.and.arrow.down",
                    title: "导入第一份订阅",
                    detail: "支持 HTTPS 订阅链接（含跳转与 Base64 编码）、Clash YAML 文件或粘贴配置。导入校验通过后即可启用。"
                )
                .frame(maxHeight: .infinity)
                .meridianGlass(.deckCard, cornerRadius: 18)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(store.profiles) { record in
                            liveCard(record)
                        }
                        if store.demo && store.profiles.isEmpty {
                            sample(0)
                            sample(1)
                        }
                        addTile
                    }
                    .padding(.vertical, 3)
                    .disabled(store.switching || store.profileBusy)
                }
                .scrollClipDisabled()
            }

            footerDock
        }
        .alert("删除这份订阅？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { profile in
            Button("删除", role: .destructive) { store.modifyProfile(profile, remove: true) }
            Button("取消", role: .cancel) {}
        } message: { profile in
            Text("将删除「\(profile.name)」的本地配置、覆写和已存的订阅链接。")
        }
    }

    private func summaryBanner(
        metrics: (profiles: Int, nodes: Int, used: Double?, total: Double?, activeName: String, latestSync: String),
        updatable: [ProfileRecord]
    ) -> some View {
        HStack(spacing: 16) {
            HStack(spacing: 11) {
                TinyBadge(tone: .sky, symbol: "shippingbox.fill", size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("本机订阅金库").font(.ui(14.5, .semibold))
                        Text("隐私隔离存储")
                            .font(.ui(10.5, .semibold))
                            .foregroundStyle(P.jadeInk)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(P.jadeSoft, in: Capsule())
                    }
                    Text("每份订阅拥有独立 YAML 覆写与选路记忆 · 新配置经 Mihomo 离线校验通过后才原子替换")
                        .font(.ui(11.5))
                        .foregroundStyle(P.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 18) {
                metricColumn(title: "当前接管", value: metrics.activeName, tone: store.proxyEnabled ? .jade : .coral)
                divider
                metricColumn(title: "节点储备", value: "\(metrics.profiles) 份 · \(metrics.nodes) 节点", tone: .sky)
                if let used = metrics.used, let total = metrics.total, total > 0 {
                    divider
                    metricColumn(
                        title: "总剩余配额",
                        value: String(format: "%.1f GB", max(0, total - used)),
                        tone: .wisteria
                    )
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                if store.profileBusy || store.switching {
                    ProgressView().controlSize(.small)
                }
                if !updatable.isEmpty || (store.demo && store.profiles.isEmpty) {
                    Button {
                        if updatable.count == 1, let single = updatable.first {
                            store.requestRefresh(single)
                        } else {
                            store.refreshAllSubscriptions()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            ZStack {
                                if store.profileBusy {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.ui(11, .semibold))
                                }
                            }
                            .frame(width: 12, height: 12)
                            Text(updatable.count > 1 ? "全部更新" : "更新订阅")
                        }
                    }
                    .buttonStyle(OutlineAction(tone: .teal))
                    .disabled(store.profileBusy || store.switching)
                    .accessibilityIdentifier("profiles.refreshAll")
                }
                Button("+ 导入订阅") { store.sheet = .add }
                    .buttonStyle(OutlineAction(filled: true))
                    .disabled(store.profileBusy || store.switching)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .meridianGlass(.deckCard, cornerRadius: 17)
    }

    private var divider: some View {
        Rectangle().fill(P.hairline).frame(width: 1, height: 24)
    }

    private func metricColumn(title: String, value: String, tone: Tone) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(10.8)).foregroundStyle(P.inkTertiary)
            HStack(spacing: 5) {
                if title == "当前接管" {
                    Circle().fill(tone.base).frame(width: 5.5, height: 5.5)
                }
                Text(value)
                    .font(.telemetry(12.2, .semibold))
                    .foregroundStyle(P.inkPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: 155, alignment: .leading)
        }
    }

    private var addTile: some View {
        AddProfileTile {
            store.sheet = .add
        }
        .disabled(store.profileBusy || store.switching)
    }

    private var footerDock: some View {
        HStack(spacing: 14) {
            Label("快捷键 ⇧⌘R 可在任意界面同步当前订阅", systemImage: "command")
                .font(.ui(11.5))
                .foregroundStyle(P.inkSecondary)
            Text("·").foregroundStyle(P.inkTertiary)
            Label("订阅地址保存于本机 0600 权限文件，不会写入内核运行配置", systemImage: "lock.shield")
                .font(.ui(11.5))
                .foregroundStyle(P.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                store.copyShellProxyCommand()
            } label: {
                Label("终端代理命令", systemImage: "terminal")
                    .font(.ui(11.5, .medium))
                    .foregroundStyle(P.skyInk)
            }
            .buttonStyle(SoftPress())
            Rectangle().fill(P.hairline).frame(width: 1, height: 12)
            Button {
                store.openSettings(.network)
            } label: {
                Label("端口 \(store.effectivePort)", systemImage: "slider.horizontal.3")
                    .font(.telemetry(11.5, .medium))
                    .foregroundStyle(P.inkSecondary)
            }
            .buttonStyle(SoftPress())
        }
        .padding(.horizontal, 16).frame(height: 38)
        .meridianGlass(.floatingPanel, cornerRadius: 13)
    }

    private func sample(_ index: Int) -> some View {
        let first = index == 0
        let active = store.sampleProfile == index
        return ProfileCard(
            name: first ? "主订阅 · 全球专线" : "备用 · 日本住宅落地",
            kindLabel: "订阅",
            nodeLabel: first ? "28 个节点" : "12 个节点",
            syncLabel: first ? "\(relative(store.sampleUpdate))更新" : "昨天更新",
            hasOverrides: true,
            active: active,
            quota: first ? (30, 100) : (14.2, 200),
            expiry: first ? "12月31日到期" : "长期有效"
        ) {
            if active {
                Button("更新订阅") { store.sampleUpdate = .now; store.toast("已同步演示订阅") }
                    .buttonStyle(OutlineAction(tone: .teal, height: 28))
            } else {
                Button("设为使用中") { store.useSample(index) }
                    .buttonStyle(OutlineAction(height: 28))
            }
            Button("覆写脚本") { store.sheet = .sample(index) }
                .buttonStyle(OutlineAction(tone: .wisteria, height: 28))
            Spacer()
            if !store.profiles.isEmpty { Text("演示").foregroundStyle(P.inkTertiary) }
        }
    }

    private func liveCard(_ item: ProfileRecord) -> some View {
        let active = !store.demo && store.activeProfileID == item.id && store.proxyEnabled
        let count = item.count == 0 ? "代理集合" : "\(item.count) 个节点"
        let type = item.remote ? (item.needsLink ? "待绑链接" : "在线订阅") : "本地配置"
        let time = item.expires.map { date in
            date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))) + "到期"
        } ?? "长期 / 未标有效期"
        return ProfileCard(
            name: item.name,
            kindLabel: type,
            nodeLabel: count,
            syncLabel: "\(relative(item.updated))同步",
            hasOverrides: item.hasOverrides,
            active: active,
            quota: item.quota,
            expiry: time
        ) {
            if !active {
                Button("启用") { store.launchLive(profile: item.id) }
                    .buttonStyle(OutlineAction(filled: true, height: 28))
                    .help("使用真实 Mihomo 内核启用此配置")
            }
            if item.remote && !item.needsLink {
                Button {
                    store.requestRefresh(item)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise").font(.ui(10.5, .semibold))
                        Text("更新订阅")
                    }
                }
                .buttonStyle(OutlineAction(tone: .teal, height: 28))
                .accessibilityIdentifier("profile.refresh")
                .help("拉取最新节点与流量配额并保留覆写")
                Button("更换链接") { store.sheet = .subscriptionLink(item) }
                    .buttonStyle(OutlineAction(height: 28))
                    .help("更换此订阅的 HTTPS 订阅地址")
            } else if item.needsLink {
                Button("补充链接") { store.sheet = .subscriptionLink(item) }
                    .buttonStyle(OutlineAction(tone: .teal, height: 28))
                    .accessibilityIdentifier("profile.refresh")
                    .help("补充一次 HTTPS 订阅链接，之后可直接一键更新")
            } else {
                Button("绑定链接") { store.sheet = .subscriptionLink(item) }
                    .buttonStyle(OutlineAction(tone: .teal, height: 28))
                    .accessibilityIdentifier("profile.bindLink")
                    .help("绑定 HTTPS 订阅链接后即可随时一键更新节点")
                Button("校验") { store.modifyProfile(item) }
                    .buttonStyle(OutlineAction(height: 28))
                    .accessibilityIdentifier("profile.refresh")
                    .help("重新用内核校验本机 YAML 配置")
            }
            Button(item.hasOverrides ? "已覆写" : "覆写脚本") { store.sheet = .editor(item) }
                .buttonStyle(OutlineAction(tone: .wisteria, height: 28))
            Spacer()
            if store.activeProfileID != item.id {
                Button { deleting = item } label: {
                    Image(systemName: "trash").foregroundStyle(P.roseInk).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("删除订阅").help("删除订阅")
            } else if !active {
                Button("取消选用") {
                    store.activeProfileID = nil
                    UserDefaults.standard.removeObject(forKey: "lastProfileID")
                }.buttonStyle(OutlineAction(height: 28))
            }
        }
    }

    private func relative(_ date: Date) -> String {
        let seconds = max(0, Int(Date.now.timeIntervalSince(date)))
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前" }
        if seconds < 86400 { return "\(seconds / 3600) 小时前" }
        return "\(seconds / 86400) 天前"
    }
}

private struct ProfileCard<Actions: View>: View {
    let name: String
    let kindLabel: String
    let nodeLabel: String
    let syncLabel: String
    let hasOverrides: Bool
    let active: Bool
    let quota: (Double, Double)?
    let expiry: String
    @ViewBuilder var actions: () -> Actions
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ratio: Double? {
        guard let (used, total) = quota, total > 0 else { return nil }
        return min(1, max(0, used / total))
    }

    var body: some View {
        let dark = scheme == .dark
        let accent: Tone = active ? .jade : .sky
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .center, spacing: 12) {
                QuotaRing(ratio: ratio, active: active)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(name).font(.ui(15, .semibold)).lineLimit(1).help(name)
                        if hasOverrides {
                            Text("YAML")
                                .font(.telemetry(9.5, .semibold))
                                .foregroundStyle(P.wisteriaInk)
                                .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                                .background(P.wisteriaSoft, in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        Label(kindLabel, systemImage: kindLabel.contains("本地") ? "doc.text" : "link")
                        Text("·")
                        Text(nodeLabel)
                        Text("·")
                        Text(syncLabel)
                    }
                    .font(.ui(11.6))
                    .foregroundStyle(P.inkSecondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    Circle()
                        .fill(active ? P.jade : P.inkTertiary.opacity(0.6))
                        .frame(width: 6, height: 6)
                    Text(active ? "使用中" : "待命")
                        .font(.ui(11.8, .semibold))
                }
                .foregroundStyle(active ? P.jadeInk : P.inkSecondary)
                .padding(.horizontal, 10).padding(.vertical, 4.5)
                .background(active ? P.jadeWash : P.recessed, in: Capsule())
                .overlay(Capsule().strokeBorder(active ? P.jade.opacity(0.35) : P.hairline, lineWidth: 0.7))
            }

            VStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    if let (used, total) = quota, total > 0 {
                        let remain = max(0, total - used)
                        HStack(spacing: 6) {
                            Text(String(format: "已用 %.1f GB", used))
                                .font(.telemetry(12, .semibold))
                                .foregroundStyle(P.inkPrimary)
                            Text(String(format: "/ %.4g GB（剩余 %.1f GB）", total, remain))
                                .font(.telemetry(11.4))
                                .foregroundStyle(P.inkSecondary)
                        }
                    } else {
                        Text("未下发流量配额（不影响节点正常选路与更新）")
                            .font(.ui(11.5))
                            .foregroundStyle(P.inkSecondary)
                    }
                    Spacer(minLength: 6)
                    Text(expiry)
                        .font(.telemetry(11.4))
                        .foregroundStyle(P.inkSecondary)
                        .lineLimit(1)
                }

                GeometryReader { geo in
                    Capsule().fill(P.recessed)
                        .overlay(alignment: .leading) {
                            if let pct = ratio {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: pct > 0.85 ? [P.coral, P.rose] : (active ? [P.jade, P.sky] : [P.sky, P.wisteria]),
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(6, geo.size.width * pct))
                            } else {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [accent.base.opacity(0.32), accent.base.opacity(0.10)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: geo.size.width * 0.28)
                            }
                        }
                }
                .frame(height: 6)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(P.recessed.opacity(dark ? 0.55 : 0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            HStack(spacing: 8) { actions() }
                .frame(height: 28)
        }
        .padding(18)
        .meridianGlass(.deckCard, cornerRadius: 18)
        .overlay {
            shape.strokeBorder(
                active ? P.jade.opacity(dark ? 0.48 : 0.38)
                    : (hovering ? P.borderStrong : .clear),
                lineWidth: active ? 1.15 : 0.85
            )
            .allowsHitTesting(false)
        }
        .offset(y: (hovering && !reduceMotion) ? -1.2 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
        .onHover { hovering = $0 }
    }
}

private struct QuotaRing: View {
    let ratio: Double?
    let active: Bool

    var body: some View {
        let tone: Tone = {
            if let ratio, ratio > 0.85 { return .coral }
            return active ? .jade : .sky
        }()
        ZStack {
            Circle()
                .stroke(tone.base.opacity(0.18), lineWidth: 3.8)
            if let ratio {
                Circle()
                    .trim(from: 0, to: max(0.04, ratio))
                    .stroke(
                        tone.base,
                        style: StrokeStyle(lineWidth: 3.8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                Text("\(Int((ratio * 100).rounded()))%")
                    .font(.telemetry(10.2, .semibold))
                    .foregroundStyle(tone.ink)
            } else {
                Image(systemName: active ? "bolt.horizontal.fill" : "shippingbox")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tone.ink)
            }
        }
        .padding(3)
        .background(tone.wash.opacity(0.55), in: Circle())
    }
}

private struct AddProfileTile: View {
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(hovering ? P.skySoft : P.recessed)
                        .frame(width: 44, height: 44)
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(P.skyInk)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("导入新订阅或本地 YAML")
                        .font(.ui(14, .semibold))
                        .foregroundStyle(P.inkPrimary)
                    Text("支持 HTTPS 机场链接（含自动跳转、Base64 与 #备注）、本地文件或直接粘贴配置")
                        .font(.ui(11.5))
                        .foregroundStyle(P.inkSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.ui(12, .semibold))
                    .foregroundStyle(hovering ? P.skyInk : P.inkTertiary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 162, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .background(
            shape.fill((dark ? Color.white : P.sky).opacity(hovering ? (dark ? 0.06 : 0.08) : (dark ? 0.025 : 0.035)))
        )
        .overlay(
            shape.strokeBorder(
                hovering ? P.sky.opacity(0.45) : P.borderStrong,
                style: StrokeStyle(lineWidth: 1.1, dash: [6, 5])
            )
            .allowsHitTesting(false)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
    }
}
