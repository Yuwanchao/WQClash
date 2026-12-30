import Darwin
import Foundation
import os

public enum PortTransport: String, Sendable, CaseIterable {
    case tcp = "TCP"
    case udp = "UDP"

    var kind: Int32 { self == .tcp ? SOCK_STREAM : SOCK_DGRAM }
}

struct ProcessIdentity: Equatable, Sendable {
    let pid: pid_t
    let parent: pid_t
    let uid: uid_t
    let started: Int64
    let executable: String

    static func read(_ pid: pid_t) -> Self? {
        guard pid > 0 else { return nil }
        // KERN_PROC_PID also returns the start time of a service owned by root.
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib,4,&info,&size,nil,0) == 0, size == MemoryLayout<kinfo_proc>.size,
              info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        var path = [CChar](repeating:0,count:Int(MAXPATHLEN)*4)
        let count = proc_pidpath(pid,&path,UInt32(path.count))
        let executable = count > 0
            ? String(decoding:path.prefix(Int(count)).map { UInt8(bitPattern:$0) },as:UTF8.self) : ""
        return Self(pid:pid, parent:info.kp_eproc.e_ppid, uid:info.kp_eproc.e_ucred.cr_uid,
                    started:Int64(start.tv_sec)*1_000_000 + Int64(start.tv_usec), executable:executable)
    }

    var name: String { (executable as NSString).lastPathComponent }

    var protection: String? {
        if pid <= 1 || started <= 0 || !executable.hasPrefix("/") { return "无法安全确认进程身份" }
        if pid == getpid() ||
            (parent == getpid() && ["meridian-runner","mihomo"].contains(name)) ||
            executable.contains("/WQClash.app/Contents/") ||
            executable.contains("/Meridian.app/Contents/") ||
            (name == "mihomo" && ProcessIdentity.read(parent)?.parent == getpid()) {
            return "WQClash 正在使用此进程，请通过设置管理内核。"
        }
        if uid != geteuid() && uid != 0 { return "进程属于其他用户" }
        if executable.hasPrefix("/System/") || executable.hasPrefix("/usr/libexec/") ||
            (uid == 0 && !["/Applications/","/Library/","/opt/","/usr/local/"].contains(where:executable.hasPrefix)) {
            return "系统进程受保护，请通过相应的系统设置管理。"
        }
        return nil
    }
}

public struct PortOwner: Identifiable, Equatable, Sendable {
    public var id: pid_t { pid }
    public let pid: pid_t
    public let port: UInt16
    public let transports: [PortTransport]
    public let name: String
    public let parentName: String?
    let identity: ProcessIdentity?

    public var path: String { identity?.executable ?? "" }
    public var requiresAdministrator: Bool { identity?.uid == 0 && geteuid() != 0 }
    /// Match the running core to the exact installed service variant. The
    /// display name alone is not a reason to offer quitting a different app.
    public var managingApplicationID: String? {
        guard ["verge-mihomo","verge-mihomo-alpha"].contains(name),
              let identity, let parent = ProcessIdentity.read(identity.parent) else { return nil }
        return Self.clashApplication(core:identity, service:parent)
    }

    static func clashApplication(core: ProcessIdentity, service: ProcessIdentity) -> String? {
        guard core.parent == service.pid else { return nil }
        if core.uid == 0 && service.uid == 0 {
            for dev in [false,true] {
                let id = "io.github.clash-verge-rev.clash-verge-rev" + (dev ? ".dev" : "")
                let directory = "clash-verge-service" + (dev ? "-dev" : "")
                if (core.executable == "/Library/Application Support/\(directory)/cores/verge-mihomo" ||
                    core.executable == "/Library/Application Support/\(directory)/cores/verge-mihomo-alpha"),
                   service.executable == "/Library/PrivilegedHelperTools/\(id).service.bundle/Contents/MacOS/clash-verge-service" {
                    return id
                }
            }
        }
        if core.uid == service.uid, service.name == "clash-verge",
           service.executable.hasSuffix(".app/Contents/MacOS/clash-verge"),
           core.executable.hasSuffix(".app/Contents/MacOS/" + core.name) {
            return "io.github.clash-verge-rev.clash-verge-rev"
        }
        return nil
    }

    public var protection: String? {
        guard let identity else { return "无法确认进程身份，请重新检测。" }
        return identity.protection
    }
    public var title: String {
        if ["verge-mihomo","verge-mihomo-alpha"].contains(name) &&
            (parentName == "clash-verge-service" || parentName == "clash-verge" || path.contains("/clash-verge-service")) {
            return "Clash Verge · \(name)"
        }
        if name == "mihomo" && (path.contains("/WQClash.app/Contents/") || path.contains("/Meridian.app/Contents/")) {
            return "WQClash · mihomo"
        }
        if let bundle = path.components(separatedBy: "/").last(where: { $0.hasSuffix(".app") }) {
            let app = String(bundle.dropLast(4))
            if app.caseInsensitiveCompare(name) != .orderedSame { return "\(app) · \(name)" }
        }
        return name
    }
}

public struct PortInspection: Sendable, Equatable {
    public let owners: [PortOwner]
    public let unidentified: [PortTransport]
    public internal(set) var closingTCP = 0
    public var isFree: Bool { owners.isEmpty && unidentified.isEmpty }
    public var waitingForRelease: Bool { owners.isEmpty && !unidentified.isEmpty }

    public var progressText: String {
        if isFree { return "TCP 和 UDP 已空闲，正在确认" }
        if let owner = owners.first { return "\(owner.title) · PID \(owner.pid)" }
        if closingTCP > 0 { return "正在关闭 \(closingTCP) 条旧 TCP 连接" }
        return unidentified.map(\.rawValue).joined(separator:"、") + " 暂时无法绑定"
    }

    func ownedByCore(runner: Int32) -> Bool {
        guard runner > 1, unidentified.isEmpty, owners.count == 1, let owner = owners.first,
              owner.name == "mihomo", owner.identity?.parent == runner else { return false }
        return owner.transports.contains(.tcp) && owner.transports.contains(.udp)
    }
}

/// Wait for consecutive successful binds spanning more than one polling
/// interval. Reset on a missed sample, sleep/wake or any occupied transport.
public struct PortRelease: Sendable {
    private var firstFree: ContinuousClock.Instant?
    private var lastFree: ContinuousClock.Instant?

    public init() {}

    public mutating func observe(_ report: PortInspection, at now: ContinuousClock.Instant = .now) -> Bool {
        guard report.isFree else {
            self = Self()
            return false
        }
        if let lastFree, now - lastFree > .seconds(2) { firstFree = nil }
        lastFree = now
        guard let firstFree else { firstFree = now; return false }
        return now - firstFree >= .milliseconds(1500)
    }
}

public enum PortInspector {
    struct Listener: Hashable {
        let pid: pid_t
        let name: String
        let transport: PortTransport
    }

    private static let inspectorQueue = DispatchQueue(label: "local.meridian.port-inspector",
                                                      qos: .userInitiated, attributes: .concurrent)

    public static func inspect(_ port: UInt16) async throws -> PortInspection {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            inspectorQueue.async {
                continuation.resume(with: Result { try snapshot(port) })
            }
        }
    }

    /// A busy port plus a successful controller PATCH is not proof of ownership.
    /// Another proxy can reclaim it between the availability check and bind.
    static func verifyCore(_ port: UInt16, runner: Int32) async throws {
        for attempt in 0..<4 {
            try Task.checkCancellation()
            let result = try await inspect(port)
            if result.ownedByCore(runner:runner) { return }
            if result.owners.contains(where: { $0.identity != nil && $0.identity?.parent != runner }) {
                throw MeridianError.occupied(port)
            }
            if attempt < 3 { try await Task.sleep(for:.milliseconds(110)) }
        }
        throw MeridianError.unavailable
    }

    public static func systemProxyUses(_ port: UInt16) -> Bool {
        systemProxyUses(port, settings:NetworkPreferences.effective)
    }

    static func systemProxyUses(_ port: UInt16, settings: [String:Any]) -> Bool {
        ProxyLease.protocols.contains { name in
            let endpoint = ProxyLease.endpoint(name,in:settings)
            guard endpoint.enabled == 1, endpoint.port == Int(port),
                  let host = endpoint.host?.lowercased() else { return false }
            return ["127.0.0.1","localhost","::1","[::1]"].contains(host)
        }
    }

    static func snapshot(_ port: UInt16) throws -> PortInspection {
        guard LocalEndpoint.allowed(port) else { throw MeridianError.invalidPort }
        let blocked = try PortTransport.allCases.filter { try !LocalEndpoint.canBind(port,kind:$0.kind) }
        guard !blocked.isEmpty else { return PortInspection(owners:[],unidentified:[]) }

        // macOS 27 can return an empty netstat table to a GUI app. A single
        // numeric nettop sample also identifies listeners run by a service.
        let sample = output("/usr/bin/nettop",["-n","-L","1","-J","state"]) ?? ""
        var entries = nettopListeners(in:sample,port:port).filter { blocked.contains($0.transport) }
        var closing = 0
        if blocked.contains(where:{ kind in !entries.contains { $0.transport == kind } }) {
            let table = output("/usr/sbin/netstat",["-anv","-f","inet"]) ?? ""
            let missing = blocked.filter { kind in !entries.contains { $0.transport == kind } }
            if missing.contains(.tcp) { closing = closingConnections(sample:sample,table:table,port:port) }
            entries.formUnion(listeners(in:table,port:port).filter { missing.contains($0.transport) })
        }
        for transport in blocked where !entries.contains(where: { $0.transport == transport }) {
            let text = output("/usr/sbin/lsof",lsofArguments(port,transport:transport)) ?? ""
            entries.formUnion(openFiles(in:text,port:port,transport:transport))
        }
        // The socket can close or be replaced while the process table is read.
        // Only a fresh bind check can declare this port available to the core.
        let remaining = try PortTransport.allCases.filter { try !LocalEndpoint.canBind(port,kind:$0.kind) }
        let owners = Dictionary(grouping:entries,by:\.pid).compactMap { pid, matches -> PortOwner? in
            guard let first = matches.first else { return nil }
            let identity = ProcessIdentity.read(pid)
            let name = identity?.name ?? ""
            let parent = identity.flatMap { $0.parent > 1 ? ProcessIdentity.read($0.parent) : nil }
            let transports = remaining.filter { kind in matches.contains { $0.transport == kind } }
            guard !transports.isEmpty else { return nil }
            return PortOwner(pid:pid,port:port,transports:transports,
                             name:name.isEmpty ? first.name : name,
                             parentName:parent?.name.isEmpty == false ? parent?.name : nil,
                             identity:identity)
        }.sorted { $0.pid < $1.pid }
        let missing = remaining.filter { kind in !owners.contains { $0.transports.contains(kind) } }
        var report = PortInspection(owners:owners,unidentified:missing)
        if missing.contains(.tcp) { report.closingTCP = closing }
        return report
    }

    /// The OS can retain FIN_WAIT_2 rows with a PID that has already exited.
    /// Count local sockets only. Never treat those PIDs as killable owners.
    static func closingConnections(sample: String, table: String, port: UInt16) -> Int {
        let closing: Set<String> = ["finwait1","finwait2","timewait","lastack","closing"]
        func isClosing(_ state: Substring) -> Bool {
            closing.contains(state.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let local = "tcp4 127.0.0.1:\(port)<->"
        let count = sample.split(whereSeparator:\.isNewline).reduce(0) { total,line in
            guard line.hasPrefix(local), !line.hasPrefix(local + "*:*,") else { return total }
            let fields = line.split(separator:",",omittingEmptySubsequences:false)
            return total + (fields.count >= 2 && isClosing(fields[1]) ? 1 : 0)
        }
        if count > 0 { return count }
        return table.split(whereSeparator:\.isNewline).reduce(0) { total,line in
            let fields = line.split(whereSeparator:\.isWhitespace)
            guard fields.count >= 6, fields[0].hasPrefix("tcp4"), fields[3] == "127.0.0.1.\(port)",
                  fields[4] != "*.*", isClosing(fields[5]) else { return total }
            return total + 1
        }
    }

    static func nettopListeners(in text: String, port: UInt16) -> Set<Listener> {
        var result = Set<Listener>()
        var wildcardV6 = Set<Listener>()
        var process: (pid_t,String)?
        let endpoints = Set(["127.0.0.1:\(port)<->*:*","*:\(port)<->*:*","0.0.0.0:\(port)<->*:*"])
        for line in text.split(whereSeparator:\.isNewline) {
            let fields = line.split(separator:",",omittingEmptySubsequences:false)
            guard fields.count >= 2 else { process = nil; continue }
            let first = fields[0]
            if first.contains("<->") {
                guard let (pid,name) = process, let space = first.firstIndex(of:" ") else { continue }
                let address = String(first[first.index(after:space)...])
                let isV4 = endpoints.contains(address)
                let isWildcard = address == "*.\(port)<->*.*"
                // A socket between bind() and listen() is labelled Closed on
                // Darwin. Only accept a *local* bind with no remote peer.
                let bound = ["listen","closed"].contains(fields[1].lowercased())
                switch first[..<space] {
                case "tcp4" where isV4 && bound: result.insert(Listener(pid:pid,name:name,transport:.tcp))
                case "udp4" where isV4: result.insert(Listener(pid:pid,name:name,transport:.udp))
                case "tcp6" where isWildcard && bound: wildcardV6.insert(Listener(pid:pid,name:name,transport:.tcp))
                case "udp6" where isWildcard: wildcardV6.insert(Listener(pid:pid,name:name,transport:.udp))
                default: continue
                }
            } else {
                process = nil
                guard let dot = first.lastIndex(of:"."),
                      let pid = pid_t(first[first.index(after:dot)...]), pid > 0 else { continue }
                process = (pid,String(first[..<dot]))
            }
        }
        // A dual-stack wildcard also blocks IPv4. Prefer a definite IPv4
        // listener when a separate IPv6-only socket has the same port.
        let definite = Set(result.map(\.transport))
        return result.union(wildcardV6.filter { !definite.contains($0.transport) })
    }

    static func listeners(in text: String, port: UInt16) -> Set<Listener> {
        var entries = Set<Listener>()
        var pidColumn: Int?
        for line in text.split(whereSeparator:\.isNewline) {
            let columns = line.split(whereSeparator:\.isWhitespace)
            guard let proto = columns.first else { continue }
            if proto == "Proto" {
                // Older releases print a numeric pid. Newer releases print process:pid.
                pidColumn = columns.firstIndex(of:"pid").map { $0 - 2 }
                continue
            }
            guard columns.count >= 9, proto.hasPrefix("tcp4") || proto.hasPrefix("udp4"),
                  ["127.0.0.1.\(port)","*.\(port)","0.0.0.0.\(port)"].contains(String(columns[3])),
                  columns[4] == "*.*" else { continue }
            let kind: PortTransport = proto.hasPrefix("tcp") ? .tcp : .udp
            guard kind == .udp || columns[5] == "LISTEN" || columns[5] == "CLOSED" else { continue }
            if let pidColumn {
                let index = pidColumn - (kind == .tcp ? 0 : 1)
                guard columns.indices.contains(index), index > 5, let pid = pid_t(columns[index]), pid > 0 else { continue }
                entries.insert(Listener(pid:pid,name:"本机进程",transport:kind))
            } else if let field = columns.last(where:{ $0.contains(":") }),
                      let colon = field.lastIndex(of:":"),
                      let pid = pid_t(field[field.index(after:colon)...]), pid > 0 {
                let name = String(field[..<colon])
                entries.insert(Listener(pid:pid,name:name.isEmpty ? "本机进程" : name,transport:kind))
            }
        }
        return entries
    }

    static func lsofArguments(_ port: UInt16, transport: PortTransport, pid: pid_t? = nil) -> [String] {
        var args = ["-nP","-w","-a","-i\(transport.rawValue):\(port)","-Fpcn"]
        if let pid { args += ["-p",String(pid)] }
        // LISTEN alone would miss unconnected bound descriptors. Both
        // openFiles and the privileged recheck require an exact local name,
        // so a connected socket ("local->peer") can never be targeted.
        return args
    }

    static func openFiles(in text: String, port: UInt16, transport: PortTransport) -> Set<Listener> {
        var result = Set<Listener>()
        var pid: pid_t?
        var name = "本机进程"
        for line in text.split(whereSeparator:\.isNewline) {
            switch line.first {
            case "p": pid = pid_t(line.dropFirst()); name = "本机进程"
            case "c": name = String(line.dropFirst())
            case "n":
                guard let pid, pid > 0,
                      ["127.0.0.1:\(port)","*:\(port)","0.0.0.0:\(port)"].contains(String(line.dropFirst())) else { continue }
                result.insert(Listener(pid:pid,name:name,transport:transport))
            default: continue
            }
        }
        return result
    }

    static func output(_ executable: String, _ arguments: [String], timeout: Double = 2.5,
                       readTimeout: Double = 0.5) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:executable)
        process.arguments = arguments
        process.environment = ["LC_ALL":"C","TZ":"UTC","PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        let buffer = OSAllocatedUnfairLock(initialState: Data())
        let readDone = DispatchSemaphore(value: 0)
        let handle = pipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = (try? handle.read(upToCount: 65_536)) ?? nil
                guard let chunk, !chunk.isEmpty else { break }
                buffer.withLock { data in
                    if data.count < 8 * 1024 * 1024 { data.append(chunk) }
                }
            }
            readDone.signal()
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if exited.wait(timeout: .now() + 0.15) == .timedOut, process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            try? handle.close()
            _ = readDone.wait(timeout: .now() + 0.2)
            return nil
        }
        guard readDone.wait(timeout: .now() + readTimeout) == .success else {
            try? handle.close()
            _ = readDone.wait(timeout: .now() + 0.2)
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return buffer.withLock { String(decoding: $0, as: UTF8.self) }
    }
}
