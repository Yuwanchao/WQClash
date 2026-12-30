import AppKit
import SwiftUI
import MeridianCore

struct PortConflictRequest: Identifiable {
    enum Intent: Equatable {
        case inspect
        case apply(closeAfter: Bool)
        case start(UUID, systemProxy: Bool)

        var activatesSystemProxy: Bool {
            if case .start(_, true) = self { return true }
            return false
        }

        var waitTitle: String {
            activatesSystemProxy ? "空闲后接入系统代理" : "后台等待"
        }

        var whenFree: String? {
            switch self {
            case .inspect: nil
            case .apply: "自动切换端口"
            case .start(_, false): "自动启动内核"
            case .start(_, true): "启动内核并接入系统代理"
            }
        }
    }

    let id = UUID()
    let port: UInt16
    let intent: Intent

    var applyTitle: String? {
        switch intent {
        case .inspect: nil
        case .apply(let close): close ? "应用并完成" : "应用 \(port)"
        case .start(_, let proxy): proxy ? "重试并开启系统代理" : "重试启动"
        }
    }
}

struct PortConflictView: View {
    let request: PortConflictRequest
    let canApply: Bool
    let onBack: () -> Void
    let onApply: () -> Void
    let onWait: (PortInspection) -> Void

    @MainActor private struct Confirmation {
        let owner: PortOwner
        let action: PortAction
        var application: NSRunningApplication?

        var title: String { application == nil ? action.title : "退出 Clash Verge" }

        static func controller(for owner: PortOwner) -> NSRunningApplication? {
            guard let id = owner.managingApplicationID else { return nil }
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier:id)
            guard apps.count == 1, let app = apps.first, !app.isTerminated,
                  app.executableURL?.lastPathComponent == "clash-verge" else { return nil }
            return app
        }

        var message: String {
            var text: String
            if let application {
                text = "向 \(application.localizedName ?? "Clash Verge")（PID \(application.processIdentifier)）发送正常退出请求。它的内核正在使用端口 \(owner.port)，退出可能中断连接。不会卸载或停用后台服务。"
            } else {
                text = "\(owner.title)（PID \(owner.pid)）正在使用端口 \(owner.port)。结束它会中断相关连接。"
                if owner.managingApplicationID != nil { text += "如果 Clash Verge 仍在运行，内核可能重新启动。" }
            }
            if PortInspector.systemProxyUses(owner.port) {
                text += "系统代理正在使用此端口，继续可能导致整机断网。建议先在原应用中关闭系统代理。"
            }
            if action == .force { text += "强制结束可能丢失未保存的数据。" }
            if application == nil && owner.requiresAdministrator { text += "结束此进程需要管理员授权。" }
            return text
        }

        func perform() async throws {
            guard let application else {
                try await PortInspector.end(owner,action:action)
                return
            }
            let current = try await PortInspector.inspect(owner.port)
            try Task.checkCancellation()
            guard current.owners.contains(owner), !application.isTerminated,
                  Self.controller(for:owner) == application else { throw PortActionError.changed }
            guard application.terminate() else { throw PortActionError.denied }
        }
    }

    @State private var inspection: PortInspection?
    @State private var confirmation: Confirmation?
    @State private var checking = false
    @State private var notice: String?
    @State private var usedBySystem = false
    @State private var ending: Confirmation?
    @State private var controllers: [pid_t:NSRunningApplication] = [:]
    @State private var lastOwner: PortOwner?
    @State private var revision = 0

    private var title: String {
        let port = String(request.port)
        if ending != nil { return "正在处理端口 \(port)" }
        guard let inspection else { return "检测端口 \(port)" }
        if inspection.isFree { return "端口 \(port) 已空闲" }
        if inspection.waitingForRelease { return "端口 \(port) 等待释放" }
        return request.applyTitle == nil ? "端口 \(port) 正在使用" : "端口 \(port) 已被占用"
    }

    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            HStack(spacing:10) {
                MeridianMark().frame(width:26,height:26)
                Text(title).font(.ui(17,.semibold)).accessibilityIdentifier("port.status")
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Text("127.0.0.1").font(.telemetry(12)).foregroundStyle(P.inkSecondary)
            }

            if let inspection {
                if inspection.isFree {
                    Label("TCP 和 UDP 均可用。",systemImage:"checkmark.circle.fill")
                        .font(.ui(13,.medium)).foregroundStyle(P.jadeInk)
                } else if inspection.waitingForRelease {
                    waiting(inspection)
                } else if inspection.owners.count <= 1 {
                    owners(inspection)
                } else {
                    ViewThatFits(in:.vertical) {
                        owners(inspection).fixedSize(horizontal:false, vertical:true)
                        ScrollView { owners(inspection).padding(.trailing,5) }
                    }
                    .frame(maxHeight:385)
                }
            } else if notice == nil {
                Text("正在查找本机的监听进程…").foregroundStyle(P.inkSecondary)
            }

            if let notice {
                Label(notice,systemImage:"info.circle")
                    .foregroundStyle(P.coralInk).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("port.notice")
            } else if usedBySystem, inspection?.isFree == true {
                Label("系统代理仍指向这个空闲端口，请及时启动代理或关闭系统代理。",systemImage:"exclamationmark.triangle")
                    .foregroundStyle(P.coralInk).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            } else if usedBySystem, inspection?.owners.contains(where: { $0.protection == nil }) == true {
                Label("系统代理正在使用此端口，直接结束进程可能导致断网。\n请先在原应用中关闭系统代理，再停止后台服务。",systemImage:"exclamationmark.triangle")
                    .foregroundStyle(P.coralInk).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            } else if let inspection, inspection.owners.contains(where: { $0.protection == nil }) {
                Text(!controllers.isEmpty
                     ? "建议先退出 Clash Verge。只关闭窗口或结束内核，后台服务可能再次占用端口。"
                     : "建议先在原应用里停止服务。关闭窗口后，后台服务仍可能运行，或再次启动内核。")
                    .foregroundStyle(P.inkSecondary).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            }
            HStack(spacing:10) {
                Button("返回设置", action:onBack).buttonStyle(OutlineAction())
                    .accessibilityIdentifier("port.back").disabled(ending != nil)
                Spacer()
                Button("重新检测") { Task { await refresh() } }
                    .buttonStyle(OutlineAction())
                    .disabled(checking).accessibilityIdentifier("port.refresh")
                if inspection?.isFree == true, let title = request.applyTitle {
                    Button(title, action:onApply).buttonStyle(OutlineAction(filled:true))
                        .disabled(!canApply || checking).accessibilityIdentifier("port.use")
                } else if request.intent.whenFree != nil, let inspection, !inspection.isFree {
                    Button(request.intent.waitTitle) { onWait(inspection) }
                        .buttonStyle(OutlineAction(filled:true)).disabled(!canApply || checking)
                        .accessibilityIdentifier("port.await")
                }
            }
        }
        .font(.ui(12)).padding(24).frame(width:508)
        .task {
            await refresh()
            while !Task.isCancelled {
                let fast = inspection?.waitingForRelease == true || inspection?.isFree == true
                do { try await Task.sleep(for:.milliseconds(fast ? 800 : 2000)) }
                catch { return }
                if !checking, confirmation == nil { await refresh(automatic:true) }
            }
        }
        .onDisappear { revision += 1 }
        .interactiveDismissDisabled(ending != nil)
        .onExitCommand { if ending == nil && confirmation == nil { onBack() } }
        .alert("确认\(confirmation?.title ?? "")？", isPresented:Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting:confirmation) { target in
            Button("取消",role:.cancel) {}
            Button(target.title,role:.destructive) {
                Task { await refresh(after:target) }
            }
        } message: { target in
            if let action = request.intent.whenFree {
                Text(target.message + "确认后 WQClash 会在后台等待，端口空闲后\(action)。")
            } else {
                Text(target.message)
            }
        }
    }

    private func waiting(_ report: PortInspection) -> some View {
        VStack(alignment:.leading,spacing:10) {
            let transports = report.unidentified.map(\.rawValue).joined(separator:"、")
            Label(report.closingTCP > 0 ? report.progressText : "\(transports) 暂时无法绑定，正在自动复查",systemImage:"clock.arrow.circlepath")
                .font(.ui(13,.medium)).foregroundStyle(P.coralInk)
            if let lastOwner {
                Text("上次占用　\(lastOwner.title) · PID \(String(lastOwner.pid))")
                    .font(.ui(12,.medium)).lineLimit(1).truncationMode(.middle)
            }
            Text(report.closingTCP > 0
                 ? "macOS 正在回收旧连接，无需再结束进程。端口可用时这里会自动更新。"
                 : "未找到可结束的进程。端口释放或有新进程接管时，这里会自动更新。")
                .foregroundStyle(P.inkSecondary).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }
        .padding(16).frame(maxWidth:.infinity,alignment:.leading)
        .meridianGlass(.deckCard,cornerRadius:16)
        .accessibilityIdentifier("port.waiting")
    }

    private func owners(_ report: PortInspection) -> some View {
        VStack(alignment:.leading,spacing:10) {
            ForEach(report.owners) { owner in
                let controller = controllers[owner.pid]
                VStack(alignment:.leading,spacing:10) {
                    HStack(spacing:6) {
                        Text(owner.title).font(.ui(14,.semibold)).lineLimit(1).truncationMode(.middle)
                            .help(owner.title)
                        Spacer(minLength:0)
                        ForEach(owner.transports,id:\.rawValue) { Tag(title:$0.rawValue,tone:.sky) }
                    }
                    HStack(spacing:9) {
                        Text("PID \(String(owner.pid))").font(.telemetry(12,.medium)).textSelection(.enabled)
                        if let parent = owner.parentName {
                            Text("由 \(parent) 启动").lineLimit(1).truncationMode(.middle).help(parent)
                        }
                        if controller != nil && owner.requiresAdministrator {
                            Spacer(minLength:0)
                            Label("结束内核需授权",systemImage:"lock.shield").foregroundStyle(P.coralInk)
                        }
                    }.foregroundStyle(P.inkSecondary)
                    if !owner.path.isEmpty {
                        Text(owner.path).font(.telemetry(11)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(P.inkSecondary).help(owner.path).textSelection(.enabled)
                    }
                    Hairline()
                    if let reason = owner.protection {
                        Label(reason,systemImage:"lock").foregroundStyle(P.inkSecondary)
                            .fixedSize(horizontal:false,vertical:true)
                    } else {
                        HStack(spacing:8) {
                            if let controller {
                                Button("退出 Clash Verge…") {
                                    confirmation = Confirmation(owner:owner,action:.quit,application:controller)
                                }
                                .buttonStyle(OutlineAction()).accessibilityIdentifier("port.app.\(owner.pid)")
                                .help("请求退出 \(controller.localizedName ?? "Clash Verge")，不会停用后台服务。")
                            } else if owner.requiresAdministrator {
                                Label("结束时需管理员授权",systemImage:"lock.shield").foregroundStyle(P.coralInk)
                            }
                            Spacer(minLength:0)
                            Button(controller == nil ? "请求退出…" : "退出内核…") { confirmation = Confirmation(owner:owner,action:.quit) }
                                .buttonStyle(OutlineAction()).accessibilityIdentifier("port.quit.\(owner.pid)")
                            Button("强制结束…") { confirmation = Confirmation(owner:owner,action:.force) }
                                .buttonStyle(OutlineAction(tone:.rose)).accessibilityIdentifier("port.force.\(owner.pid)")
                        }.disabled(checking || !canApply)
                    }
                }
                .padding(16).frame(maxWidth:.infinity,alignment:.leading)
                .meridianGlass(.deckCard,cornerRadius:16)
            }
            if !report.unidentified.isEmpty {
                let transports = report.unidentified.map(\.rawValue).joined(separator:"、")
                Label("\(transports) 暂时无法绑定，正在自动复查。",systemImage:"clock.arrow.circlepath")
                    .foregroundStyle(P.coralInk).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    @MainActor private func refresh(after target: Confirmation? = nil, automatic: Bool = false) async {
        guard !checking, !Task.isCancelled else { return }
        if !automatic {
            revision += 1
            checking = true
            ending = target
            notice = nil
        }
        let ticket = revision
        defer {
            if !automatic { checking = false; ending = nil }
        }
        var actionError: String?
        if let target {
            do {
                try await target.perform()
                try await Task.sleep(for:.milliseconds(450))
            } catch {
                actionError = error.localizedDescription
            }
        }
        do {
            let current = try await PortInspector.inspect(request.port)
            // A manual refresh or confirmation supersedes an older background sample.
            guard !Task.isCancelled, ticket == revision, !automatic || confirmation == nil else { return }
            let previous = inspection
            inspection = current
            usedBySystem = PortInspector.systemProxyUses(request.port)
            let previousControllers = controllers
            controllers = current.owners.reduce(into: [:]) { apps, owner in
                apps[owner.pid] = Confirmation.controller(for:owner)
            }

            if current != previous || !automatic {
                notice = actionError
                if let owner = current.owners.first, actionError == nil {
                    if let lastOwner, owner.pid != lastOwner.pid,
                       previous?.owners.contains(where:{ $0.pid == owner.pid }) != true {
                        let change = "PID \(lastOwner.pid) → \(owner.pid)"
                        notice = owner.managingApplicationID != nil && owner.path == lastOwner.path
                            ? "Clash Verge 内核已重新启动（\(change)）。请先退出 Clash Verge。"
                            : "端口已由新进程接管（\(change)），请核对当前占用程序。"
                    } else if let target, current.owners.contains(target.owner) {
                        notice = "已发送退出请求，正在等待端口释放。"
                    }
                }
                if current.owners.count == 1 { lastOwner = current.owners.first }
                else if current.owners.count > 1 { lastOwner = nil }
            }
            if actionError == nil, let owner = current.owners.first,
               previousControllers[owner.pid]?.isTerminated == true, controllers[owner.pid] == nil,
               owner.managingApplicationID != nil {
                notice = "Clash Verge 已退出，后台内核仍在使用端口。若持续占用，可单独结束内核。"
            }

            // A delayed system-proxy activation needs explicit confirmation.
            // An inspection alone never schedules a change.
            if request.intent.whenFree != nil, actionError == nil, canApply,
               target != nil || (current.owners.isEmpty && !request.intent.activatesSystemProxy) {
                onWait(current)
            }
        } catch {
            guard !Task.isCancelled, ticket == revision, !automatic || confirmation == nil else { return }
            inspection = nil
            notice = error.localizedDescription
        }
    }
}
