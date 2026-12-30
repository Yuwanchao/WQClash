import MeridianCore
import SwiftUI

extension MediaService {
    static var demo: [Self:ProbeResult] {
        [.chatgpt: .init(.available,"原生解锁 · US"), .claude: .init(.available,"原生解锁 · US"),
         .gemini: .init(.available,"原生解锁 · US"), .netflix: .init(.available,"全片库解锁 · 4K"),
         .youtube: .init(.available,"原生 Premium"), .tiktok: .init(.available,"原生推荐 · TT 10"),
         .disney: .init(.inconclusive,"需验证地区"), .spotify: .init(.available,"原生解锁 · US")]
    }
    var tone: Tone {
        switch self {
        case .chatgpt, .spotify: .jade
        case .claude: .coral
        case .gemini, .disney: .sky
        case .netflix, .youtube: .rose
        case .tiktok: .wisteria
        }
    }
}

struct UnlockPage: View {
    let store: AppStore
    var body: some View {
        let passedCount = MediaService.allCases.filter { store.media[$0]?.status == .available }.count
        let testedCount = store.media.count

        VStack(spacing: 16) {
            HStack(spacing: 14) {
                TinyBadge(tone: .jade, symbol: "checkmark.shield.fill", size: 34)
                VStack(alignment: .leading, spacing: 5) {
                    let label = store.active?.displayTitle ?? store.routeLabel
                    HStack(spacing: 8) {
                        Text((store.active?.flag ?? "◎") + "  当前检测航线  " + label)
                            .font(.ui(14, .semibold)).lineLimit(1)
                        if testedCount > 0 {
                            Text("\(passedCount) / \(MediaService.allCases.count) 可达")
                                .font(.telemetry(11, .semibold))
                                .foregroundStyle(passedCount >= 6 ? P.jadeInk : P.skyInk)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(passedCount >= 6 ? P.jadeSoft : P.skySoft, in: Capsule())
                        }
                    }
                    let q = store.quality
                    let meta = [
                        q.address(masked: store.ipMasked),
                        q.isp?.components(separatedBy: " · ").first,
                        q.residential.map { $0 ? "住宅 IP" : "非住宅 IP" },
                        q.trust.map { "信任分 \($0)" }
                    ]
                    Text(meta.compactMap { $0 }.joined(separator: " · "))
                        .font(.telemetry(11.8)).foregroundStyle(P.inkSecondary).lineLimit(1)
                }
                Spacer()
                Button(store.testingMedia ? "停止检测" : "重新全项检测") { store.checkMedia() }
                    .buttonStyle(OutlineAction(filled: true))
                    .disabled(!store.proxyEnabled && !store.testingMedia)
                    .accessibilityIdentifier("unlock.test")
            }
            .padding(18).meridianGlass(.deckCard, cornerRadius: 17)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
                ForEach(MediaService.allCases) { service in
                    UnlockServiceCard(
                        service: service,
                        result: store.media[service],
                        checking: store.testingMediaServices.contains(service),
                        enabled: store.proxyEnabled && !store.testingMedia
                    ) {
                        store.checkMedia([service])
                    }
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Label(
                    store.demo
                        ? "当前展示演示解锁状态 · 启用真实订阅后点击任意服务卡片可单独复测"
                        : "仅经 WQClash 本机混合端口（127.0.0.1:\(store.effectivePort)）发起检测，不修改系统设置",
                    systemImage: "network.badge.shield.half.filled"
                )
                .font(.ui(11.5))
                .foregroundStyle(P.inkSecondary)
                .lineLimit(1)
                Spacer()
                HStack(spacing: 12) {
                    legendDot(.jade, "服务可达")
                    legendDot(.coral, "需登录 / 验证")
                    legendDot(.rose, "地区受限")
                }
            }
            .padding(.horizontal, 16).frame(height: 38)
            .meridianGlass(.floatingPanel, cornerRadius: 13)
        }
    }

    private func legendDot(_ tone: Tone, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tone.base).frame(width: 6.5, height: 6.5)
            Text(label).font(.ui(11.2)).foregroundStyle(P.inkSecondary)
        }
    }
}

private struct UnlockServiceCard: View {
    let service: MediaService
    let result: ProbeResult?
    let checking: Bool
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var iconName: String {
        switch service {
        case .chatgpt: "sparkles"
        case .claude: "sun.max.fill"
        case .gemini: "wand.and.stars"
        case .netflix: "film.fill"
        case .youtube: "play.rectangle.fill"
        case .tiktok: "music.note"
        case .disney: "sparkles.tv.fill"
        case .spotify: "waveform"
        }
    }

    private var categoryLabel: String {
        switch service {
        case .chatgpt, .claude, .gemini: "AI 平台"
        case .netflix, .youtube, .disney: "流媒体"
        case .tiktok: "短视频"
        case .spotify: "流媒体音乐"
        }
    }

    private var statusTone: Tone {
        switch result?.status {
        case .available: .jade
        case .restricted: .rose
        case .error, .inconclusive: .coral
        case nil: .sky
        }
    }

    private var statusBadgeText: String {
        switch result?.status {
        case .available: "可达"
        case .restricted: "受限"
        case .inconclusive: "需验证"
        case .error: "异常"
        case nil: "待测"
        }
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9.5) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .fill(dark ? Color.white.opacity(0.065) : Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .strokeBorder(P.borderStrong.opacity(0.75), lineWidth: 0.65)
                            )
                            .shadow(color: .black.opacity(dark ? 0.2 : 0.04), radius: 2, y: 1)
                            .frame(width: 30, height: 30)
                        Image(systemName: iconName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(service.tone.ink)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(service.rawValue).font(.ui(13.2, .semibold))
                        Text(categoryLabel).font(.ui(10.5)).foregroundStyle(P.inkTertiary)
                    }
                    Spacer(minLength: 4)
                    if checking {
                        ProgressView().controlSize(.mini)
                    } else if result == nil {
                        Text("待测")
                            .font(.ui(10.5, .medium))
                            .foregroundStyle(P.inkTertiary)
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(P.recessed, in: Capsule())
                    } else {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(statusTone.base)
                                .frame(width: 5.2, height: 5.2)
                            Text(statusBadgeText)
                                .font(.ui(10.5, .semibold))
                                .foregroundStyle(statusTone.ink)
                        }
                        .padding(.horizontal, 7.5).padding(.vertical, 2.5)
                        .background(statusTone.wash, in: Capsule())
                    }
                }

                HStack(spacing: 6) {
                    Text(result?.detail ?? (checking ? "正在握手检测…" : "点击单独检测"))
                        .font(.ui(11.8, .medium))
                        .foregroundStyle(
                            result == nil && !checking
                                ? P.inkTertiary
                                : (result?.status == .available ? P.inkPrimary.opacity(0.84) : statusTone.ink)
                        )
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if hovering && enabled {
                        Image(systemName: "arrow.clockwise")
                            .font(.ui(10.5, .semibold))
                            .foregroundStyle(P.inkTertiary)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6.5)
                .background(
                    dark ? Color.white.opacity(0.038) : Color(rgb: 0xF5F7FA),
                    in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(P.hairline, lineWidth: 0.6)
                )
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .meridianGlass(.deckCard, cornerRadius: 16)
            .overlay(
                shape.strokeBorder(
                    hovering && enabled ? P.borderStrong : .clear,
                    lineWidth: 0.85
                )
            )
            .offset(y: (hovering && enabled && !reduceMotion) ? -1.2 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        }
        .buttonStyle(SoftPress())
        .disabled(!enabled)
        .onHover { hovering = $0 }
    }
}

extension AppStore {
    private func verifier() async throws -> ExitProbe {
        guard let session, proxyEnabled, activeProfileID != nil, mode != .direct,
              let node = active, !["direct","reject","pass"].contains(node.transport.lowercased()) else {
            throw MeridianError.direct
        }
        let config = try await session.client.configuration()
        guard config.mixedPort == session.port, !config.allowLAN, !config.tun.enable,
              config.mode != .direct else { throw MeridianError.unsafeConfiguration }
        return try ExitProbe(port: session.port, allowRedirects: true)
    }

    func checkMedia(_ services: [MediaService] = MediaService.allCases) {
        if testingMedia {
            mediaTask?.cancel()
            testingMedia = false
            testingMediaServices = []
            toast("已停止检测")
            return
        }
        let start = routeRevision
        testingMedia = true
        testingMediaServices = Set(services)
        mediaTask = Task {
            defer {
                if !Task.isCancelled && routeRevision == start {
                    testingMedia = false
                    testingMediaServices = []
                }
            }
            do {
                let probe = demo ? nil : try await verifier()
                defer { probe?.close() }
                for item in services { media[item] = nil }
                await withTaskCancellationHandler {
                    await withTaskGroup(of: (MediaService,ProbeResult).self) { tasks in
                        for (i, service) in services.enumerated() {
                            let sample = MediaService.demo[service] ?? .init(.inconclusive, "—")
                            tasks.addTask {
                                if let probe { return (service,await probe.media(service)) }
                                try? await Task.sleep(for:.milliseconds(150+i*90))
                                return (service,sample)
                            }
                        }
                        for await (service,value) in tasks {
                            if Task.isCancelled || start != routeRevision { tasks.cancelAll(); return }
                            media[service] = value
                            testingMediaServices.remove(service)
                        }
                    }
                } onCancel: {
                    probe?.close()
                }
                if !Task.isCancelled && start == routeRevision { toast("\(services.count) 项检测已完成") }
            } catch { if start == routeRevision { report(error) } }
        }
    }
}
