import CryptoKit
import Foundation
import os
import Testing
@testable import MeridianCore

private final class MockUpdateTransport: AppUpdateTransport, Sendable {
    struct State {
        var manifestData: Data?
        var archiveBytes: Data = Data()
        var manifestFetchCount = 0
        var archiveDownloadCount = 0
    }
    private let state: OSAllocatedUnfairLock<State>

    init(manifestData: Data?, archiveBytes: Data) {
        self.state = OSAllocatedUnfairLock(initialState: State(manifestData: manifestData, archiveBytes: archiveBytes))
    }

    var counts: (manifest: Int, archive: Int) {
        state.withLock { ($0.manifestFetchCount, $0.archiveDownloadCount) }
    }

    func update(manifestData: Data?, archiveBytes: Data? = nil) {
        state.withLock {
            $0.manifestData = manifestData
            if let archiveBytes { $0.archiveBytes = archiveBytes }
        }
    }

    func fetchManifest(from url: URL, proxyPort: UInt16?) async throws -> Data? {
        state.withLock {
            $0.manifestFetchCount += 1
            return $0.manifestData
        }
    }

    func downloadArchive(
        from url: URL,
        to destination: URL,
        expectedBytes: Int,
        proxyPort: UInt16?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let payload = state.withLock { current -> Data in
            current.archiveDownloadCount += 1
            return current.archiveBytes
        }
        onProgress(0.5)
        try payload.write(to: destination, options: .atomic)
        onProgress(1.0)
    }
}

struct AppUpdateTests {
    private func makeSignedDummyAppZip(
        in workDir: URL,
        version: String,
        build: Int,
        bundleID: String = "local.meridian.client"
    ) async throws -> Data {
        let buildArea = workDir.appendingPathComponent("pkg-\(UUID().uuidString)", isDirectory: true)
        let appDir = buildArea.appendingPathComponent("WQClash.app", isDirectory: true)
        let contentsDir = appDir.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contentsDir.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": "WQClash",
            "CFBundleExecutable": "WQClash",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": String(build),
            "CFBundlePackageType": "APPL",
            "LSMinimumSystemVersion": "14.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))

        let execURL = macOSDir.appendingPathComponent("WQClash")
        let script = "#!/bin/sh\nexit 0\n"
        try Data(script.utf8).write(to: execURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let signStatus = try await AppUpdateBundleValidator.runSystemTool(
            "/usr/bin/codesign",
            arguments: ["--force", "--sign", "-", "--timestamp=none", appDir.path]
        )
        #expect(signStatus == 0)

        let zipURL = buildArea.appendingPathComponent("WQClash-macOS.zip")
        let zipStatus = try await AppUpdateBundleValidator.runSystemTool(
            "/usr/bin/ditto",
            arguments: ["-c", "-k", "--norsrc", "--keepParent", appDir.path, zipURL.path]
        )
        #expect(zipStatus == 0)
        let data = try Data(contentsOf: zipURL)
        try? FileManager.default.removeItem(at: buildArea)
        return data
    }

    @Test func semanticVersionAndBuildComparison() {
        #expect(AppVersion("v1.6.2") == AppVersion("1.6.2.0"))
        #expect(AppVersion.isNewer(remoteVersion: "1.6.3", remoteBuild: 32, thanCurrentVersion: "1.6.2", currentBuild: 31))
        #expect(AppVersion.isNewer(remoteVersion: "1.10.0", remoteBuild: 1, thanCurrentVersion: "1.6.9", currentBuild: 99))
        #expect(AppVersion.isNewer(remoteVersion: "1.6.2", remoteBuild: 32, thanCurrentVersion: "1.6.2", currentBuild: 31))
        #expect(!AppVersion.isNewer(remoteVersion: "1.6.2", remoteBuild: 31, thanCurrentVersion: "1.6.2", currentBuild: 31))
        #expect(!AppVersion.isNewer(remoteVersion: "1.6.1", remoteBuild: 99, thanCurrentVersion: "1.6.2", currentBuild: 31))
        #expect(AppVersion.isSystemCompatible(
            minimumSystemVersion: "14.0",
            currentOS: OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)
        ))
        #expect(!AppVersion.isSystemCompatible(
            minimumSystemVersion: "27.0",
            currentOS: OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)
        ))
    }

    @Test func githubHostAllowlistBlocksSSRFAndNonGitHubOrigins() throws {
        #expect(AppUpdateSecurity.isValidRepository("Yuwanchao/WQClash"))
        #expect(!AppUpdateSecurity.isValidRepository("../etc/passwd"))
        #expect(!AppUpdateSecurity.isValidRepository("https://evil.example/repo"))
        let feed = try AppUpdateSecurity.manifestURL(repository: "Yuwanchao/WQClash")
        #expect(feed.absoluteString == "https://github.com/Yuwanchao/WQClash/releases/latest/download/appcast.json")

        #expect(AppUpdateSecurity.isAllowedGitHubURL("https://github.com/Yuwanchao/WQClash/releases/download/v1.6.3/WQClash-macOS.zip"))
        #expect(AppUpdateSecurity.isAllowedGitHubURL("https://objects.githubusercontent.com/github-production-release-asset/123"))
        #expect(!AppUpdateSecurity.isAllowedGitHubURL("http://github.com/Yuwanchao/WQClash/releases/download/v1.6.3/WQClash-macOS.zip"))
        #expect(!AppUpdateSecurity.isAllowedGitHubURL("https://evil.example.com/WQClash-macOS.zip"))
        #expect(!AppUpdateSecurity.isAllowedGitHubURL("https://127.0.0.1/WQClash-macOS.zip"))
        #expect(!AppUpdateSecurity.isAllowedGitHubURL("https://github.com:8443/Yuwanchao/WQClash"))
    }

    @Test func ed25519SignatureAndSilentStageLifecycle() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("wqclash-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let key = Curve25519.Signing.PrivateKey()
        let privB64 = key.rawRepresentation.base64EncodedString()
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()

        let zipData = try await makeSignedDummyAppZip(in: tempRoot, version: "1.6.3", build: 32)
        let sha = AppUpdateSecurity.sha256Hex(zipData)
        let downloadURL = "https://github.com/Yuwanchao/WQClash/releases/download/v1.6.3/WQClash-macOS.zip"

        let manifest = try AppUpdateManifest.sign(
            version: "1.6.3",
            build: 32,
            publishedAt: "2026-12-30T08:00:00Z",
            minimumSystemVersion: "14.0",
            downloadURL: downloadURL,
            sha256: sha,
            size: zipData.count,
            notes: "- 新增后台静默更新",
            privateKeyBase64: privB64
        )
        try manifest.verify(publicKeyBase64: pubB64)

        // 1. Tampered version or checksum must fail Ed25519 verification
        let tampered = AppUpdateManifest(
            version: "1.6.4",
            build: manifest.build,
            publishedAt: manifest.publishedAt,
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            notes: manifest.notes
        )
        #expect(throws: AppUpdateError.signatureMismatch) {
            try tampered.verify(publicKeyBase64: pubB64)
        }

        // 1b. Tampered notes or publishedAt must fail Ed25519 v2 verification
        #expect(manifest.signatureV2 != nil)
        let tamperedNotes = AppUpdateManifest(
            version: manifest.version,
            build: manifest.build,
            publishedAt: manifest.publishedAt,
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            signatureV2: manifest.signatureV2,
            notes: "- 伪造的紧急安全通告"
        )
        #expect(throws: AppUpdateError.signatureMismatch) {
            try tamperedNotes.verify(publicKeyBase64: pubB64)
        }

        let tamperedPublishedAt = AppUpdateManifest(
            version: manifest.version,
            build: manifest.build,
            publishedAt: "2027-01-01T00:00:00Z",
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            signatureV2: manifest.signatureV2,
            notes: manifest.notes
        )
        #expect(throws: AppUpdateError.signatureMismatch) {
            try tamperedPublishedAt.verify(publicKeyBase64: pubB64)
        }

        // 1c. Legacy v1-only manifest without signatureV2 verifies v1 fields but strips unauthenticated notes
        let v1Only = AppUpdateManifest(
            version: manifest.version,
            build: manifest.build,
            publishedAt: manifest.publishedAt,
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            signatureV2: nil,
            notes: "- 未验签说明不应展示"
        )
        let verifiedV1Only = try v1Only.verify(publicKeyBase64: pubB64)
        #expect(verifiedV1Only.notes.isEmpty)
        let verifiedV2 = try manifest.verify(publicKeyBase64: pubB64)
        #expect(verifiedV2.notes == manifest.notes)

        // 2. Corrupted archive bytes must fail SHA-256 verification before unpack
        var corruptedZip = zipData
        corruptedZip[corruptedZip.count / 2] ^= 0xFF
        let manifestJSON = try JSONEncoder().encode(manifest)
        let transport = MockUpdateTransport(manifestData: manifestJSON, archiveBytes: corruptedZip)
        let coordinator = AppUpdateCoordinator(root: tempRoot, transport: transport)

        await #expect(throws: AppUpdateError.checksumMismatch) {
            _ = try await coordinator.checkAndStage(
                repository: "Yuwanchao/WQClash",
                publicKeyBase64: pubB64,
                currentVersion: "1.6.2",
                currentBuild: 31
            )
        }

        // 3. Valid archive downloads, verifies codesign & Info.plist, and stages ready bundle
        transport.update(manifestData: manifestJSON, archiveBytes: zipData)
        let firstOutcome = try await coordinator.checkAndStage(
            repository: "Yuwanchao/WQClash",
            publicKeyBase64: pubB64,
            currentVersion: "1.6.2",
            currentBuild: 31
        )
        guard case .ready(let staged) = firstOutcome else {
            Issue.record("Expected ready staged update")
            return
        }
        #expect(staged.manifest.version == "1.6.3")
        #expect(FileManager.default.fileExists(atPath: staged.appURL.path))
        let downloadsAfterFirst = transport.counts.archive
        #expect(downloadsAfterFirst == 2) // 1 failed checksum + 1 succeeded

        // 4. Subsequent background check reuses verified stage without re-downloading zip
        let secondOutcome = try await coordinator.checkAndStage(
            repository: "Yuwanchao/WQClash",
            publicKeyBase64: pubB64,
            currentVersion: "1.6.2",
            currentBuild: 31
        )
        #expect(secondOutcome == .ready(staged))
        #expect(transport.counts.archive == downloadsAfterFirst)

        // 5. Cold launch restores cached stage immediately; once upgraded to 1.6.3, sweeps stage clean
        let restored = await coordinator.restoreCachedStage(
            currentVersion: "1.6.2",
            currentBuild: 31,
            publicKeyBase64: pubB64
        )
        #expect(restored == staged)

        let postUpgrade = await coordinator.restoreCachedStage(
            currentVersion: "1.6.3",
            currentBuild: 32,
            publicKeyBase64: pubB64
        )
        #expect(postUpgrade == nil)
        #expect(!FileManager.default.fileExists(atPath: staged.stageDirectory.path))
    }

    @Test func ed25519V2PayloadProtectsMultilineNotesAndPublishedAtWithV1Fallback() throws {
        let key = Curve25519.Signing.PrivateKey()
        let privB64 = key.rawRepresentation.base64EncodedString()
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()
        let sha = String(repeating: "a", count: 64)
        let downloadURL = "https://github.com/Yuwanchao/WQClash/releases/download/v1.6.7/WQClash-macOS.zip"
        let multilineNotes = "- 第一条更新说明\n- 第二条更新说明\n- 修复安全性问题"

        let manifest = try AppUpdateManifest.sign(
            version: "1.6.7",
            build: 36,
            publishedAt: "2026-12-30T19:00:00Z",
            minimumSystemVersion: "14.0",
            downloadURL: downloadURL,
            sha256: sha,
            size: 4096,
            notes: multilineNotes,
            privateKeyBase64: privB64
        )
        #expect(manifest.signatureV2 != nil)

        // Valid v2 manifest round-trips through JSON and preserves authenticated notes
        let encodedV2 = try JSONEncoder().encode(manifest)
        let decodedV2 = try JSONDecoder().decode(AppUpdateManifest.self, from: encodedV2)
        let verifiedV2 = try decodedV2.verify(publicKeyBase64: pubB64)
        #expect(verifiedV2.notes == multilineNotes)
        #expect(verifiedV2.signatureV2 == manifest.signatureV2)

        // Equivalent CRLF notes normalize to the same canonicalPayloadV2 digest
        let crlfManifest = AppUpdateManifest(
            version: manifest.version,
            build: manifest.build,
            publishedAt: manifest.publishedAt,
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            signatureV2: manifest.signatureV2,
            notes: "  - 第一条更新说明\r\n- 第二条更新说明\r\n- 修复安全性问题\r\n"
        )
        #expect(crlfManifest.canonicalPayloadV2 == manifest.canonicalPayloadV2)
        try crlfManifest.verify(publicKeyBase64: pubB64)

        // Tampering notes, publishedAt, or signatureV2 must throw signatureMismatch
        let emptySigV2 = AppUpdateManifest(
            version: manifest.version,
            build: manifest.build,
            publishedAt: manifest.publishedAt,
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            signatureV2: "",
            notes: manifest.notes
        )
        #expect(throws: AppUpdateError.signatureMismatch) {
            try emptySigV2.verify(publicKeyBase64: pubB64)
        }

        let badSigV2 = AppUpdateManifest(
            version: manifest.version,
            build: manifest.build,
            publishedAt: manifest.publishedAt,
            minimumSystemVersion: manifest.minimumSystemVersion,
            downloadURL: manifest.downloadURL,
            sha256: manifest.sha256,
            size: manifest.size,
            signature: manifest.signature,
            signatureV2: Data(repeating: 0, count: 64).base64EncodedString(),
            notes: manifest.notes
        )
        #expect(throws: AppUpdateError.signatureMismatch) {
            try badSigV2.verify(publicKeyBase64: pubB64)
        }

        // Legacy v1 JSON without signatureV2 decodes cleanly and strips unauthenticated notes
        let legacyJSON = """
        {
          "version": "\(manifest.version)",
          "build": \(manifest.build),
          "publishedAt": "\(manifest.publishedAt)",
          "minimumSystemVersion": "\(manifest.minimumSystemVersion)",
          "downloadURL": "\(manifest.downloadURL)",
          "sha256": "\(manifest.sha256)",
          "size": \(manifest.size),
          "signature": "\(manifest.signature)",
          "notes": "- 未经签名保护的说明"
        }
        """
        let decodedV1 = try JSONDecoder().decode(AppUpdateManifest.self, from: Data(legacyJSON.utf8))
        #expect(decodedV1.signatureV2 == nil)
        let verifiedV1 = try decodedV1.verify(publicKeyBase64: pubB64)
        #expect(verifiedV1.notes.isEmpty)
    }

    @Test func concurrentRestoreCachedStageAndCheckAndStagePreserveTempStaging() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("wqclash-update-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let key = Curve25519.Signing.PrivateKey()
        let privB64 = key.rawRepresentation.base64EncodedString()
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()

        let zipData = try await makeSignedDummyAppZip(in: tempRoot, version: "1.6.3", build: 32)
        let sha = AppUpdateSecurity.sha256Hex(zipData)
        let downloadURL = "https://github.com/Yuwanchao/WQClash/releases/download/v1.6.3/WQClash-macOS.zip"

        let manifest = try AppUpdateManifest.sign(
            version: "1.6.3",
            build: 32,
            publishedAt: "2026-12-30T08:00:00Z",
            minimumSystemVersion: "14.0",
            downloadURL: downloadURL,
            sha256: sha,
            size: zipData.count,
            notes: "- 并发序列化回归测试",
            privateKeyBase64: privB64
        )
        let manifestJSON = try JSONEncoder().encode(manifest)
        let transport = BlockingUpdateTransport(manifestData: manifestJSON, archiveBytes: zipData)
        let coordinator = AppUpdateCoordinator(root: tempRoot, transport: transport)

        let checkTask = Task {
            try await coordinator.checkAndStage(
                repository: "Yuwanchao/WQClash",
                publicKeyBase64: pubB64,
                currentVersion: "1.6.2",
                currentBuild: 31
            )
        }

        await transport.waitUntilDownloadStarts()

        let updatesDir = tempRoot.appendingPathComponent("Updates", isDirectory: true)
        let entriesBeforeRestore = try FileManager.default.contentsOfDirectory(
            at: updatesDir,
            includingPropertiesForKeys: nil
        )
        #expect(entriesBeforeRestore.contains { $0.lastPathComponent.hasPrefix("tmp-") })

        let restoreTask = Task {
            await coordinator.restoreCachedStage(
                currentVersion: "1.6.2",
                currentBuild: 31,
                publicKeyBase64: pubB64
            )
        }

        try await Task.sleep(for: .milliseconds(80))
        let entriesDuringRestore = try FileManager.default.contentsOfDirectory(
            at: updatesDir,
            includingPropertiesForKeys: nil
        )
        #expect(entriesDuringRestore.contains { $0.lastPathComponent.hasPrefix("tmp-") })

        await transport.releaseDownload()

        let outcome = try await checkTask.value
        guard case .ready(let staged) = outcome else {
            Issue.record("Expected ready staged update after concurrent restoreCachedStage")
            return
        }
        let restored = await restoreTask.value
        #expect(restored == staged)
        #expect(FileManager.default.fileExists(atPath: staged.appURL.path))
    }

    @Test func runSystemToolCancelsWatchdogAndReleasesProcessOnFastExit() async throws {
        weak var weakProcess: Process?
        let status: Int32
        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            process.arguments = []
            process.environment = ["PATH": "/usr/bin:/bin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            weakProcess = process
            status = try await AppUpdateBundleValidator.runSystemToolProcess(process, timeoutSeconds: 60)
        }
        #expect(status == 0)
        for _ in 0..<50 where weakProcess != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(weakProcess == nil)
    }

    @Test func runSystemToolPropagatesParentTaskCancellation() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task {
            try await AppUpdateBundleValidator.runSystemTool(
                "/bin/sleep",
                arguments: ["30"],
                timeoutSeconds: 60
            )
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        _ = try? await task.value
        let elapsed = clock.now - start
        #expect(elapsed < .seconds(5))
    }

    @Test func prestageSiblingPreservesAppExtensionAndSwapsAtomically() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("wqclash-swap-\(UUID().uuidString)", isDirectory: true)
        let installDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Create an existing installed v1.6.3 app bundle
        let oldZip = try await makeSignedDummyAppZip(in: tempRoot, version: "1.6.3", build: 32)
        let oldZipURL = tempRoot.appendingPathComponent("old.zip")
        try oldZip.write(to: oldZipURL)
        let unpackStatus = try await AppUpdateBundleValidator.runSystemTool(
            "/usr/bin/ditto",
            arguments: ["-x", "-k", oldZipURL.path, installDir.path]
        )
        #expect(unpackStatus == 0)
        let installedApp = installDir.appendingPathComponent("WQClash.app", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: installedApp.path))

        // 2. Stage a verified v1.6.4 update
        let key = Curve25519.Signing.PrivateKey()
        let privB64 = key.rawRepresentation.base64EncodedString()
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()

        let newZip = try await makeSignedDummyAppZip(in: tempRoot, version: "1.6.4", build: 33)
        let manifest = try AppUpdateManifest.sign(
            version: "1.6.4",
            build: 33,
            publishedAt: "2026-12-30T15:00:00Z",
            minimumSystemVersion: "14.0",
            downloadURL: "https://github.com/Yuwanchao/WQClash/releases/download/v1.6.4/WQClash-macOS.zip",
            sha256: AppUpdateSecurity.sha256Hex(newZip),
            size: newZip.count,
            notes: "- 修复热替换暂存包后缀校验",
            privateKeyBase64: privB64
        )
        let transport = MockUpdateTransport(manifestData: try JSONEncoder().encode(manifest), archiveBytes: newZip)
        let coordinator = AppUpdateCoordinator(root: tempRoot, transport: transport)
        let outcome = try await coordinator.checkAndStage(
            repository: "Yuwanchao/WQClash",
            publicKeyBase64: pubB64,
            currentVersion: "1.6.3",
            currentBuild: 32
        )
        guard case .ready(let staged) = outcome else {
            Issue.record("Expected staged v1.6.4 update")
            return
        }

        // 3. Prestage sibling next to installed WQClash.app (must keep `.app` extension and pass codesign)
        let prestaged = try await AppUpdateInstaller.prestageSibling(
            from: staged,
            alongside: installedApp
        )
        #expect(prestaged.pathExtension == "app")
        #expect(prestaged.lastPathComponent == "WQClash.app")

        // 4. Spawn dummy exiting process and verify detached swapper replaces WQClash.app with v1.6.4
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["0.2"]
        try sleeper.run()

        try AppUpdateInstaller.spawnDetachedSwapper(
            currentPID: sleeper.processIdentifier,
            prestagedSiblingURL: prestaged,
            targetAppURL: installedApp,
            stageDirectoryToClean: staged.stageDirectory,
            relaunch: false
        )

        for _ in 0..<40 {
            if !FileManager.default.fileExists(atPath: staged.stageDirectory.path) {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        try await AppUpdateBundleValidator.validateBundle(
            at: installedApp,
            manifest: manifest
        )
        #expect(!FileManager.default.fileExists(atPath: prestaged.deletingLastPathComponent().path))
        #expect(!FileManager.default.fileExists(atPath: staged.stageDirectory.path))
    }
}

private actor BlockingUpdateTransport: AppUpdateTransport {
    private let manifestData: Data
    private let archiveBytes: Data
    private var downloadStarted = false
    private var downloadReleased = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(manifestData: Data, archiveBytes: Data) {
        self.manifestData = manifestData
        self.archiveBytes = archiveBytes
    }

    func waitUntilDownloadStarts() async {
        if downloadStarted { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func releaseDownload() {
        downloadReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func fetchManifest(from url: URL, proxyPort: UInt16?) async throws -> Data? {
        manifestData
    }

    func downloadArchive(
        from url: URL,
        to destination: URL,
        expectedBytes: Int,
        proxyPort: UInt16?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        downloadStarted = true
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if !downloadReleased {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        onProgress(0.5)
        try archiveBytes.write(to: destination, options: .atomic)
        onProgress(1.0)
    }
}
