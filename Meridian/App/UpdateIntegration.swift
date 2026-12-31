import AppKit
import Foundation
import MeridianCore
import SwiftUI

enum UpdateStatus: Equatable {
    case idle
    case checking(manual: Bool)
    case downloading(AppUpdateManifest, progress: Double, manual: Bool)
    case ready(StagedAppUpdate)
    case installing(AppUpdateManifest)
    case upToDate(checkedAt: Date)
    case failed(String)

    var stagedUpdate: StagedAppUpdate? {
        if case .ready(let staged) = self { return staged }
        return nil
    }

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: true
        case .idle, .ready, .upToDate, .failed: false
        }
    }
}

extension AppStore {
    var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonempty ?? "1.6.2"
    }

    var currentAppBuild: Int {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Int(raw) ?? 31
    }

    var updateRepository: String {
        (Bundle.main.object(forInfoDictionaryKey: "WQClashUpdateRepository") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonempty ?? AppUpdateSecurity.defaultRepository
    }

    var updatePublicKey: String {
        (Bundle.main.object(forInfoDictionaryKey: "WQClashUpdatePublicKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonempty ?? AppUpdateSecurity.defaultPublicKeyBase64
    }

    var visibleReadyUpdate: StagedAppUpdate? {
        guard case .ready(let staged) = updateStatus else { return nil }
        if let skipped = skippedUpdateVersion, !skipped.isEmpty,
           AppVersion(skipped) == AppVersion(staged.manifest.version) {
            return nil
        }
        return staged
    }

    func startUpdateService() {
        updateServiceStopped = false
        updateStartupTask?.cancel()
        let isolated = ProcessInfo.processInfo.environment["MERIDIAN_TEST_DIRECTORY"] != nil
        guard !isolated else {
            updateStartupTask = nil
            return
        }
        let version = currentAppVersion
        let build = currentAppBuild
        let pubKey = updatePublicKey
        updateStartupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.updateStartupTask = nil
                }
            }
            if let cached = await self.updater.restoreCachedStage(
                currentVersion: version,
                currentBuild: build,
                publicKeyBase64: pubKey
            ) {
                guard !Task.isCancelled, !self.updateServiceStopped, !self.installingUpdate else { return }
                if !self.updateStatus.isBusy {
                    self.updateStatus = .ready(cached)
                }
            }
            guard !Task.isCancelled, !self.updateServiceStopped, !self.installingUpdate else { return }
            self.rescheduleAutomaticUpdateLoop()
        }
    }

    func rescheduleAutomaticUpdateLoop() {
        updateLoopTask?.cancel()
        let isolated = ProcessInfo.processInfo.environment["MERIDIAN_TEST_DIRECTORY"] != nil
        guard automaticUpdates, !isolated, !updateServiceStopped, !installingUpdate else {
            updateLoopTask = nil
            return
        }
        updateLoopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            while !Task.isCancelled {
                guard let self, self.automaticUpdates, !self.updateServiceStopped, !self.installingUpdate else { return }
                if !self.updateStatus.isBusy {
                    await self.performUpdateCheck(manual: false)
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func checkForUpdates(manual: Bool = true) {
        guard !installingUpdate, !updateServiceStopped else { return }
        if manual && updateStatus.isBusy {
            toast("正在检查或准备新版本，请稍候…")
            return
        }
        updateCheckTask?.cancel()
        updateCheckTask = Task { [weak self] in
            await self?.performUpdateCheck(manual: manual)
        }
    }

    func skipReadyUpdate(_ version: String) {
        skippedUpdateVersion = version
        showUpdatePopover = false
        toast("已跳过 v\(version)，后续版本仍会自动提醒")
    }

    private func performUpdateCheck(manual: Bool) async {
        guard !installingUpdate, !updateServiceStopped else { return }
        updateCheckGeneration &+= 1
        let checkToken = updateCheckGeneration
        activeUpdateCheckGeneration = checkToken
        defer {
            if activeUpdateCheckGeneration == checkToken {
                activeUpdateCheckGeneration = nil
            }
        }

        let previousReady = updateStatus.stagedUpdate
        if manual {
            skippedUpdateVersion = nil
        }
        updateStatus = .checking(manual: manual)
        let proxyPort: UInt16? = (!demo && proxyEnabled && mode != .direct) ? session?.port : nil
        let repo = updateRepository
        let pubKey = updatePublicKey
        let curVersion = currentAppVersion
        let curBuild = currentAppBuild
        let skipped = manual ? nil : skippedUpdateVersion

        do {
            let outcome = try await updater.checkAndStage(
                repository: repo,
                publicKeyBase64: pubKey,
                currentVersion: curVersion,
                currentBuild: curBuild,
                skippedVersion: skipped,
                manual: manual,
                proxyPort: proxyPort
            ) { [weak self] manifest, progress in
                Task { @MainActor [weak self] in
                    guard let self,
                          !self.installingUpdate,
                          !self.updateServiceStopped,
                          self.activeUpdateCheckGeneration == checkToken else { return }
                    if case .downloading(let activeManifest, let activeProgress, _) = self.updateStatus,
                       activeManifest == manifest,
                       progress < activeProgress {
                        return
                    }
                    self.updateStatus = .downloading(manifest, progress: progress, manual: manual)
                }
            }
            guard !Task.isCancelled,
                  !installingUpdate,
                  !updateServiceStopped,
                  activeUpdateCheckGeneration == checkToken else { return }
            switch outcome {
            case .upToDate:
                updateStatus = .upToDate(checkedAt: .now)
                if manual {
                    toast("当前已是最新版本 v\(curVersion)")
                }
            case .skipped:
                updateStatus = previousReady.map(UpdateStatus.ready) ?? .idle
            case .ready(let staged):
                updateStatus = .ready(staged)
                telemetry.log("INFO", "新版本 v\(staged.manifest.version) (\(staged.manifest.build)) 已静默下载并通过 Ed25519 验签")
                if manual {
                    toast("新版本 v\(staged.manifest.version) 已就绪，可随时重启切换")
                }
            }
        } catch is CancellationError {
            guard !installingUpdate,
                  !updateServiceStopped,
                  activeUpdateCheckGeneration == checkToken else { return }
            if let previousReady {
                updateStatus = .ready(previousReady)
            } else {
                updateStatus = .idle
            }
        } catch {
            guard !installingUpdate,
                  !updateServiceStopped,
                  activeUpdateCheckGeneration == checkToken else { return }
            if let previousReady {
                updateStatus = .ready(previousReady)
                if manual {
                    let msg = (error as? AppUpdateError)?.errorDescription ?? "检查更新失败，请稍后重试。"
                    toast(msg)
                }
                return
            }
            if manual {
                let msg = (error as? AppUpdateError)?.errorDescription ?? "检查更新失败，请检查网络连接。"
                updateStatus = .failed(msg)
                toast(msg)
            } else {
                updateStatus = .idle
            }
        }
    }

    var installingUpdate: Bool {
        if case .installing = updateStatus { return true }
        return false
    }

    func applyStagedUpdate(_ staged: StagedAppUpdate) {
        guard !installingUpdate, !switching, !busy, !profileBusy else { return }
        showUpdatePopover = false
        showQuick = false
        if sheet != nil { sheet = nil }
        activeUpdateCheckGeneration = nil
        updateStartupTask?.cancel()
        updateStartupTask = nil
        updateLoopTask?.cancel()
        updateLoopTask = nil
        updateCheckTask?.cancel()
        updateCheckTask = nil
        updateStatus = .installing(staged.manifest)
        toast("正在校验并准备切换至 v\(staged.manifest.version)…")

        Task {
            let targetURL = Bundle.main.bundleURL
            let prestagedSibling: URL
            do {
                prestagedSibling = try await AppUpdateInstaller.prestageSibling(
                    from: staged,
                    alongside: targetURL
                )
            } catch let error as AppUpdateError {
                updateStatus = .ready(staged)
                rescheduleAutomaticUpdateLoop()
                if case .readOnlyInstallLocation(let appURL) = error {
                    NSWorkspace.shared.activateFileViewerSelecting([appURL])
                }
                issue = error.errorDescription
                return
            } catch {
                updateStatus = .ready(staged)
                rescheduleAutomaticUpdateLoop()
                issue = AppUpdateError.swapFailed.errorDescription
                return
            }

            let stopped = await stop()
            guard stopped else {
                AppUpdateInstaller.cleanPrestagedSibling(prestagedSibling)
                switching = false
                updateStatus = .ready(staged)
                rescheduleAutomaticUpdateLoop()
                return
            }

            do {
                try AppUpdateInstaller.spawnDetachedSwapper(
                    prestagedSiblingURL: prestagedSibling,
                    targetAppURL: targetURL,
                    stageDirectoryToClean: staged.stageDirectory
                )
                stoppedForUpdate = true
                NSApp.terminate(nil)
            } catch {
                AppUpdateInstaller.cleanPrestagedSibling(prestagedSibling)
                switching = false
                updateServiceStopped = false
                updateStatus = .ready(staged)
                rescheduleAutomaticUpdateLoop()
                issue = AppUpdateError.swapFailed.errorDescription
            }
        }
    }
}

struct UpdateReadyCapsule: View {
    @Bindable var store: AppStore
    @Environment(\.colorScheme) private var scheme

    private var statusAnnouncement: String? {
        if case .installing(let manifest) = store.updateStatus {
            return "正在切换 v\(manifest.version)…"
        } else if let staged = store.visibleReadyUpdate {
            return "新版本 v\(staged.manifest.version) 已就绪，可重启切换"
        }
        return nil
    }

    var body: some View {
        let dark = scheme == .dark
        Group {
            if case .installing(let manifest) = store.updateStatus {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text("正在切换 v\(manifest.version)…")
                        .font(.ui(11.6, .semibold))
                        .foregroundStyle(P.jadeInk)
                }
                .padding(.horizontal, 13)
                .frame(height: 33)
                .meridianGlass(.spatialSheet, cornerRadius: 16.5)
            } else if let staged = store.visibleReadyUpdate {
                Button {
                    store.showUpdatePopover.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(P.jadeInk)
                        Text("新版本 v\(staged.manifest.version) 已就绪")
                            .font(.ui(11.6, .semibold))
                            .foregroundStyle(P.inkPrimary)
                        Text("重启切换")
                            .font(.ui(10.8, .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(
                                    LinearGradient(
                                        colors: [Color(rgb: 0x368868), Color(rgb: 0x25694E)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            )
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 7)
                    .frame(height: 33)
                    .contentShape(Capsule())
                }
                .buttonStyle(SoftPress())
                .focusable(false)
                .focusEffectDisabled()
                .meridianGlass(.spatialSheet, cornerRadius: 16.5)
                .overlay(
                    Capsule()
                        .strokeBorder(P.jade.opacity(dark ? 0.45 : 0.32), lineWidth: 0.9)
                        .allowsHitTesting(false)
                )
                .accessibilityIdentifier("update.readyCapsule")
                .help("新版本已在后台静默下载并通过 Ed25519 数字签名校验，点击查看更新详情并重启切换")
                .meridianPopover(isPresented: $store.showUpdatePopover, arrowEdge: .bottom, scheme: store.theme.scheme) {
                    UpdateReadyPopover(store: store, staged: staged)
                }
            }
        }
        .announceStatus(statusAnnouncement, priority: .status)
    }
}

private struct UpdateReadyPopover: View {
    let store: AppStore
    let staged: StagedAppUpdate

    var body: some View {
        let manifest = staged.manifest
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                MeridianMark()
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("WQClash v\(manifest.version)")
                            .font(.ui(13.8, .bold))
                            .foregroundStyle(P.inkPrimary)
                        Text("Ed25519 已验签")
                            .font(.telemetry(9.8, .semibold))
                            .foregroundStyle(P.jadeInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(P.jadeWash, in: Capsule())
                    }
                    Text("当前 v\(store.currentAppVersion) → Build \(manifest.build) · 已离线就绪")
                        .font(.telemetry(10.8, .medium))
                        .foregroundStyle(P.inkSecondary)
                }
                Spacer(minLength: 0)
            }

            if !manifest.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    Text(manifest.notes.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.ui(11.6))
                        .foregroundStyle(P.inkPrimary.opacity(0.88))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 118)
                .padding(10)
                .background(P.recessed.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(P.hairline, lineWidth: 0.65)
                )
            }

            HStack(spacing: 6) {
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(P.skyInk)
                Text("切换前自动归还系统代理，重启后自动恢复当前节点接管")
                    .font(.ui(10.8))
                    .foregroundStyle(P.inkSecondary)
                    .lineLimit(2)
            }

            Hairline()

            HStack(spacing: 8) {
                Button("跳过此版") {
                    store.skipReadyUpdate(manifest.version)
                }
                .buttonStyle(OutlineAction(height: 28))
                .focusable(false)
                .focusEffectDisabled()

                Spacer(minLength: 4)

                Button("稍后") {
                    store.showUpdatePopover = false
                }
                .buttonStyle(OutlineAction(height: 28))
                .focusable(false)
                .focusEffectDisabled()

                Button("立即重启切换") {
                    store.applyStagedUpdate(staged)
                }
                .buttonStyle(OutlineAction(filled: true, height: 28))
                .focusable(false)
                .focusEffectDisabled()
                .accessibilityIdentifier("update.applyNow")
            }
        }
        .padding(16)
        .frame(width: 342)
        .meridianGlass(.popover, cornerRadius: 18)
        .visualBase()
        .focusEffectDisabled()
    }
}
