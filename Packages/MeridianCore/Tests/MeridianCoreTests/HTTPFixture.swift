import Foundation
import Network
@testable import MeridianCore

/// Test-only HTTP fixture. It accepts local connections and has no upstream.
final class HTTPFixture: Sendable {
    private let listener: NWListener
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(exitTag: String? = nil) async throws -> HTTPFixture {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using:parameters)
        let states = AsyncStream<UInt16?>.makeStream()
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: states.continuation.yield(listener?.port?.rawValue)
            case .failed, .cancelled: states.continuation.yield(nil)
            default: return
            }
            states.continuation.finish()
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue:.global(qos:.utility))
            Task {
                defer { conn.cancel() }
                do {
                    let header = try await conn.readHeader()
                    if let exitTag {
                        // Leave the connection open. Reusing it after changing
                        // the selector must never return this route's identity.
                        var request = header
                        if request.hasPrefix("CONNECT ") {
                            try await conn.write(Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
                            request = try await conn.readHeader()
                        }
                        while request.hasPrefix("GET ") {
                            let response = "HTTP/1.1 200 OK\r\nContent-Length: \(exitTag.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(exitTag)"
                            try await conn.write(Data(response.utf8))
                            request = try await conn.readHeader()
                        }
                        return
                    }
                    if header.hasPrefix("CONNECT ") {
                        try await conn.write(Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
                    } else if header.hasPrefix("HEAD ") || header.hasPrefix("GET ") {
                        try await replyToPing(conn)
                        return
                    } else { return }
                    while true {
                        let payload = try await conn.readBytes()
                        if payload.first == 0 {
                            try await conn.write(Data(repeating:0x2A,count:payload.count*3))
                        } else {
                            try await replyToPing(conn)
                            break
                        }
                    }
                } catch { return }
            }
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+35) { [weak conn] in conn?.cancel() }
        }
        listener.start(queue:.global(qos:.utility))
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+3) { states.continuation.finish() }
        for await port in states.stream {
            if let port, !Task.isCancelled { return HTTPFixture(listener:listener, port:port) }
        }
        listener.cancel()
        throw MeridianError.unavailable
    }

    private static func replyToPing(_ conn: NWConnection) async throws {
        try await Task.sleep(for:.milliseconds(12))
        try await conn.write(Data("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".utf8))
    }

    var profile: ProfileContent {
        ProfileContent(yaml:"""
        proxies:
          - { name: Fixture-A, type: http, server: 127.0.0.1, port: \(port) }
          - { name: Fixture-B, type: http, server: 127.0.0.1, port: \(port) }
        """)
    }

    func stop() { listener.cancel() }
    deinit { listener.cancel() }

    /// A bounded loopback-only transfer through Mihomo's actual mixed port.
    static func transfer(mixed: UInt16, destination: UInt16, rounds: Int) async throws {
        guard let port = NWEndpoint.Port(rawValue:mixed) else { throw MeridianError.unavailable }
        let conn = NWConnection(host:.ipv4(.loopback),port:port,using:.tcp)
        conn.start(queue:.global(qos:.utility))
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+25) { [weak conn] in conn?.cancel() }
        try await withTaskCancellationHandler {
            defer { conn.cancel() }
            let host = "127.0.0.1:\(destination)"
            try await conn.write(Data("CONNECT \(host) HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8))
            let response = try await conn.readHeader()
            guard response.hasPrefix("HTTP/1.1 200") else { throw MeridianError.invalidResponse }
            for i in 0..<min(max(rounds,1),72) {
                try Task.checkCancellation()
                let size = 4096 * (2 + (i / 4 * 3) % 7)
                try await conn.write(Data(repeating:0,count:size))
                var remaining = 3*size
                while remaining > 0 { remaining -= try await conn.readBytes().count }
                try await Task.sleep(for:.milliseconds(250))
            }
        } onCancel: { conn.cancel() }
    }
}

extension NWConnection {
    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
            send(content:data,completion:.contentProcessed { error in
                if let error { continuation.resume(throwing:error) }
                else { continuation.resume() }
            })
        }
    }
    func readBytes() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength:1, maximumLength:65536) { data,_,_,error in
                if let error { continuation.resume(throwing:error) }
                else if let data, !data.isEmpty { continuation.resume(returning:data) }
                else { continuation.resume(throwing:MeridianError.unavailable) }
            }
        }
    }
    func readHeader() async throws -> String {
        var data = Data()
        while data.count < 8192 {
            data.append(try await readBytes())
            if data.range(of:Data("\r\n\r\n".utf8)) != nil { return String(decoding:data, as:UTF8.self) }
        }
        throw MeridianError.invalidResponse
    }
}
