import SwiftUI
import UniformTypeIdentifiers
import MeridianCore

private struct FormHeader: View {
    let title: String
    let help: String
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            Text(title).font(.ui(17,.semibold)).lineLimit(2)
            Text(help).font(.ui(12)).foregroundStyle(P.inkSecondary).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct FormFooter: View {
    var error: String?
    let working: Bool
    let action: String
    var enabled = true
    let cancel: () -> Void
    let save: () -> Void
    var body: some View {
        HStack(spacing:10) {
            if let error {
                Text(error).foregroundStyle(P.roseInk).lineLimit(3).fixedSize(horizontal:false,vertical:true)
                    .announceStatus(error, priority: .alert)
            }
            Spacer()
            if working { ProgressView().controlSize(.small) }
            Button("取消",action:cancel).buttonStyle(OutlineAction()).keyboardShortcut(.cancelAction)
            Button(working ? "校验中…" : action,action:save)
                .buttonStyle(OutlineAction(filled:true))
                .keyboardShortcut("s",modifiers:.command)
                .disabled(!enabled || working)
        }
    }
}

private struct RevealableURLField: View {
    @Binding var text: String
    @Binding var revealed: Bool
    var identifier: String? = nil
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if revealed {
                    TextField("https://…", text: $text)
                } else {
                    SecureField("https://…", text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.ui(13))
            .accessibilityLabel("HTTPS 订阅链接")
            .onSubmit(submit)
            .applyIdentifier(identifier)

            Button { revealed.toggle() } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .font(.ui(12))
                    .foregroundStyle(P.inkSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(revealed ? "隐藏链接" : "显示链接")
            .accessibilityLabel(revealed ? "隐藏订阅链接" : "显示订阅链接")
        }
        .padding(.leading, 12).padding(.trailing, 8).frame(height: 35)
        .background(P.recessed, in: RoundedRectangle(cornerRadius: 10))
    }
}

private extension View {
    @ViewBuilder func applyIdentifier(_ id: String?) -> some View {
        if let id { self.accessibilityIdentifier(id) } else { self }
    }
    func inputSurface() -> some View {
        textFieldStyle(.plain)
            .font(.ui(13))
            .padding(.horizontal,12).frame(height:35)
            .background(P.recessed,in:RoundedRectangle(cornerRadius:10))
    }
}

struct ProfileForm: View {
    @Bindable var store: AppStore
    private enum Kind: String, CaseIterable { case remote = "订阅链接", file = "本地文件", paste = "粘贴 YAML" }
    @State private var kind = Kind.remote
    @State private var name = ""
    @State private var address = ""
    @State private var showAddress = false
    @State private var yaml = ""
    @State private var file: URL?
    @State private var choosing = false
    @State private var working = false
    @State private var submitTask: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            FormHeader(title:"导入订阅",help:"支持 HTTPS 订阅链接（含跳转与 Base64 编码）和 Clash YAML。链接与节点配置仅保存在本机。")
            SlidingPill(items:Kind.allCases,selected:kind,label:{ $0.rawValue },height:30,itemWidth:90) {
                kind = $0
                error = nil
            }.disabled(working)
            VStack(alignment:.leading,spacing:12) {
                TextField("订阅名称（可选）",text:$name).inputSurface()
                switch kind {
                case .remote:
                    RevealableURLField(text: $address, revealed: $showAddress) {
                        if enabled { submit() }
                    }
                case .file:
                    HStack {
                        Image(systemName:"doc.text").foregroundStyle(P.teal)
                        Text(file?.lastPathComponent ?? "选择 .yaml 或 .yml 文件").lineLimit(1)
                        Spacer()
                        Button("选择文件…") { choosing = true }.buttonStyle(OutlineAction())
                    }.frame(height:35)
                case .paste:
                    YAMLField(text:$yaml).frame(height:210)
                        .background(P.recessed,in:RoundedRectangle(cornerRadius:12))
                }
            }
            .disabled(working)
            FormFooter(error:error,working:working,action:"校验并导入",enabled:enabled,
                       cancel:cancel,save:submit)
        }
        .padding(24).frame(width:510)
        .interactiveDismissDisabled(working)
        .onDisappear { submitTask?.cancel() }
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.yaml,.plainText]) { result in
            switch result {
            case .success(let selected): file = selected
            case .failure: error = "读取文件失败，请重新选择。"
            }
        }
    }

    private var enabled: Bool {
        switch kind {
        case .file: file != nil
        case .remote: !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .paste: !yaml.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        }
    }

    private func cancel() {
        submitTask?.cancel()
        submitTask = nil
        working = false
        store.sheet = nil
    }

    private func submit() {
        guard !working, !store.profileBusy, !store.switching, !store.busy else { return }
        error = nil
        working = true
        store.profileBusy = true
        submitTask = Task {
            defer {
                working = false
                store.profileBusy = false
                submitTask = nil
            }
            do {
                let item: ProfileRecord
                switch kind {
                case .remote:
                    item = try await store.vault.addRemote(name:name,address:address)
                case .file:
                    guard let file else { throw MeridianError.fileAccess }
                    item = try await store.vault.addFile(name:name,url:file)
                case .paste: item = try await store.vault.addLocal(name:name,yaml:yaml)
                }
                guard !Task.isCancelled else { return }
                await store.refreshProfiles()
                address = ""
                yaml = ""
                store.sheet = nil
                store.toast("已导入「\(item.name)」，点击启用即可连接")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? MeridianError)?.errorDescription ?? "导入失败，请检查来源、权限或网络。"
            }
        }
    }
}

struct SubscriptionLinkView: View {
    let store: AppStore
    let profile: ProfileRecord
    @State private var link = ""
    @State private var showLink = false
    @State private var working = false
    @State private var saveTask: Task<Void, Never>?
    @State private var error: String?

    private var canSave: Bool { !link.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }

    var body: some View {
        let titleText = !profile.remote
            ? "为「\(profile.name)」绑定订阅链接"
            : (profile.needsLink ? "补充「\(profile.name)」的订阅链接" : "更换「\(profile.name)」的订阅链接")
        let helpText = !profile.remote
            ? "绑定 HTTPS 订阅链接后，可随时一键更新节点与流量配额。现有覆写与选路记忆会自动保留。"
            : (profile.needsLink
               ? "本地只有这份订阅的节点配置。粘贴一次 HTTPS 链接，校验成功后保存在本机，今后可直接更新。现有节点和覆写可继续使用。"
               : "粘贴新的 HTTPS 链接。校验成功后会替换本机保存的链接和节点，并保留覆写。更新失败会保留原配置。")
        VStack(alignment: .leading, spacing: 16) {
            FormHeader(title: titleText, help: helpText)
            RevealableURLField(text: $link, revealed: $showLink, identifier: "profile.link") {
                if canSave { save() }
            }
            .disabled(working)
            if let error {
                Text(error).font(.ui(12)).foregroundStyle(P.roseInk)
                    .announceStatus(error, priority: .alert)
            }
            FormFooter(working: working, action:"保存并更新",
                       enabled: canSave,
                       cancel: cancel, save:save)
        }.padding(24).frame(width:478)
        .interactiveDismissDisabled(working)
        .onDisappear { saveTask?.cancel() }
    }

    private func cancel() {
        saveTask?.cancel()
        saveTask = nil
        working = false
        store.sheet = nil
    }

    private func save() {
        guard !working, !store.profileBusy, !store.switching, !store.busy else { return }
        working = true
        store.profileBusy = true
        error = nil
        saveTask = Task {
            defer {
                working = false
                store.profileBusy = false
                saveTask = nil
            }
            do {
                try await store.vault.refresh(profile.id, address:link)
                guard !Task.isCancelled else { return }
                link = ""
                await store.refreshProfiles()
                store.sheet = nil
                if !store.demo && store.proxyEnabled && store.activeProfileID == profile.id {
                    store.profileBusy = false
                    store.launchLive(profile:profile.id)
                } else { store.toast("已保存链接并更新订阅") }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? MeridianError)?.errorDescription ?? "订阅更新失败，原配置已保留。"
            }
        }
    }
}

struct OverrideEditor: View {
    @Bindable var store: AppStore
    var profile: ProfileRecord? = nil
    var sampleIndex: Int? = nil
    @State private var contents = ""
    @State private var previous = ""
    @State private var error: String?
    @State private var working = false
    @State private var saveTask: Task<Void, Never>?
    @State private var ready = false
    private var name: String { profile?.name ?? (sampleIndex == 1 ? "备用 · 日本住宅落地" : "主订阅 · 全球专线") }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            FormHeader(title:"覆写脚本 · \(name)",help:"使用 YAML 映射覆写此订阅。映射逐层合并，列表整体替换。清空并保存可恢复订阅原值。端口、TUN 及控制密钥由 WQClash 管理。")
            HStack {
                Text(profile == nil ? "演示覆写 · 仅本次会话" : "独立配置 · 更新订阅时保留")
                    .foregroundStyle(P.inkSecondary)
                Spacer()
                Button("还原编辑") { contents = previous; error = nil }.buttonStyle(OutlineAction(height:27))
                    .disabled(contents == previous || working)
                Button("清空") { contents = "" }.buttonStyle(OutlineAction(tone:.rose,height:27))
                    .disabled(contents.isEmpty || working)
            }
            YAMLField(text:$contents)
                .background(P.recessed,in:RoundedRectangle(cornerRadius:12))
                .frame(height:268).disabled(!ready || working)
            FormFooter(error:error,working:working,action:"保存覆写",enabled:ready,
                       cancel:cancel,save:save)
        }
        .padding(24).frame(width:558)
        .interactiveDismissDisabled(working)
        .onDisappear { saveTask?.cancel() }
        .task {
            do {
                if let profile { contents = try await store.vault.content(profile.id).overrides }
                if let sampleIndex, store.sampleOverrides.indices.contains(sampleIndex) {
                    contents = store.sampleOverrides[sampleIndex]
                }
                previous = contents
                ready = true
            } catch { self.error = "未能读取本地配置。" }
        }
    }

    private func cancel() {
        saveTask?.cancel()
        saveTask = nil
        working = false
        store.sheet = nil
    }

    private func save() {
        guard ready, !working, !store.profileBusy, !store.switching, !store.busy else { return }
        working = true
        store.profileBusy = true
        error = nil
        saveTask = Task {
            defer {
                working = false
                store.profileBusy = false
                saveTask = nil
            }
            do {
                if let profile {
                    try await store.vault.setOverrides(contents,for:profile.id)
                    guard !Task.isCancelled else { return }
                    await store.refreshProfiles()
                    store.sheet = nil
                    store.toast("已保存独立 YAML 覆写")
                    if !store.demo && store.proxyEnabled && store.activeProfileID == profile.id {
                        store.profileBusy = false
                        store.launchLive(profile:profile.id)
                    }
                    return
                } else if let sampleIndex, store.sampleOverrides.indices.contains(sampleIndex) {
                    let mode = try ConfigBuilder.modeOverride(contents)
                    store.sampleOverrides[sampleIndex] = contents
                    if store.demo && sampleIndex == store.sampleProfile, let mode { store.mode = mode }
                }
                store.sheet = nil
                store.toast("已保存独立 YAML 覆写")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? MeridianError)?.errorDescription ?? "保存失败，请检查配置。"
            }
        }
    }
}
