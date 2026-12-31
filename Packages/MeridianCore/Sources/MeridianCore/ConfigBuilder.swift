import Foundation
import Darwin
import Yams

/// Keep independent subscription and override documents. Only the merged in-memory
/// tree receives the private controller settings for a particular child process.
public struct ProfileContent: Sendable, Equatable {
    public let yaml: String
    public let overrides: String
    public init(yaml: String, overrides: String = "") {
        self.yaml = yaml
        self.overrides = overrides
    }
}

public enum ConfigBuilder {
    static let maximumBytes = 12 * 1024 * 1024
    @TaskLocal static var parseObserver: (@Sendable () -> Void)? = nil

    struct Prepared {
        let node: Node
        let count: Int
    }

    private static let allowed: Set<String> = [
        "proxies","proxy-groups","proxy-providers","rule-providers","rules","sub-rules",
        "mode","log-level","hosts","ipv6","unified-delay","tcp-concurrent","global-client-fingerprint",
        "keep-alive-interval","keep-alive-idle","disable-keep-alive","find-process-mode",
        "global-ua","geodata-mode","geodata-loader","geosite-matcher","routing-mark","sniffer",
        "etag-support"
    ]

    private static let allowedHTTPProxyProviderFields: Set<String> = [
        "interval", "proxy", "size-limit", "header", "health-check",
        "override", "filter", "exclude-filter", "exclude-type", "dialer-proxy",
        "additional-prefix", "additional-suffix", "expected-status"
    ]
    private static let allowedInlineProxyProviderFields: Set<String> = [
        "payload", "health-check", "override", "filter",
        "exclude-filter", "exclude-type", "dialer-proxy",
        "additional-prefix", "additional-suffix"
    ]
    private static let allowedHTTPRuleProviderFields: Set<String> = [
        "behavior", "format", "interval", "proxy", "size-limit", "header"
    ]
    private static let allowedInlineRuleProviderFields: Set<String> = [
        "behavior", "format", "payload"
    ]
    private static let upgradableProbeEndpoints: Set<String> = [
        "www.gstatic.com/generate_204",
        "gstatic.com/generate_204",
        "cp.cloudflare.com/generate_204",
        "connectivitycheck.gstatic.com/generate_204",
        "www.google.com/generate_204"
    ]

    private static func scalarKey(_ node: Node) -> String? {
        node.scalar?.string
    }

    private static func stringKey(_ node: Node) -> String? {
        guard case .scalar(let scalar) = node,
              node.tag.rawValue == Tag.Name.str.rawValue else { return nil }
        return scalar.string
    }

    private static func validateProbeURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: SecureSubscriptionSource.invisibleCharacters)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              !trimmed.contains("#"),
              var components = URLComponents(string: trimmed, encodingInvalidCharacters: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let host = components.host,
              !host.isEmpty,
              !SecureSubscriptionSource.isBlockedHost(host) else {
            throw MeridianError.unsupportedProfile
        }
        if scheme == "http",
           (components.port == nil || components.port == 80),
           upgradableProbeEndpoints.contains("\(host.lowercased())\(components.path)") {
            components.scheme = "https"
            components.port = nil
        }
        guard let url = components.url else {
            throw MeridianError.unsupportedProfile
        }
        return url.absoluteString
    }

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
                if k.scalar?.string == "<<" || k.tag.rawValue == Tag.Name.merge.rawValue {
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
                    guard let keyName = scalarKey(cleanKey) else { throw MeridianError.invalidYAML }
                    guard seenExplicit.insert(keyName.lowercased()).inserted else {
                        throw MeridianError.invalidYAML
                    }
                    let cleanVal = try sanitize(v, depth: depth + 1, budget: &budget)
                    explicit.append((cleanKey, cleanVal))
                }
            }
            if !mergedPairs.isEmpty {
                var inherited = [(Node, Node)]()
                var seenInherited = seenExplicit
                for (mk, mv) in mergedPairs {
                    guard let name = scalarKey(mk) else { throw MeridianError.invalidYAML }
                    guard seenInherited.insert(name.lowercased()).inserted else { continue }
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
        parseObserver?()
        guard text.utf8.count <= maximumBytes else { throw MeridianError.oversized }
        var yaml = try SecureSubscriptionSource.decodePayload(text)
        if yaml.first == "\u{feff}" { yaml.removeFirst() }
        guard yaml.utf8.count <= maximumBytes else { throw MeridianError.oversized }
        guard let result = try? Yams.compose(yaml: yaml), result.mapping != nil else {
            throw MeridianError.invalidYAML
        }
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
        guard let old = base.mapping, let next = overlay.mapping else { return overlay }
        var pairs = [(Node, Node)]()
        var indexByLower = [String: Int]()
        for (key, value) in old {
            guard let name = scalarKey(key) else { throw MeridianError.invalidYAML }
            let lower = name.lowercased()
            guard indexByLower[lower] == nil else { throw MeridianError.invalidYAML }
            indexByLower[lower] = pairs.count
            pairs.append((key, value))
        }
        var seenOverlay = Set<String>()
        for (key, value) in next {
            guard let name = scalarKey(key) else { throw MeridianError.invalidOverride }
            let lower = name.lowercased()
            guard seenOverlay.insert(lower).inserted else { throw MeridianError.invalidOverride }
            if let index = indexByLower[lower] {
                let existing = pairs[index]
                guard let existingName = scalarKey(existing.0), existingName == name else {
                    throw MeridianError.invalidOverride
                }
                pairs[index] = (existing.0, try merge(existing.1, with: value, depth: depth + 1))
            } else {
                indexByLower[lower] = pairs.count
                pairs.append((key, value))
            }
        }
        return Node(pairs)
    }

    private static func rebuildProvider(_ node: Node, kind: String, offset: Int) throws -> Node {
        guard let mapping = node.mapping else { throw MeridianError.unsupportedProfile }
        var normalized = [String: Node]()
        var orderedKeys = [String]()
        for (rawKey, value) in mapping {
            guard let name = stringKey(rawKey) else { throw MeridianError.invalidYAML }
            let lower = name.lowercased()
            guard normalized[lower] == nil else { throw MeridianError.invalidYAML }
            normalized[lower] = value
            orderedKeys.append(lower)
        }
        guard let type = normalized["type"]?.string?.lowercased(),
              type == "http" || type == "inline" else {
            throw MeridianError.unsupportedProfile
        }
        if var healthCheck = normalized["health-check"] {
            guard healthCheck.mapping != nil else { throw MeridianError.unsupportedProfile }
            if let urlNode = healthCheck["url"] {
                guard let rawURL = urlNode.string else { throw MeridianError.unsupportedProfile }
                healthCheck["url"] = Node(try validateProbeURL(rawURL))
                normalized["health-check"] = healthCheck
            }
        }
        let allowedFields: Set<String>
        if kind == "proxy-providers" {
            allowedFields = type == "http"
                ? allowedHTTPProxyProviderFields
                : allowedInlineProxyProviderFields
        } else {
            allowedFields = type == "http"
                ? allowedHTTPRuleProviderFields
                : allowedInlineRuleProviderFields
        }
        var pairs: [(Node, Node)] = [(Node("type"), Node(type))]
        if type == "http" {
            guard let urlNode = normalized["url"],
                  let url = urlNode.string,
                  let parsedURL = try? SecureSubscriptionSource.parse(url) else {
                throw MeridianError.unsupportedProfile
            }
            pairs.append((Node("url"), Node(parsedURL.absoluteString)))
            pairs.append((Node("path"), Node("./providers/\(kind)-\(offset).yaml")))
        } else if normalized["path"] != nil {
            throw MeridianError.unsupportedProfile
        }
        for key in orderedKeys where allowedFields.contains(key) {
            if let value = normalized[key] {
                pairs.append((Node(key), value))
            }
        }
        return .mapping(Node.Mapping(pairs))
    }

    /// Build a new top-level mapping rather than mutating untrusted listener settings.
    /// Fields like external-controller-unix, listeners and external-ui are never copied.
    private static func merged(_ profile: ProfileContent) throws -> Node {
        let root = try parse(profile.yaml)
        let entries: [(Node,Node)] = (root.mapping?.compactMap { pair in
            guard let key = pair.key.string, allowed.contains(key) else { return nil }
            return (pair.key,pair.value)
        }) ?? []
        var result = try merge(Node(entries),with:patch(profile.overrides))
        let proxies = result["proxies"]?.sequence
        let providers = result["proxy-providers"]?.mapping
        guard (proxies?.count ?? 0) > 0 || (providers?.count ?? 0) > 0 else { throw MeridianError.invalidSubscription }
        for kind in ["proxy-providers","rule-providers"] {
            guard let existing = result[kind] else { continue }
            guard let entries = existing.mapping else { throw MeridianError.invalidSubscription }
            var restricted = [(Node, Node)]()
            for (offset, pair) in entries.enumerated() {
                let provider = try rebuildProvider(pair.value, kind: kind, offset: offset)
                restricted.append((pair.key, provider))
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

    static func prepare(_ profile: ProfileContent) throws -> Prepared {
        let node = try merged(profile)
        return Prepared(node: node, count: node["proxies"]?.sequence?.count ?? 0)
    }

    static func count(_ profile: ProfileContent) throws -> Int {
        try prepare(profile).count
    }

    static func build(profile: ProfileContent, mixedPort: UInt16, controller: UInt16, secret: String,
                      mode: RouteMode? = nil, exitChannel: ExitChannel? = nil,
                      exitChannels: [ExitChannel] = []) throws -> String {
        guard LocalEndpoint.allowed(mixedPort), LocalEndpoint.allowed(controller), controller != mixedPort,
              !secret.isEmpty else { throw MeridianError.unsafeConfiguration }
        let prepared = try prepare(profile)
        return try build(prepared: prepared, mixedPort: mixedPort, controller: controller, secret: secret,
                         mode: mode, exitChannel: exitChannel, exitChannels: exitChannels)
    }

    static func build(prepared: Prepared, mixedPort: UInt16, controller: UInt16, secret: String,
                      mode: RouteMode? = nil, exitChannel: ExitChannel? = nil,
                      exitChannels: [ExitChannel] = []) throws -> String {
        guard LocalEndpoint.allowed(mixedPort), LocalEndpoint.allowed(controller), controller != mixedPort,
              !secret.isEmpty else { throw MeridianError.unsafeConfiguration }
        var node = prepared.node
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
