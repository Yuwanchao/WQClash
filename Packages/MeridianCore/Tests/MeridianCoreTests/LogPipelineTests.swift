import Foundation
import Testing
@testable import MeridianCore

struct LogPipelineTests {
    @MainActor
    private final class MainActorBatchSink {
        var mutationCount = 0
        var totalDelivered = 0
        var logs: [LogItem] = []

        func ingest(_ batch: [LogItem], epoch: UInt64, expected: LogEpoch) {
            guard !batch.isEmpty, epoch == expected.current else { return }
            mutationCount += 1
            totalDelivered += batch.count
            LogRetention.append(batch, to: &logs)
        }
    }

    @Test func liveLogRedactsOnDecodeAndRetainsNoRawPayload() throws {
        let json = Data(#"""
        {
          "type": "warning",
          "payload": "connect https://example.invalid/path?v=SECRET 192.0.2.1 2001:db8:85a3::8a2e:370:7334 token:SECRET password=MYPASS"
        }
        """#.utf8)
        let item = try JSONDecoder().decode(LiveLog.self, from: json)
        #expect(item.type == "warning")
        #expect(item.normalizedLevel == "WARN")
        #expect(item.sanitized.contains("[链接]"))
        #expect(item.sanitized.contains("[IP]"))
        #expect(item.sanitized.contains("[凭据]"))
        #expect(!item.sanitized.contains("SECRET"))
        #expect(!item.sanitized.contains("MYPASS"))
        #expect(!item.sanitized.contains("192.0.2.1"))
        #expect(!item.sanitized.contains("2001:db8:85a3"))
        #expect(!item.sanitized.contains("example.invalid"))

        let mirror = Mirror(reflecting: item)
        for child in mirror.children {
            if let text = child.value as? String {
                #expect(!text.contains("SECRET"))
                #expect(!text.contains("MYPASS"))
                #expect(!text.contains("192.0.2.1"))
                #expect(!text.contains("example.invalid"))
            }
        }

        let info = LiveLog(type: "info", payload: "plain message")
        #expect(info.normalizedLevel == "info")
        #expect(info.sanitized == "plain message")
    }

    @Test func logRetentionBatchTrimmingAt800Items() {
        var logs: [LogItem] = []

        LogRetention.append([], to: &logs)
        #expect(logs.isEmpty)

        let initial = (0..<800).map { LogItem("INFO", "line-\($0)") }
        LogRetention.append(initial, to: &logs)
        #expect(logs.count == 800)
        #expect(logs.first?.text == "line-0")
        #expect(logs.last?.text == "line-799")

        let batch = (800..<832).map { LogItem("INFO", "line-\($0)") }
        LogRetention.append(batch, to: &logs)
        #expect(logs.count == 800)
        #expect(logs.first?.text == "line-32")
        #expect(logs.last?.text == "line-831")

        LogRetention.append([LogItem("WARN", "line-832")], to: &logs)
        #expect(logs.count == 800)
        #expect(logs.first?.text == "line-33")
        #expect(logs.last?.text == "line-832")

        let huge = (0..<1_000).map { LogItem("ERROR", "huge-\($0)") }
        LogRetention.append(huge, to: &logs)
        #expect(logs.count == 800)
        #expect(logs.first?.text == "huge-200")
        #expect(logs.last?.text == "huge-999")
    }

    @Test func liveLogBatcherReducesMainActorMutationsFor1000LineBurst() async throws {
        let epoch = LogEpoch()
        let sink = await MainActor.run { MainActorBatchSink() }

        let stream = AsyncThrowingStream<LiveLog, Error> { continuation in
            Task.detached {
                let decoder = JSONDecoder()
                do {
                    for i in 0..<1_000 {
                        let json = Data(#"{"type":"info","payload":"line \#(i) https://example.invalid/\#(i) 192.0.2.1 token:SECRET_\#(i)"}"#.utf8)
                        let log = try decoder.decode(LiveLog.self, from: json)
                        continuation.yield(log)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }

        try await LiveLogBatcher.consume(
            stream,
            epoch: epoch,
            maxBatchSize: 32,
            flushInterval: .milliseconds(100)
        ) { batch, batchEpoch in
            await MainActor.run {
                sink.ingest(batch, epoch: batchEpoch, expected: epoch)
            }
        }

        let (mutations, delivered, finalLogs) = await MainActor.run {
            (sink.mutationCount, sink.totalDelivered, sink.logs)
        }
        #expect(delivered == 1_000)
        #expect(mutations > 0 && mutations < 40)
        #expect(finalLogs.count == 800)
        #expect(finalLogs.first?.text.contains("line 200") == true)
        #expect(finalLogs.last?.text.contains("line 999") == true)
        #expect(finalLogs.allSatisfy { !$0.text.contains("SECRET") && !$0.text.contains("192.0.2.1") && !$0.text.contains("example.invalid") })
    }

    @Test func liveLogBatcherDropsQueuedEntriesCreatedBeforeClear() async throws {
        let epoch = LogEpoch()
        let sink = await MainActor.run { MainActorBatchSink() }

        let (stream, continuation) = AsyncThrowingStream<LiveLog, Error>.makeStream()
        let consumer = Task.detached {
            try await LiveLogBatcher.consume(
                stream,
                epoch: epoch,
                maxBatchSize: 32,
                flushInterval: .milliseconds(120)
            ) { batch, batchEpoch in
                await MainActor.run {
                    sink.ingest(batch, epoch: batchEpoch, expected: epoch)
                }
            }
        }

        for i in 0..<5 {
            continuation.yield(LiveLog(type: "info", payload: "stale-\(i)"))
        }
        try await Task.sleep(for: .milliseconds(20))
        epoch.advance()

        continuation.yield(LiveLog(type: "info", payload: "fresh-1"))
        continuation.yield(LiveLog(type: "info", payload: "fresh-2"))
        continuation.finish()
        try await consumer.value

        let texts = await MainActor.run { sink.logs.map(\.text) }
        #expect(texts == ["fresh-1", "fresh-2"])
    }

    @Test func logFilterMatchesBaselineSemantics() {
        let sample: [LogItem] = [
            LogItem("INFO", "TCP proxy connected"),
            LogItem("DNS", "Resolved example.com"),
            LogItem("WARN", "Stream interrupted"),
            LogItem("ERROR", "TLS handshake failed"),
            LogItem("INFO", "Fallback route active")
        ]

        func baseline(_ logs: [LogItem], selection: String, query: String) -> [LogItem] {
            logs.filter { item in
                let levelMatch = selection == "全部"
                    || item.level == selection.uppercased()
                    || (selection == "Info" && item.level == "DNS")
                guard levelMatch else { return false }
                return query.isEmpty
                    || item.text.localizedCaseInsensitiveContains(query)
                    || item.level.localizedCaseInsensitiveContains(query)
            }
        }

        for selection in ["全部", "Info", "Warn", "Error"] {
            for query in ["", "dns", "proxy", "TLS", "warn", "NONEXISTENT"] {
                #expect(LogFilter.filter(sample, selection: selection, query: query) == baseline(sample, selection: selection, query: query))
            }
        }
    }
}
