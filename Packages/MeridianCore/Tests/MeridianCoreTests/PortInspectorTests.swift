import Darwin
import Foundation
import Testing
@testable import MeridianCore

@Suite(.serialized)
struct PortInspectorTests {
    @Test func oldFINWaitConnectionsExplainTheDelayWithoutTargetingTheDeadPID() {
        let old = (1...11).map { "tcp4 127.0.0.1:7897<->127.0.0.1:\(51000 + $0),FinWait2," }
        let sample = (["verge-mihomo.3169,,"] + old + [
            "tcp4 127.0.0.1:17897<->127.0.0.1:1234,FinWait2,",
            "tcp4 127.0.0.1:30507<->127.0.0.1:7897,TimeWait,",
            "tcp4 127.0.0.1:7897<->127.0.0.1:3456,Established,",
            "tcp4 127.0.0.1:7897<->*:*,TimeWait,"
        ]).joined(separator:"\n")
        let table = "tcp4 0 0 127.0.0.1.7897 127.0.0.1.51001 FIN_WAIT_2 0 0 0 0 :3169"
        #expect(PortInspector.closingConnections(sample:sample,table:table,port:7897) == 11)
        #expect(PortInspector.closingConnections(sample:"",table:table,port:7897) == 1)
        #expect(PortInspector.nettopListeners(in:sample,port:7897).isEmpty)
        #expect(PortInspector.listeners(in:table,port:7897).isEmpty)
    }

    @Test func bothTransportsMustBelongToTheActualRunner() {
        let core = ProcessIdentity(pid:42,parent:20,uid:geteuid(),started:123,executable:"/tmp/mihomo")
        func value(_ protocols: [PortTransport]) -> PortInspection {
            let owner = PortOwner(pid:42,port:7897,transports:protocols,name:core.name,parentName:nil,identity:core)
            return PortInspection(owners:[owner],unidentified:[])
        }
        #expect(value([.tcp,.udp]).ownedByCore(runner:20))
        #expect(!value([.tcp]).ownedByCore(runner:20))
        #expect(!value([.tcp,.udp]).ownedByCore(runner:21))
    }

    @Test func boundDescriptorIsDifferentFromAClosingOrRemoteConnection() {
        let sample = """
        worker.221,,
        tcp4 127.0.0.1:7897<->*:*,Closed,
        peer.222,,
        tcp4 127.0.0.1:53212<->127.0.0.1:7897,Closed,
        tcp4 127.0.0.1:7897<->127.0.0.1:53212,TimeWait,
        tcp4 127.0.0.1:7897<->*:*,TimeWait,
        """
        #expect(PortInspector.nettopListeners(in:sample,port:7897) == [
            PortInspector.Listener(pid:221,name:"worker",transport:.tcp)
        ])
        let table = """
        tcp4 0 0 127.0.0.1.7897 *.* CLOSED 0 0 131072 131072 worker:221 0
        tcp4 0 0 127.0.0.1.7897 127.0.0.1.41230 TIME_WAIT 0 0 131072 131072 peer:222 0
        """
        #expect(PortInspector.listeners(in:table,port:7897).map(\.pid) == [221])
        let descriptors = "p221\ncworker\nn127.0.0.1:7897\np222\ncpeer\nn127.0.0.1:7897->127.0.0.1:41230"
        #expect(PortInspector.openFiles(in:descriptors,port:7897,transport:.tcp).map(\.pid) == [221])
    }

    @Test func releaseRequiresSustainedAvailabilityAcrossBothTransports() {
        let start = ContinuousClock.now
        let free = PortInspection(owners:[],unidentified:[])
        let tcp = PortInspection(owners:[],unidentified:[.tcp])
        let udp = PortInspection(owners:[],unidentified:[.udp])
        let owner = PortOwner(pid:221,port:7897,transports:[.tcp],name:"replacement",parentName:nil,identity:nil)
        let busy = PortInspection(owners:[owner],unidentified:[])
        #expect(!free.waitingForRelease && !busy.waitingForRelease)
        #expect(tcp.waitingForRelease && !tcp.isFree)
        var pending = PortRelease()
        func ready(_ report: PortInspection, _ ms: Int) -> Bool {
            pending.observe(report,at:start.advanced(by:.milliseconds(ms)))
        }
        #expect(!ready(free,0))
        #expect(!ready(free,800))
        #expect(!ready(busy,1500))
        #expect(!ready(free,1600))
        #expect(!ready(udp,2200))
        #expect(!ready(free,2600))
        #expect(!ready(tcp,3400))
        #expect(!ready(free,4200))
        #expect(!ready(free,9000))
        #expect(!ready(free,9800))
        #expect(ready(free,10600))
    }

    @Test func onlyTheMatchingClashServiceCanIdentifyItsGUI() {
        let prefix = "io.github.clash-verge-rev.clash-verge-rev"
        func service(_ suffix: String, uid: uid_t = 0, pid: pid_t = 43) -> ProcessIdentity {
            ProcessIdentity(pid:pid,parent:1,uid:uid,started:100,executable:
                "/Library/PrivilegedHelperTools/\(prefix)\(suffix).service.bundle/Contents/MacOS/clash-verge-service")
        }
        let core = ProcessIdentity(pid:132,parent:43,uid:0,started:300,executable:
            "/Library/Application Support/clash-verge-service-dev/cores/verge-mihomo")
        #expect(PortOwner.clashApplication(core:core,service:service(".dev")) == prefix+".dev")
        #expect(PortOwner.clashApplication(core:core,service:service("")) == nil)
        #expect(PortOwner.clashApplication(core:core,service:service(".dev",uid:501)) == nil)
        #expect(PortOwner.clashApplication(core:core,service:service(".dev",pid:44)) == nil)
        let other = ProcessIdentity(pid:132,parent:43,uid:0,started:300,executable:"/tmp/verge-mihomo")
        #expect(PortOwner.clashApplication(core:other,service:service(".dev")) == nil)
    }

    @Test func numericSampleRecognizesServicesAndSkipsConnections() {
        let sample = """
        ,state,
        service.helper.125,,
        tcp4 127.0.0.1:7897<->*:*,Listen,
        udp4 127.0.0.1:7897<->*:*,,
        tcp4 127.0.0.1:7897<->*:*,Listen,
        client.100,,
        tcp4 127.0.0.1:51852<->127.0.0.1:7897,Established,
        tcp4 127.0.0.1:7897<->127.0.0.1:12434,Established,
        udp4 127.0.0.1:7897<->127.0.0.1:12434,,
        tcp4 127.0.0.1:17897<->*:*,Listen,
        tcp4 192.0.2.13:7897<->*:*,Listen,
        tcp6 ::1.7897<->*.*,Listen,
        tcp6 *.7897<->*.*,Listen,
        another.987,,
        udp4 *:7897<->*:*,,
        tcp6 *.8091<->*.*,Listen,
        """
        typealias Listener = PortInspector.Listener
        #expect(PortInspector.nettopListeners(in:sample,port:7897) == Set([
            Listener(pid:125,name:"service.helper",transport:.tcp),
            Listener(pid:125,name:"service.helper",transport:.udp),
            Listener(pid:987,name:"another",transport:.udp)
        ]))
        #expect(PortInspector.nettopListeners(in:sample,port:8091) == [
            Listener(pid:987,name:"another",transport:.tcp)
        ])
    }

    @Test func socketTableAndDescriptorFallbacksMatchExactLocalEndpoints() {
        let numeric = """
        Proto Recv-Q Send-Q Local Address Foreign Address (state) rhiwat shiwat pid epid state
        tcp4 0 0 127.0.0.1.7897 *.* LISTEN 131072 131072 170 0 0
        udp4 0 0 *.7897 *.* 786896 9216 174 0 0
        tcp4 0 0 127.0.0.1.7897 127.0.0.1.51213 ESTABLISHED 131072 131072 175 0 0
        """
        let table = """
        Proto Recv-Q Send-Q Local Address Foreign Address (state) rxbytes txbytes rhiwat shiwat process:pid state
        tcp46 0 0 *.7897 *.* LISTEN 0 0 131072 131072 listener:234 0
        udp4 0 0 0.0.0.0.7897 *.* 0 0 786896 9216 server:642 0
        tcp4 0 0 127.0.0.1.1234 *.* LISTEN 0 0 131072 131072 client:543 0
        """
        #expect(Set(PortInspector.listeners(in:numeric,port:7897).map(\.pid)) == [170,174])
        #expect(Set(PortInspector.listeners(in:table,port:7897).map(\.pid)) == [234,642])
        let files = "p21\ncfirst\nn127.0.0.1:7897\np33\ncsecond\nn*:7897\np82\ncc\nn127.0.0.1:4021->127.0.0.1:7897\np84\nn*:78970"
        #expect(Set(PortInspector.openFiles(in:files,port:7897,transport:.tcp).map(\.pid)) == [21,33])
    }

    @Test func warnsForAnyEnabledLocalSystemProxyOnMatchingPort() {
        for kind in ProxyLease.protocols {
            let settings: [String:Any] = [kind+"Enable":1,kind+"Port":7897,kind+"Proxy":"localhost"]
            #expect(PortInspector.systemProxyUses(7897,settings:settings))
            #expect(!PortInspector.systemProxyUses(7907,settings:settings))
        }
        #expect(!PortInspector.systemProxyUses(7897,settings:["HTTPEnable":0,"HTTPPort":7897,"HTTPProxy":"127.0.0.1"]))
        #expect(!PortInspector.systemProxyUses(7897,settings:["SOCKSEnable":1,"SOCKSPort":7897,"SOCKSProxy":"192.0.2.9"]))
    }

    @Test func protectedIdentitiesAndServiceLabels() async throws {
        let mine = try #require(ProcessIdentity.read(getpid()))
        let own = PortOwner(pid:mine.pid,port:7897,transports:[.tcp],name:mine.name,parentName:nil,identity:mine)
        #expect(own.protection != nil)
        await #expect(throws:PortActionError.protectedProcess) { try await PortInspector.end(own,action:.force) }
        for path in ["", "/System/Library/Example", "/usr/libexec/a", "/sbin/launchd", "/Applications/Meridian.app/Contents/Helpers/mihomo"] {
            let protected = ProcessIdentity(pid:245,parent:1,uid:0,started:11,executable:path)
            #expect(protected.protection != nil)
        }
        let service = ProcessIdentity(pid:268,parent:92,uid:0,started:11,
            executable:"/Library/Application Support/clash-verge-service-dev/cores/verge-mihomo")
        let root = PortOwner(pid:service.pid,port:7897,transports:[.tcp,.udp],
            name:service.name,parentName:"clash-verge-service",identity:service)
        #expect(root.title == "Clash Verge · verge-mihomo")
        #expect(root.protection == nil)
        #expect(root.requiresAdministrator == (geteuid() != 0))
    }

    private func start(_ port: UInt16, _ transport: PortTransport = .tcp) async throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath:"/usr/bin/nc")
        child.arguments = (transport == .udp ? ["-u"] : []) + ["-4","-l","127.0.0.1",String(port)]
        child.standardInput = Pipe()
        child.standardError = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        do {
            for _ in 0..<80 {
                guard child.isRunning else { break }
                if try !LocalEndpoint.canBind(port,kind:transport.kind) { return child }
                try await Task.sleep(for:.milliseconds(25))
            }
            throw MeridianError.unavailable
        } catch {
            if child.isRunning { child.terminate() }
            throw error
        }
    }

    private func waitForExit(_ child: Process) async throws {
        for _ in 0..<80 {
            if !child.isRunning { return }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw MeridianError.unavailable
    }

    private func owner(of child: Process, on port: UInt16) async throws -> PortOwner {
        let report = try await PortInspector.inspect(port)
        let match = try #require(report.owners.first { $0.pid == child.processIdentifier })
        try #require(match.path == "/usr/bin/nc" && child.isRunning && match.protection == nil)
        return match
    }

    @Test func separateOwnersCanBeStoppedOneAtATime() async throws {
        let port = try LocalEndpoint.freePort()
        let tcp = try await start(port)
        defer { if tcp.isRunning { tcp.terminate() } }
        let udp = try await start(port,.udp)
        defer { if udp.isRunning { udp.terminate() } }
        let a = try await owner(of:tcp,on:port)
        let b = try await owner(of:udp,on:port)
        #expect(a.transports == [.tcp] && b.transports == [.udp])
        try await PortInspector.end(a,action:.quit)
        try await waitForExit(tcp)
        #expect(tcp.terminationStatus == SIGTERM)
        let remaining = try await PortInspector.inspect(port)
        #expect(remaining.owners == [b] && remaining.unidentified.isEmpty && udp.isRunning)
        try await PortInspector.end(b,action:.force)
        try await waitForExit(udp)
        #expect(udp.terminationStatus == SIGKILL)
        let released = try await PortInspector.inspect(port)
        #expect(released.isFree)
        try LocalEndpoint.available(port)
    }

    @Test func staleProcessOrReusedPIDNeverTargetsReplacement() async throws {
        let port = try LocalEndpoint.freePort()
        let first = try await start(port)
        defer { if first.isRunning { first.terminate() } }
        let old = try await owner(of:first,on:port)
        let original = try #require(old.identity)
        let differentStart = ProcessIdentity(pid:original.pid,parent:original.parent,uid:original.uid,
            started:original.started - 1,executable:original.executable)
        let stale = PortOwner(pid:old.pid,port:port,transports:old.transports,
            name:old.name,parentName:old.parentName,identity:differentStart)
        await #expect(throws:PortActionError.changed) { try await PortInspector.end(stale,action:.force) }
        try #require(first.isRunning)
        first.terminate()
        try await waitForExit(first)
        let second = try await start(port)
        defer { if second.isRunning { second.terminate() } }
        await #expect(throws:PortActionError.changed) { try await PortInspector.end(old,action:.force) }
        #expect(second.isRunning)
    }

    @Test @MainActor func postAuthorizationChecksRunWithoutPrivilegesOnTestSocket() async throws {
        let port = try LocalEndpoint.freePort()
        let child = try await start(port)
        defer { if child.isRunning { child.terminate() } }
        let local = try await owner(of:child,on:port)
        let command = try PortInspector.administratorCommand(local,action:.force)
        let source = PortInspector.authorizationSource(command)
        let script = try #require(NSAppleScript(source:source))
        var details: NSDictionary?
        let compiled = script.compileAndReturnError(&details)
        #expect(compiled && details == nil)
        // Never execute the privileged AppleScript or ask for credentials in tests.
        let signal = "exec /bin/kill -KILL \(child.processIdentifier)"
        try #require(command.hasSuffix(signal))
        let checks = String(command.dropLast(signal.count)) + "echo verified"
        #expect(!checks.contains("/bin/kill"))
        #expect(PortInspector.output("/bin/sh",["-c",checks]) == "verified\n")
        child.terminate()
        try await waitForExit(child)
        #expect(PortInspector.output("/bin/sh",["-c",checks]) == nil)
    }

    @Test func outputClosesPipeAndReturnsNilOnReadTimeout() {
        let started = ContinuousClock.now
        let result = PortInspector.output(
            "/bin/sh",
            ["-c", "printf 'partial'; /bin/sleep 5 & exit 0"],
            timeout: 1.0,
            readTimeout: 0.15
        )
        #expect(result == nil)
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func outputCollectsMultiChunkStdoutConcurrentlyWithoutDataLoss() async {
        let script = "i=0; while [ $i -lt 500 ]; do printf '%0200d\\n' \"$i\"; i=$((i+1)); done"
        let expected = (0..<500).map { index in
            let digits = String(index)
            return String(repeating: "0", count: max(0, 200 - digits.count)) + digits + "\n"
        }.joined()
        let results = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    PortInspector.output("/bin/sh", ["-c", script], timeout: 5.0)
                }
            }
            var collected: [String?] = []
            for await item in group { collected.append(item) }
            return collected
        }
        #expect(results.count == 4)
        for item in results {
            #expect(item == expected)
        }
    }
}
