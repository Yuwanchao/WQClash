import Foundation
import Darwin
import Yams

/// Keep independent subscription and override documents. Only the merged in-memory
/// tree receives the private controller settings for a particular child process.
public struct ProfileContent: Sendable, Equatable {
    public let yaml: String
    public let overrides: String
    public let providers: [String: Data]
    public init(yaml: String, overrides: String = "", providers: [String: Data] = [:]) {
        self.yaml = yaml
        self.overrides = overrides
        self.providers = providers
    }
}

public enum ConfigBuilder {
    static let maximumBytes = 12 * 1024 * 1024
    static let maximumProviders = 32
    static let maximumTotalProviderBytes = maximumBytes * 4
    private static let strippedHTTPProviderKeys: Set<String> = ["url", "interval", "header", "proxy", "type", "path"]
    private static let upgradableProbeEndpoints: Set<String> = [
        "www.gstatic.com/generate_204",
        "gstatic.com/generate_204",
        "cp.cloudflare.com/generate_204",
        "connectivitycheck.gstatic.com/generate_204",
        "www.google.com/generate_204"
    ]

    struct ProviderFetchRequest: Sendable, Equatable {
        let relativePath: String
        let url: URL
    }
    private static let allowed: Set<String> = [
        "proxies","proxy-groups","proxy-providers","rule-providers","rules","sub-rules",
        "mode","log-level","hosts","ipv6","unified-delay","tcp-concurrent","global-client-fingerprint",
        "keep-alive-interval","keep-alive-idle","disable-keep-alive","find-process-mode",
        "global-ua","geodata-mode","geodata-loader","geosite-matcher","routing-mark","sniffer",
        "etag-support"
    ]

    private static func sanitize(_ node: Node, depth: Int, budget: inout Int) throws -> Node {
        guard depth < 48 else { throw MeridianError.invalidYAML }
        budget += 1
        guard budget <= 250_000 else { throw MeridianError.oversized }
        switch node {
        case .scalar(var scalar):
            scalar.anchor = nil
            return .scalar(scalar)
        case .sequence(let seq):
            let items = try seq.map { try sanitize($0, depth: depth + 1, budget: &budget) }
            return .sequence(Node.Sequence(items, seq.tag, seq.style, seq.mark))
        case .mapping(let map):
            var explicit = [(Node, Node)]()
            var mergedPairs = [(Node, Node)]()
            var seenExplicit = Set<String>()
            for (k, v) in map {
                if k.string == "<<" || k.tag.rawValue == Tag.Name.merge.rawValue {
                    let cleanValue = try sanitize(v, depth: depth + 1, budget: &budget)
                    if let subMap = cleanValue.mapping {
                        for pair in subMap { mergedPairs.append(pair) }
                    } else if let subSeq = cleanValue.sequence {
                        for item in subSeq {
                            guard let subMap = item.mapping else { throw MeridianError.invalidYAML }
                            for pair in subMap { mergedPairs.append(pair) }
                        }
                    } else {
                        throw MeridianError.invalidYAML
                    }
                } else {
                    let cleanKey = try sanitize(k, depth: depth + 1, budget: &budget)
                    let cleanVal = try sanitize(v, depth: depth + 1, budget: &budget)
                    if let keyName = cleanKey.string { seenExplicit.insert(keyName) }
                    explicit.append((cleanKey, cleanVal))
                }
            }
            if !mergedPairs.isEmpty {
                var inherited = [(Node, Node)]()
                var seenInherited = seenExplicit
                for (mk, mv) in mergedPairs {
                    if let name = mk.string {
                        guard seenInherited.insert(name).inserted else { continue }
                    }
                    inherited.append((mk, mv))
                }
                return Node(inherited + explicit)
            }
            return Node(explicit)
        case .alias:
            throw MeridianError.invalidYAML
        }
    }

    private static func parse(_ text: String) throws -> Node {
        guard text.utf8.count <= maximumBytes else { throw MeridianError.oversized }
        var yaml = try SecureSubscriptionSource.decodePayload(text)
        if yaml.first == "\u{feff}" { yaml.removeFirst() }
        guard yaml.utf8.count <= maximumBytes else { throw MeridianError.oversized }
        guard let result = try? Yams.compose(yaml: yaml), let map = result.mapping else {
            throw MeridianError.invalidYAML
        }
        let keys = map.compactMap { $0.key.string?.lowercased() }
        guard Set(keys).count == map.count else { throw MeridianError.invalidYAML }
        var budget = 0
        return try sanitize(result, depth: 0, budget: &budget)
    }

    public static func checkOverride(_ text: String) throws {
        _ = try patch(text)
    }

    public static func modeOverride(_ text: String) throws -> RouteMode? {
        try patch(text)["mode"]?.string.flatMap { RouteMode(rawValue:$0.lowercased()) }
    }

    static func hasEffectiveOverrides(_ text: String) -> Bool {
        var clean = text
        if clean.first == "\u{feff}" { clean.removeFirst() }
        return !clean.split(whereSeparator: \.isNewline).allSatisfy {
            let row = $0.trimmingCharacters(in: .whitespaces)
            return row.isEmpty || row.hasPrefix("#")
        }
    }

    private static func patch(_ text: String) throws -> Node {
        var clean = text
        if clean.first == "\u{feff}" { clean.removeFirst() }
        if !hasEffectiveOverrides(clean) { return [:] }
        guard let node = try? parse(clean), let mapping = node.mapping,
              mapping.allSatisfy({ allowed.contains($0.key.string ?? "") }) else {
            throw MeridianError.invalidOverride
        }
        if let mode = node["mode"], mode.string.flatMap({ RouteMode(rawValue:$0.lowercased()) }) == nil {
            throw MeridianError.invalidOverride
        }
        return node
    }

    private static func merge(_ base: Node, with overlay: Node, depth: Int = 0) throws -> Node {
        guard depth < 48 else { throw MeridianError.invalidOverride }
        guard var old = base.mapping, let next = overlay.mapping else { return overlay }
        for (key, value) in next {
            if let previous = old[key] {
                old[key] = try merge(previous, with: value, depth: depth+1)
            } else { old[key] = value }
        }
        return .mapping(old)
    }

    private static func validateProbeURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: SecureSubscriptionSource.invisibleCharacters)
        if !trimmed.isEmpty,
           !trimmed.contains(where: \.isWhitespace),
           !trimmed.contains("#"),
           var components = URLComponents(string: trimmed, encodingInvalidCharacters: true),
           components.scheme?.lowercased() == "http",
           components.user == nil,
           components.password == nil,
           components.fragment == nil,
           components.query == nil,
           components.port == nil || components.port == 80,
           let host = components.host?.lowercased(),
           upgradableProbeEndpoints.contains("\(host)\(components.path)") {
            components.scheme = "https"
            components.port = nil
            if let upgraded = components.string,
               let parsed = try? SecureSubscriptionSource.parse(upgraded) {
                return parsed.absoluteString
            }
        }
        guard let parsed = try? SecureSubscriptionSource.parse(raw) else {
            throw MeridianError.unsupportedProfile
        }
        return parsed.absoluteString
    }

    private static func validateHosts(_ node: Node) throws {
        guard let mapping = node.mapping else { throw MeridianError.unsupportedProfile }
        for (_, value) in mapping {
            if let target = value.string {
                guard !SecureSubscriptionSource.isBlockedHost(target) else {
                    throw MeridianError.unsupportedProfile
                }
            } else if let targets = value.sequence {
                guard !targets.isEmpty else { throw MeridianError.unsupportedProfile }
                for item in targets {
                    guard let target = item.string,
                          !SecureSubscriptionSource.isBlockedHost(target) else {
                        throw MeridianError.unsupportedProfile
                    }
                }
            } else {
                throw MeridianError.unsupportedProfile
            }
        }
    }

    private static func materializedFileProvider(_ provider: Node, path: String) -> Node {
        var pairs: [(Node, Node)] = [
            (Node("type"), Node("file")),
            (Node("path"), Node(path))
        ]
        if let mapping = provider.mapping {
            for (key, value) in mapping {
                if let name = key.string?.lowercased(), strippedHTTPProviderKeys.contains(name) {
                    continue
                }
                pairs.append((key, value))
            }
        }
        return Node(pairs)
    }

    /// Build a new top-level mapping rather than mutating untrusted listener settings.
    /// Fields like external-controller-unix, listeners and external-ui are never copied.
    private static func merged(_ profile: ProfileContent, materializeProviders: Bool = false) throws -> Node {
        let root = try parse(profile.yaml)
        let entries: [(Node,Node)] = (root.mapping?.compactMap { pair in
            guard let key = pair.key.string, allowed.contains(key) else { return nil }
            return (pair.key,pair.value)
        }) ?? []
        var result = try merge(Node(entries),with:patch(profile.overrides))
        let proxies = result["proxies"]?.sequence
        let providers = result["proxy-providers"]?.mapping
        guard (proxies?.count ?? 0) > 0 || (providers?.count ?? 0) > 0 else { throw MeridianError.invalidSubscription }
        if let hosts = result["hosts"] {
            try validateHosts(hosts)
        }
        var httpProviderCount = 0
        for kind in ["proxy-providers","rule-providers"] {
            guard let existing = result[kind] else { continue }
            guard let entries = existing.mapping else { throw MeridianError.invalidSubscription }
            var restricted = [(Node,Node)]()
            for (offset, pair) in entries.enumerated() {
                var provider = pair.value
                guard provider.mapping != nil else { throw MeridianError.unsupportedProfile }
                guard let type = provider["type"]?.string?.lowercased(), type == "http" || type == "inline" else {
                    throw MeridianError.unsupportedProfile
                }
                if var healthCheck = provider["health-check"] {
                    guard healthCheck.mapping != nil else { throw MeridianError.unsupportedProfile }
                    if let urlNode = healthCheck["url"] {
                        guard let rawURL = urlNode.string else { throw MeridianError.unsupportedProfile }
                        healthCheck["url"] = Node(try validateProbeURL(rawURL))
                        provider["health-check"] = healthCheck
                    }
                }
                if type == "http" {
                    httpProviderCount += 1
                    guard httpProviderCount <= maximumProviders else { throw MeridianError.unsupportedProfile }
                    guard let rawURL = provider["url"]?.string,
                          let parsedURL = try? SecureSubscriptionSource.parse(rawURL) else {
                        throw MeridianError.unsupportedProfile
                    }
                    let relativePath = "./providers/\(kind)-\(offset).yaml"
                    if materializeProviders {
                        guard profile.providers[relativePath] != nil else {
                            throw MeridianError.unsupportedProfile
                        }
                        provider = materializedFileProvider(provider, path: relativePath)
                    } else {
                        provider["url"] = Node(parsedURL.absoluteString)
                        provider["path"] = Node(relativePath)
                    }
                } else if provider["path"] != nil { throw MeridianError.unsupportedProfile }
                restricted.append((pair.key,provider))
            }
            result[kind] = Node(restricted)
        }
        if let existingGroups = result["proxy-groups"] {
            guard let groupSequence = existingGroups.sequence else { throw MeridianError.invalidSubscription }
            var sanitizedGroups: [Node] = []
            sanitizedGroups.reserveCapacity(groupSequence.count)
            for var group in groupSequence {
                guard group.mapping != nil else { throw MeridianError.invalidSubscription }
                if let urlNode = group["url"] {
                    guard let rawURL = urlNode.string else { throw MeridianError.unsupportedProfile }
                    group["url"] = Node(try validateProbeURL(rawURL))
                }
                sanitizedGroups.append(group)
            }
            result["proxy-groups"] = Node(sanitizedGroups)
        }
        // A node-only subscription needs a selector and a default route.
        if result["proxy-groups"]?.sequence?.isEmpty != false {
            let names = proxies?.compactMap { $0["name"] } ?? []
            let uses = providers?.map(\.key) ?? []
            var group: Node = ["name":"节点选择", "type":"select"]
            if !names.isEmpty { group["proxies"] = Node(names) }
            if !uses.isEmpty { group["use"] = Node(uses) }
            result["proxy-groups"] = Node([group])
        }
        if result["rules"]?.sequence?.isEmpty != false,
           let group = result["proxy-groups"]?.sequence?.first?["name"]?.string {
            result["rules"] = Node([Node("MATCH," + group)])
        }
        return result
    }

    static func httpProviderRequests(_ profile: ProfileContent) throws -> [ProviderFetchRequest] {
        let node = try merged(profile, materializeProviders: false)
        var requests: [ProviderFetchRequest] = []
        for kind in ["proxy-providers", "rule-providers"] {
            guard let entries = node[kind]?.mapping else { continue }
            for (offset, pair) in entries.enumerated() {
                let provider = pair.value
                guard provider["type"]?.string?.lowercased() == "http",
                      let rawURL = provider["url"]?.string,
                      let url = try? SecureSubscriptionSource.parse(rawURL) else {
                    continue
                }
                requests.append(ProviderFetchRequest(
                    relativePath: "./providers/\(kind)-\(offset).yaml",
                    url: url
                ))
            }
        }
        return requests
    }

    static func resolveProviders(for profile: ProfileContent, using source: any SubscriptionSource,
                                 forceRefresh: Bool = false) async throws -> ProfileContent {
        let requests = try httpProviderRequests(profile)
        guard !requests.isEmpty else {
            return ProfileContent(yaml: profile.yaml, overrides: profile.overrides)
        }
        var resolved: [String: Data] = [:]
        var totalBytes = 0
        for request in requests {
            try Task.checkCancellation()
            let data: Data
            if !forceRefresh, let existing = profile.providers[request.relativePath] {
                data = existing
            } else {
                data = try await source.downloadProvider(request.url)
            }
            guard data.count <= maximumBytes else { throw MeridianError.oversized }
            totalBytes += data.count
            guard totalBytes <= maximumTotalProviderBytes else { throw MeridianError.oversized }
            resolved[request.relativePath] = data
        }
        return ProfileContent(yaml: profile.yaml, overrides: profile.overrides, providers: resolved)
    }

    static func count(_ profile: ProfileContent) throws -> Int {
        let node = try merged(profile)
        return node["proxies"]?.sequence?.count ?? 0
    }

    static func build(profile: ProfileContent, mixedPort: UInt16, controller: UInt16, secret: String,
                      mode: RouteMode? = nil, exitChannel: ExitChannel? = nil,
                      exitChannels: [ExitChannel] = [], materializeProviders: Bool = false) throws -> String {
        guard LocalEndpoint.allowed(mixedPort), LocalEndpoint.allowed(controller), controller != mixedPort,
              !secret.isEmpty else { throw MeridianError.unsafeConfiguration }
        var node = try merged(profile, materializeProviders: materializeProviders)
        let allChannels = exitChannels.isEmpty ? (exitChannel.map { [$0] } ?? []) : exitChannels
        if !allChannels.isEmpty {
            var usedPorts: Set<UInt16> = [mixedPort, controller]
            var usedSelectors = Set<String>()
            for channel in allChannels {
                guard LocalEndpoint.allowed(channel.port),
                      usedPorts.insert(channel.port).inserted,
                      usedSelectors.insert(channel.selector).inserted else {
                    throw MeridianError.unsafeConfiguration
                }
            }
            // Private selectors test exact leaves in parallel even when subscription
            // rules send IP-checking sites DIRECT or through a different group.
            let names = node["proxies"]?.sequence?.compactMap { $0["name"] } ?? []
            let providers = node["proxy-providers"]?.mapping?.map(\.key) ?? []
            var groups = node["proxy-groups"]?.sequence?.map { $0 } ?? []
            var listeners: [Node] = []
            for (index, channel) in allChannels.enumerated() {
                var selector: Node = ["type":"select", "hidden":"true", "empty-fallback":"REJECT"]
                selector["name"] = Node(channel.selector)
                selector["proxies"] = Node([Node("REJECT")] + names)
                if !providers.isEmpty { selector["use"] = Node(providers) }
                groups.append(selector)

                var listener: Node = [
                    "name": Node(index == 0 ? "meridian-exit" : "meridian-exit-\(index)"),
                    "type": "http",
                    "listen": "127.0.0.1"
                ]
                listener["port"] = Node(String(channel.port))
                listener["proxy"] = Node(channel.selector)
                let user: Node = ["username":Node(channel.user), "password":Node(channel.password)]
                listener["users"] = Node([user])
                listeners.append(listener)
            }
            node["proxy-groups"] = Node(groups)
            node["listeners"] = Node(listeners)
        }
        node["mixed-port"] = Node(String(mixedPort))
        node["external-controller"] = Node("127.0.0.1:\(controller)")
        node["secret"] = Node(secret, .implicit, .doubleQuoted)
        node["allow-lan"] = "false"
        node["bind-address"] = "127.0.0.1"
        node["tun"] = ["enable":"false"]
        node["dns"] = ["enable":"false"]
        node["geo-auto-update"] = "false"
        node["profile"] = ["store-selected":"false", "store-fake-ip":"false"]
        let configuredMode = node["mode"]?.string.flatMap { RouteMode(rawValue:$0.lowercased()) }
        node["mode"] = Node((mode ?? configuredMode ?? .rule).rawValue)
        if node["log-level"] == nil { node["log-level"] = "info" }
        if node["unified-delay"] == nil { node["unified-delay"] = "true" }
        if node["ipv6"] == nil { node["ipv6"] = "false" }
        do { return try Yams.serialize(node: node, allowUnicode: true) }
        catch { throw MeridianError.invalidYAML }
    }
}

public enum LocalEndpoint {
    public static let defaultPort: UInt16 = 7907

    public static func parse(_ text: String) throws -> UInt16 {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = UInt16(digits), allowed(port) else { throw MeridianError.invalidPort }
        return port
    }

    public static func allowed(_ port: UInt16) -> Bool {
        // Zero asks the OS to choose a port. It is not a fixed listener.
        port != 0
    }

    public static func available(_ port: UInt16) throws {
        guard allowed(port) else { throw MeridianError.invalidPort }
        guard try canBind(port, kind:SOCK_STREAM), try canBind(port, kind:SOCK_DGRAM) else {
            throw MeridianError.occupied(port)
        }
    }

    /// Check both listeners after the core has confirmed its configured port.
    /// A permission error or a single bound transport is not a ready mixed port.
    static func mixedPortBound(_ port: UInt16) throws -> Bool {
        guard allowed(port) else { throw MeridianError.invalidPort }
        return try !canBind(port, kind:SOCK_STREAM) && !canBind(port, kind:SOCK_DGRAM)
    }

    static func freePort(excluding: Set<UInt16> = []) throws -> UInt16 {
        for _ in 0..<32 {
            guard let port = try bindProbe(0,kind:SOCK_STREAM), allowed(port),
                  !excluding.contains(port) else { continue }
            do { try available(port); return port }
            catch MeridianError.occupied { continue }
        }
        throw MeridianError.noFreePort
    }

    static func canBind(_ port: UInt16, kind: Int32) throws -> Bool {
        if try bindProbe(port,kind:kind) != nil { return true }
        guard kind == SOCK_STREAM else { return false }
        // On Darwin a reusable TCP socket can bind over a wildcard listener.
        // Check both addresses to distinguish that case from a closed socket
        // in TIME_WAIT. These probes never listen, connect or exchange traffic.
        return try bindProbe(port,kind:kind,reuse:true) != nil &&
                   bindProbe(port,kind:kind,reuse:true,address:INADDR_ANY) != nil
    }

    /// Only EADDRINUSE means a conflict. Report access errors separately.
    private static func bindProbe(_ port: UInt16, kind: Int32, reuse: Bool = false,
                                  address host: in_addr_t = INADDR_LOOPBACK) throws -> UInt16? {
        let descriptor = socket(AF_INET,kind,0)
        guard descriptor >= 0 else { throw MeridianError.portCheckFailed }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        defer { Darwin.close(descriptor) }
        if reuse {
            var yes: Int32 = 1
            guard setsockopt(descriptor,SOL_SOCKET,SO_REUSEADDR,&yes,socklen_t(MemoryLayout<Int32>.size)) == 0
            else { throw MeridianError.portCheckFailed }
        }
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = host.bigEndian
        address.sin_port = port.bigEndian
        let status = try withUnsafeMutablePointer(to:&address) {
            try $0.withMemoryRebound(to:sockaddr.self,capacity:1) { ptr -> Bool in
                if Darwin.bind(descriptor,ptr,size) != 0 {
                    switch errno {
                    case EADDRINUSE: return false
                    case EACCES, EPERM:
                        if port != 0 { throw MeridianError.portPermission(port) }
                        throw MeridianError.portCheckFailed
                    default: throw MeridianError.portCheckFailed
                    }
                }
                if port == 0 && getsockname(descriptor,ptr,&size) != 0 { throw MeridianError.portCheckFailed }
                return true
            }
        }
        return status ? UInt16(bigEndian:address.sin_port) : nil
    }
}
