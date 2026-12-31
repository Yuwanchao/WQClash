import SwiftUI
import MeridianCore

enum NodesDensity: String, CaseIterable {
    case grid, list
    var icon: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
    var label: String { self == .grid ? "卡片网格" : "紧凑列表" }
}

/// The same bounded picker serves the console and the node toolbar, including
/// subscriptions with more regions than will fit in a single popover.
struct RegionPickerMenu: View {
    let counts: [Region:Int]
    var saved = 0
    let selected: NodeFilter.Scope
    let select: (NodeFilter.Scope) -> Void

    var body: some View {
        let areas = Region.allCases.filter { $0 != .all && counts[$0] != nil }
        let rows = 1 + areas.count + (saved == 0 ? 0 : 1)
        VStack(alignment:.leading,spacing:3) {
            Text("筛选航线地区").font(.ui(11.5)).foregroundStyle(P.inkTertiary)
                .padding(.horizontal,10).padding(.vertical,5)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing:1) {
                        row(.region(.all),title:"全部地区",count:counts[.all] ?? counts.values.reduce(0,+))
                        if saved > 0 { row(.favorites,title:"★  常用",count:saved) }
                        ForEach(areas,id:\.self) { area in
                            row(.region(area),title:area.flag + "  " + area.label,count:counts[area] ?? 0)
                        }
                    }
                }
                .frame(height:CGFloat(min(10,rows))*32)
                .onAppear { scroll.scrollTo(selected,anchor:.center) }
            }
        }
        .padding(6).frame(width:192).meridianGlass(.popover,cornerRadius:12).visualBase().focusEffectDisabled()
    }

    private func row(_ scope:NodeFilter.Scope,title:String,count:Int) -> some View {
        GhostRow(title:title,trailing:String(count),selected:scope == selected) { select(scope) }.id(scope)
    }
}

struct NodePickerBar: View {
    @Binding var filter: NodeFilter
    @Binding var density: NodesDensity
    let nodes: [FlightNode]
    let matches: Int
    let favorites: Set<String>
    let canReveal: Bool
    var focusTick = 0
    var onSubmitSingle: () -> Void = {}
    let reveal: () -> Void
    @State private var showOrder = false
    @State private var showRegions = false
    @State private var chipWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            search
            regions
            sortMenu
            Button(action: reveal) {
                Image(systemName: "scope")
                    .font(.ui(13.5, .medium))
                    .foregroundStyle(P.skyInk)
                    .frame(width: 30, height: 30)
                    .background(
                        scheme == .dark ? Color.white.opacity(0.065) : Color.white.opacity(0.78),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(P.hairline, lineWidth: 0.7)
                    )
            }
            .buttonStyle(SoftPress()).focusEffectDisabled().disabled(!canReveal).opacity(canReveal ? 1 : 0.45)
            .accessibilityIdentifier("nodes.reveal").accessibilityLabel("定位当前节点")
            .help("滚动到本组当前节点，必要时清除筛选")
            layouts
        }
        .frame(height: 34)
        .onChange(of: focusTick) { _, _ in searching = true }
    }

    private var search: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(searching ? P.skyInk : P.inkTertiary)
            TextField("搜索名称、拼音 (dongjing)、协议…", text: $filter.query)
                .focused($searching).textFieldStyle(.plain).focusEffectDisabled()
                .accessibilityLabel("搜索节点、拼音或协议").accessibilityIdentifier("nodes.search")
                .onSubmit { if matches == 1 { onSubmitSingle() } }
                .onExitCommand {
                    if filter.query.isEmpty { searching = false } else { filter.query = "" }
                }
            if !filter.query.isEmpty {
                Text(String(matches)).font(.telemetry(11, .medium)).foregroundStyle(P.skyInk)
                Button { filter.query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(P.inkSecondary)
                }
                .accessibilityLabel("清除搜索").accessibilityIdentifier("nodes.clearSearch")
            } else if !searching {
                Text("⌘F")
                    .font(.telemetry(10, .medium))
                    .foregroundStyle(P.inkTertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(P.recessed, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .padding(.horizontal, 11).frame(width: 264, height: 32)
        .background(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.80), in: shape)
        .overlay(shape.strokeBorder(P.controlBorder, lineWidth: 0.9).allowsHitTesting(false))
        .meridianFocusRing(shape, active: searching)
    }

    private var regions: some View {
        let counts = Dictionary(grouping:nodes,by:\.region).mapValues(\.count)
        let saved = nodes.filter { favorites.contains($0.id) }.count
        let areas = Region.allCases.filter { counts[$0] != nil }
        let overflow = availableWidth > 0 && chipWidth > availableWidth
        return HStack(spacing:3) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing:5) {
                        chip(.region(.all),label:"全部",count:nodes.count)
                        if saved > 0 { chip(.favorites,label:"常用",count:saved) }
                        ForEach(areas,id:\.self) { area in
                            chip(.region(area),label:area.label,count:counts[area] ?? 0)
                        }
                    }
                    .onGeometryChange(for:CGFloat.self,of:{ $0.size.width }) { chipWidth = $0 }
                    .padding(.trailing,overflow ? 12 : 0)
                }
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops:[.init(color:.black,location:0.96),.init(color:overflow ? .clear : .black,location:1)],
                                     startPoint:.leading,endPoint:.trailing))
                .onChange(of:filter.scope) { _,scope in
                    withAnimation(reduceMotion ? nil : .easeOut(duration:0.17)) { scroll.scrollTo(scope,anchor:.center) }
                }
            }
            if overflow {
                Button { showRegions.toggle() } label: {
                    Image(systemName:"chevron.down").font(.ui(10,.medium)).foregroundStyle(P.inkSecondary)
                        .frame(width:24,height:28).contentShape(Rectangle())
                }
                .buttonStyle(SoftPress()).focusEffectDisabled().help("查看全部地区")
                .accessibilityIdentifier("nodes.regions").accessibilityLabel("查看全部地区")
                .meridianPopover(isPresented:$showRegions,arrowEdge:.bottom) {
                    RegionPickerMenu(counts:counts,saved:saved,selected:filter.scope) { scope in
                        filter.scope = scope
                        showRegions = false
                    }
                }
            }
        }
        .onGeometryChange(for:CGFloat.self,of:{ $0.size.width }) { availableWidth = $0 }
        .onChange(of:saved) { _,value in
            if value == 0 && filter.scope == .favorites { filter.scope = .region(.all) }
        }
        .onChange(of:counts) { _,updated in
            if case .region(let region) = filter.scope, region != .all, updated[region] == nil {
                filter.scope = .region(.all)
            }
        }
    }

    private func chip(_ value: NodeFilter.Scope, label: String, count: Int) -> some View {
        let dark = scheme == .dark
        let active = value == filter.scope
        let isFav = value == .favorites
        return Button { filter.scope = value } label: {
            HStack(spacing: 5) {
                if isFav {
                    Image(systemName: "star.fill")
                        .font(.ui(10))
                        .foregroundStyle(active ? Color(rgb: 0xF5C29B) : P.coralInk)
                }
                Text(label).font(.ui(12, active || isFav ? .semibold : .medium))
                Text(String(count))
                    .font(.telemetry(11, .medium))
                    .foregroundStyle(active ? Color.white : (isFav ? P.coralInk : P.inkTertiary))
            }
            .foregroundStyle(active ? Color.white : (isFav ? P.coralInk : P.inkPrimary))
            .padding(.horizontal, 11.5).frame(height: 30)
            .background {
                if active {
                    Capsule().fill(P.dockActiveGradient)
                } else {
                    Capsule().fill(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.76))
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    active ? Color.white.opacity(0.18) : P.hairline,
                    lineWidth: 0.75
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPress()).fixedSize().id(value)
        .accessibilityIdentifier("nodes.scope." + label)
        .accessibilityLabel("\(label)，\(count) 个节点").accessibilityAddTraits(active ? .isSelected : [])
    }

    private var sortMenu: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { showOrder.toggle() } label: {
            HStack(spacing: 5) {
                if filter.hideFailed {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .foregroundStyle(P.jadeInk)
                }
                Text(filter.order.rawValue)
                Image(systemName: "chevron.down").font(.ui(9, .semibold)).foregroundStyle(P.inkSecondary)
            }
            .font(.ui(12, .medium))
            .foregroundStyle(P.inkPrimary)
            .padding(.horizontal, 10.5).frame(height: 30)
            .background(dark ? Color.white.opacity(0.065) : Color.white.opacity(0.78), in: shape)
            .overlay(shape.strokeBorder(P.hairline, lineWidth: 0.7))
            .contentShape(shape)
        }
        .buttonStyle(SoftPress()).fixedSize().accessibilityIdentifier("nodes.order")
        .accessibilityLabel("排序与筛选，\(filter.order.rawValue)" + (filter.hideFailed ? "，隐藏失败节点" : ""))
        .meridianPopover(isPresented: $showOrder, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(NodeFilter.Order.allCases, id: \.self) { value in
                    GhostRow(title: value.rawValue, icon: value == .latency ? "bolt" : "list.number", selected: filter.order == value) {
                        filter.order = value
                        showOrder = false
                    }
                }
                Hairline().padding(.vertical, 3)
                GhostRow(title: "隐藏失败节点", icon: "eye.slash", selected: filter.hideFailed) {
                    filter.hideFailed.toggle()
                    showOrder = false
                }.accessibilityIdentifier("nodes.hideFailed")
            }
            .padding(6).frame(width: 180).meridianGlass(.popover, cornerRadius: 12).visualBase().focusEffectDisabled()
        }
    }

    private var layouts: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 0) {
            ForEach(NodesDensity.allCases, id: \.self) { item in
                Button { density = item } label: {
                    Image(systemName: item.icon).font(.ui(12.5, .medium)).frame(width: 28, height: 25)
                        .foregroundStyle(item == density ? P.inkPrimary : P.inkTertiary)
                        .background {
                            if item == density {
                                thumbShape
                                    .fill(MeridianSurfaceFill.activePill(dark: scheme == .dark))
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(thumbShape)
                }
                .buttonStyle(SoftPress()).focusEffectDisabled().help(item.label)
                .accessibilityLabel(item.label).accessibilityIdentifier("nodes." + item.rawValue)
                .accessibilityAddTraits(item == density ? .isSelected : [])
            }
        }
        .padding(2.5)
        .background(P.recessed.opacity(0.95), in: shape)
        .overlay(shape.strokeBorder(P.hairline, lineWidth: 0.65))
        .fixedSize()
    }
}
