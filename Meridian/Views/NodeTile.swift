import MeridianCore
import SwiftUI

/// An independent button, outside the route button. A latency check never
/// changes the selected proxy or records a recent selection.
struct LatencyButton: View {
    let store: AppStore
    let node: FlightNode
    var compact = false
    @State private var hovering = false

    private var tone: Tone {
        if node.latencyFailed { return .rose }
        guard let delay = node.latency else { return .sky }
        if delay <= 65 { return .jade }
        if delay <= 145 { return .sky }
        return .coral
    }

    var body: some View {
        let testing = store.testingNodeIDs.contains(node.id)
        let hasDelay = node.latency != nil || node.latencyFailed
        let shape = Capsule()
        Button { store.ping([node]) } label: {
            HStack(spacing: 4.5) {
                if testing {
                    ProgressView().controlSize(.mini)
                } else {
                    if hasDelay {
                        Circle()
                            .fill(tone.base)
                            .frame(width: 5.2, height: 5.2)
                    }
                    Text(compact ? (node.latency.map { "\($0)ms" } ?? node.latencyLabel) : node.latencyLabel)
                        .font(.telemetry(11.3, hasDelay ? .semibold : .medium))
                        .foregroundStyle(
                            node.latencyFailed ? P.roseInk
                                : (hasDelay ? (compact ? P.inkSecondary : P.inkPrimary) : P.inkTertiary)
                        )
                        .lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, compact ? 6.5 : 8).frame(minWidth: 42, minHeight: 22)
            .background(
                compact
                    ? (hovering ? P.recessed : Color.clear)
                    : P.recessed.opacity(hovering ? 1 : 0.68),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    compact ? (hovering ? P.hairline : .clear) : P.hairline,
                    lineWidth: 0.65
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress()).disabled(!store.canPing).focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(node.displayTitle)，\(testing ? "正在测速" : node.latencyLabel)，单独测速")
        .accessibilityIdentifier("ping." + node.id).help("只测这条线路的延迟")
        .fixedMetricSlot(width: compact ? TelemetryLayout.compactLatencyPillWidth : TelemetryLayout.latencyPillWidth)
    }
}

struct NodeTile: View {
    let store: AppStore
    let node: FlightNode
    let automatic: Bool
    let compact: Bool
    @State private var hovering = false
    @FocusState private var starFocused: Bool
    @FocusState private var routeFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var saved: Bool { store.favoriteNodeIDs.contains(node.id) }
    private var pending: Bool { store.pendingGroup == store.groupTab && store.pendingNodeID == node.id }
    private var selected: Bool {
        store.pendingGroup == store.groupTab ? pending : store.visibleGroup?.selected == node.id
    }
    private var mayChoose: Bool { store.canRoute && !automatic && !node.isInformational }

    var body: some View {
        let dark = scheme == .dark
        let radius: CGFloat = compact ? 9 : 15
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack(alignment: .trailing) {
            Button(action: choose) {
                Group {
                    if compact { row } else { card }
                }
                .frame(maxWidth: .infinity, minHeight: compact ? 43 : 96, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress()).focusEffectDisabled().focused($routeFocused)
            .disabled(automatic || node.isInformational || (!store.canRoute && store.pendingNodeID == nil))
            .allowsHitTesting(mayChoose)
            .accessibilityIdentifier("tile." + node.id)
            .accessibilityLabel(node.displayTitle + "，" + node.displayMeta + (pending ? "，切换中" : ""))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(node.name + "\n" + node.locationHelp)

            if compact {
                HStack(spacing: 6) {
                    if let badge = node.multiplierBadge {
                        multiplierPill(badge)
                    }
                    favorite
                    LatencyButton(store: store, node: node)
                        .fixedMetricSlot(width: TelemetryLayout.latencyPillWidth)
                }.padding(.trailing, 12)
            } else {
                VStack(alignment: .trailing, spacing: 0) {
                    favorite
                    Spacer()
                    HStack(spacing: 5) {
                        if let badge = node.multiplierBadge {
                            multiplierPill(badge)
                        }
                        LatencyButton(store: store, node: node)
                            .fixedMetricSlot(width: TelemetryLayout.latencyPillWidth)
                    }
                }.frame(height: 74).padding(.trailing, 14)
            }
        }
        .background {
            if !compact {
                Color.clear.meridianGlass(.deckCard, cornerRadius: radius)
            }
        }
        .background {
            if selected {
                shape.fill(
                    LinearGradient(
                        colors: dark
                            ? [Color.white.opacity(0.10), P.sky.opacity(0.12)]
                            : [Color.white.opacity(0.96), Color(rgb: 0xECF5FD, opacity: 0.92)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            } else if hovering && mayChoose {
                shape.fill((dark ? Color.white : Color(rgb: 0x0F172A)).opacity(dark ? 0.05 : 0.03))
            } else if node.isInformational {
                shape.fill(P.recessed.opacity(0.45))
            }
        }
        .overlay(alignment: .leading) {
            if selected {
                Capsule()
                    .fill(LinearGradient(colors: [P.jade, P.sky], startPoint: .top, endPoint: .bottom))
                    .frame(width: 3.4, height: compact ? 22 : 44)
                    .padding(.leading, compact ? 4 : 5.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            shape.strokeBorder(
                selected ? P.sky.opacity(dark ? 0.62 : 0.48)
                    : routeFocused ? P.sky.opacity(0.42)
                    : (hovering && mayChoose ? P.borderStrong : .clear),
                lineWidth: selected ? 1.15 : 0.85
            )
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            if compact && !selected { Hairline().padding(.horizontal, 10).allowsHitTesting(false) }
        }
        .shadow(
            color: P.sky.opacity(!compact && hovering && mayChoose ? (dark ? 0.16 : 0.10) : 0),
            radius: 10,
            y: 4
        )
        .offset(y: (!compact && hovering && mayChoose && !reduceMotion) ? -1.2 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: selected)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("切换至此节点", action: choose).disabled(!mayChoose)
            Button("单独测速") { store.ping([node]) }.disabled(!store.canPing)
            Button(saved ? "取消收藏" : "收藏") { store.toggleFavorite(node) }
            Divider()
            Button("复制节点名称") { store.copyNodeName(node) }
        }
    }

    private func multiplierPill(_ text: String) -> some View {
        let high = (node.rateMultiplier ?? 1) > 1.5
        let tone: Tone = high ? .rose : .sky
        return Text(text)
            .font(.telemetry(10.5, .semibold))
            .foregroundStyle(tone.ink)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(tone.soft, in: Capsule())
            .allowsHitTesting(false)
    }

    private func choose() {
        guard mayChoose else { return }
        store.selectNode(node, group: store.groupTab)
    }

    private var favorite: some View {
        Button { store.toggleFavorite(node) } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .font(.ui(12.5, .medium))
                .foregroundStyle(saved ? P.coral : P.inkSecondary)
                .opacity(saved ? 1 : (hovering || starFocused ? 0.85 : (compact ? 0 : 0.26)))
                .frame(width: 24, height: 24)
                .background(starFocused ? P.coralWash : Color.clear, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress()).focused($starFocused).focusEffectDisabled()
        .accessibilityLabel((saved ? "取消收藏 " : "收藏 ") + node.displayTitle)
        .accessibilityIdentifier("favorite." + node.id)
        .help(saved ? "取消收藏" : "收藏节点")
    }

    @ViewBuilder private var indicator: some View {
        if pending {
            ProgressView().controlSize(.mini).frame(width: 14)
        } else if selected {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(P.jade)
                .font(.ui(13.5, .semibold)).frame(width: 15)
        }
    }

    private var card: some View {
        let regTone = FlightCodes.regionTone(node.region)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(FlightCodes.regionBadgeCode(node.region))
                    .font(.telemetry(10.2, .bold))
                    .foregroundStyle(regTone.ink)
                    .frame(width: 27, height: 20)
                    .background(regTone.wash, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(node.displayTitle)
                    .font(.ui(13.4, selected ? .bold : .semibold))
                    .foregroundStyle(node.isInformational ? P.inkSecondary : P.inkPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .truncationMode(.middle)
                indicator
                Spacer(minLength: 0)
            }
            .padding(.trailing, 26).frame(height: 36)

            HStack(spacing: 7) {
                let verified = node.verifiedPlace != nil
                Text(node.protocolLabel)
                    .font(.telemetry(10.5, .semibold))
                    .foregroundStyle(selected ? P.skyInk : P.inkSecondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(selected ? P.skySoft : P.recessed, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                Text(node.placeSummary)
                    .font(.ui(11.3, verified ? .medium : .regular))
                    .foregroundStyle(verified ? P.inkPrimary.opacity(0.84) : P.inkSecondary)
                    .lineLimit(1)
                if let score = node.quality.score {
                    let good = score >= 80
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(good ? P.jade : P.coral)
                            .frame(width: 5.2, height: 5.2)
                        Text("\(score)分")
                            .font(.telemetry(10.8, .semibold))
                            .foregroundStyle(good ? P.jadeInk : P.coralInk)
                    }
                    .fixedSize()
                }
            }
            .padding(.trailing, 82).frame(height: 22)
        }
        .padding(.vertical, 12)
        .padding(.leading, selected ? 17 : 15)
        .padding(.trailing, 15)
    }

    private var row: some View {
        HStack(spacing: 10) {
            RegionMark(region: node.region, size: 15)
            Text(node.displayTitle)
                .font(.ui(13, selected ? .semibold : .medium))
                .foregroundStyle(node.isInformational ? P.inkSecondary : P.inkPrimary)
                .lineLimit(1).truncationMode(.middle)
            indicator
            Spacer(minLength: 4)
            Text(node.displayMeta).foregroundStyle(P.inkSecondary)
                .frame(width: 185, alignment: .leading).lineLimit(1)
            Text(node.quality.score.map { "质量 \($0)" } ?? "")
                .font(.ui(11.5, .medium)).foregroundStyle(P.jadeInk).frame(width: 64, alignment: .leading)
        }
        .padding(.leading, selected ? 17 : 14).padding(.trailing, 128).frame(height: 43)
    }
}
