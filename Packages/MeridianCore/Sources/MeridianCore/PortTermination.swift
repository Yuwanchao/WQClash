import CryptoKit
import Darwin
import Foundation

public enum PortAction: String, Sendable {
    case quit, force
    public var title: String { self == .force ? "强制结束" : "请求退出" }
    var signal: Int32 { self == .force ? SIGKILL : SIGTERM }
}

public enum PortActionError: LocalizedError, Equatable {
    case protectedProcess, changed, denied, cancelled, failed

    public var errorDescription: String? {
        switch self {
        case .protectedProcess: "无法安全结束此进程。"
        case .changed: "进程或端口占用情况已变化，未发送结束请求。"
        case .denied: "系统未允许结束此进程，请在对应应用中停止服务。"
        case .cancelled: "已取消授权，未结束进程。"
        case .failed: "结束进程失败，请重新检测端口。"
        }
    }
}

extension PortInspector {
    /// Only an owner returned by a live inspection can be passed here. Never
    /// accept a process name, a process group or a PID supplied by a text field.
    public static func end(_ owner: PortOwner, action: PortAction) async throws {
        try Task.checkCancellation()
        let command = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { () throws -> String? in
                    guard let original = owner.identity, owner.pid > 1, owner.protection == nil,
                          !owner.transports.isEmpty else { throw PortActionError.protectedProcess }
                    let report = try snapshot(owner.port)
                    guard let current = report.owners.first(where:{ $0.pid == owner.pid }),
                          current.identity == original, current.transports == owner.transports,
                          current.protection == nil else { throw PortActionError.changed }
                    if current.requiresAdministrator {
                        return try administratorCommand(current,action:action)
                    }
                    // Confirm the descriptor still belongs to that process, not a
                    // client connected to this port, then recheck PID reuse before kill.
                    for transport in owner.transports {
                        let args = lsofArguments(owner.port,transport:transport,pid:owner.pid)
                        guard let files = output("/usr/sbin/lsof",args),
                              openFiles(in:files,port:owner.port,transport:transport).contains(where:{ $0.pid == owner.pid })
                        else { throw PortActionError.changed }
                    }
                    guard original.uid == geteuid(), ProcessIdentity.read(original.pid) == original else {
                        throw PortActionError.changed
                    }
                    guard Darwin.kill(original.pid,action.signal) == 0 else {
                        switch errno {
                        case ESRCH: throw PortActionError.changed
                        case EPERM, EACCES: throw PortActionError.denied
                        default: throw PortActionError.failed
                        }
                    }
                    return nil
                })
            }
        }
        if let command {
            try Task.checkCancellation()
            try await authorize(command)
        }
    }

    /// The command contains only system tools, typed numbers and a SHA-256
    /// digest. Process names, executable paths and app-provided scripts are
    /// never interpolated. Reconfirm ownership *after* the authorization UI.
    static func administratorCommand(_ owner: PortOwner, action: PortAction) throws -> String {
        let pid = owner.pid
        guard pid > 1, owner.port != 0, !owner.transports.isEmpty,
              let original = owner.identity, original.pid == pid, owner.protection == nil,
              let record = output("/bin/ps",["-ww","-p",String(pid),"-o","pid=,ppid=,uid=,lstart=,comm="]),
              !record.isEmpty, ProcessIdentity.read(pid) == original else { throw PortActionError.changed }
        let fingerprint = SHA256.hash(data:Data(record.utf8)).map { String(format:"%02x",$0) }.joined()
        let checks = owner.transports.map { kind in
            let args = lsofArguments(owner.port,transport:kind,pid:pid).joined(separator:" ")
            return "/usr/sbin/lsof \(args) | /usr/bin/grep -Eq '^n(127[.]0[.]0[.]1|0[.]0[.]0[.]0|[*]):\(owner.port)$' || exit 42"
        }.joined(separator:"\n")
        return """
        \(checks)
        actual=$(/bin/ps -ww -p \(pid) -o pid=,ppid=,uid=,lstart=,comm= | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')
        [ "$actual" = "\(fingerprint)" ] || exit 42
        exec /bin/kill -\(action == .force ? "KILL" : "TERM") \(pid)
        """
    }

    static func authorizationSource(_ command: String) -> String {
        let escaped = command.replacingOccurrences(of:"\\",with:"\\\\")
            .replacingOccurrences(of:"\"",with:"\\\"").replacingOccurrences(of:"\n",with:"\\n")
        return """
        set checks to "\(escaped)"
        do shell script ("/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C TZ=UTC /bin/sh -c " & quoted form of checks) with administrator privileges
        """
    }

    private static func authorize(_ command: String) async throws {
        let source = authorizationSource(command)
        let process = Process()
        let errPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.environment = ["LC_ALL": "C", "TZ": "UTC", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { finished in
                    let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                    let message = String(decoding: errData, as: UTF8.self)
                    if finished.terminationStatus == 0 {
                        continuation.resume()
                    } else if message.contains("(-128)") || message.contains("(-60006)") || message.localizedCaseInsensitiveContains("canceled") {
                        continuation.resume(throwing: PortActionError.cancelled)
                    } else if message.contains("(42)") {
                        continuation.resume(throwing: PortActionError.changed)
                    } else {
                        continuation.resume(throwing: PortActionError.denied)
                    }
                }
                do { try process.run() }
                catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: PortActionError.failed)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
