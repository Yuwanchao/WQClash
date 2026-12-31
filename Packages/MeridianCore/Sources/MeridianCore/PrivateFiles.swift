import Foundation
import Darwin

enum PrivateFiles {
    static func directory(_ url: URL) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at:url, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
            let descriptor = open(url.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
            guard descriptor >= 0 else { throw MeridianError.fileAccess }
            defer { Darwin.close(descriptor) }
            guard fchmod(descriptor,0o700) == 0 else { throw MeridianError.fileAccess }
        } catch { throw MeridianError.fileAccess }
    }

    /// A replacement is never visible with default permissions or partially written.
    static func write(_ bytes: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).new")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw MeridianError.fileAccess }
        let handle = FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        do {
            try handle.write(contentsOf:bytes)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path,url.path) == 0 else { throw MeridianError.fileAccess }
        } catch {
            try? handle.close()
            unlink(temporary.path)
            throw MeridianError.fileAccess
        }
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        let descriptor = open(url.path,O_NOFOLLOW | O_CLOEXEC | O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else { throw MeridianError.fileAccess }
        let handle = FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw MeridianError.fileAccess
        }
        guard info.st_size <= limit else { throw MeridianError.oversized }
        guard let bytes = try handle.read(upToCount:limit+1), !bytes.isEmpty else { throw MeridianError.invalidYAML }
        guard bytes.count <= limit else { throw MeridianError.oversized }
        return bytes
    }

    static func sweepStaleRuntimes(in root: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items {
            let name = url.lastPathComponent
            if name.hasPrefix("runtime-") || (name.hasPrefix(".") && name.hasSuffix(".new")) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

final class RuntimeLock: Sendable {
    private let descriptor: Int32
    init(_ root: URL) throws {
        let path = root.appendingPathComponent(".running").path
        let fd = open(path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw MeridianError.fileAccess }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw MeridianError.anotherInstance
        }
        descriptor = fd
    }
    deinit { Darwin.close(descriptor) }
}

struct CoreRuntime: Sendable {
    let folder: URL
    let executable: URL
    var file: URL { folder.appendingPathComponent("runtime.yaml") }

    init(root: URL, executable: URL, geo: Bool) throws {
        self.executable = executable
        folder = root.appendingPathComponent("runtime-\(UUID().uuidString)")
        try PrivateFiles.directory(folder)
        do {
            guard FileManager.default.isExecutableFile(atPath:executable.path) else { throw MeridianError.missingHelper }
            if geo {
                let base = executable.deletingLastPathComponent().deletingLastPathComponent()
                let resources = base.appendingPathComponent(
                    base.lastPathComponent == "Contents" ? "Resources" : "Meridian/Resources/Mihomo")
                for name in ["Country.mmdb","geoip.dat","geosite.dat"] {
                    let src = resources.appendingPathComponent(name)
                    guard FileManager.default.fileExists(atPath:src.path) else { throw MeridianError.missingHelper }
                    let dst = folder.appendingPathComponent(name)
                    if (try? FileManager.default.createSymbolicLink(at: dst, withDestinationURL: src)) == nil {
                        try FileManager.default.copyItem(at:src,to:dst)
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at:folder)
            throw error
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at:folder)
    }

    func writeProviders(_ providers: [String: Data]) throws {
        guard !providers.isEmpty else { return }
        let directory = folder.appendingPathComponent("providers")
        try PrivateFiles.directory(directory)
        for (relativePath, data) in providers {
            guard relativePath.hasPrefix("./providers/") else { throw MeridianError.unsupportedProfile }
            let name = String(relativePath.dropFirst("./providers/".count))
            guard !name.isEmpty,
                  !name.contains("/"),
                  !name.contains("\\"),
                  !name.contains(".."),
                  name != "." else {
                throw MeridianError.unsupportedProfile
            }
            try PrivateFiles.write(data, to: directory.appendingPathComponent(name))
        }
    }

    func spawn(test: Bool) throws -> Process {
        let process = Process()
        let guardURL = executable.deletingLastPathComponent().appendingPathComponent("meridian-runner")
        guard FileManager.default.isExecutableFile(atPath:guardURL.path) else { throw MeridianError.missingHelper }
        process.executableURL = guardURL
        process.arguments = [String(getpid()), test ? "check" : "run"]
        process.currentDirectoryURL = folder
        process.environment = ["HOME":folder.path, "TMPDIR":folder.path, "PATH":"/usr/bin:/bin",
                               "NO_PROXY":"*", "no_proxy":"*"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    static func terminate(_ child: Process) async {
        guard child.isRunning else { return }
        // Shutdown must complete even if the launch task or its caller was cancelled.
        await Task.detached(priority:.userInitiated) {
            if child.isRunning { child.terminate() }
            for _ in 0..<100 where child.isRunning {
                try? await Task.sleep(for:.milliseconds(30))
            }
            if child.isRunning {
                Darwin.kill(child.processIdentifier,SIGKILL)
                child.waitUntilExit()
            }
        }.value
    }

    func validate() async throws {
        try Task.checkCancellation()
        let test = try spawn(test:true)
        do {
            let deadline = ContinuousClock.now + .seconds(12)
            while test.isRunning {
                if ContinuousClock.now > deadline { throw MeridianError.timedOut }
                try await Task.sleep(for:.milliseconds(30))
            }
            guard test.terminationStatus == 0 else { throw MeridianError.invalidYAML }
        } catch {
            await Self.terminate(test)
            throw error
        }
    }
}
