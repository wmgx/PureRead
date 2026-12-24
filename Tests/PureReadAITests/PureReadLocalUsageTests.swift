import Foundation
import XCTest
@testable import PureReadAI

final class PureReadLocalUsageTests: XCTestCase {
    func testEventsRoundTripAndAggregateByDay() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = PureReadLocalUsage(directory: directory)
        defer { try? store.clear() }
        let today = Date()
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
        for date in [today, today, yesterday] {
            try store.append(.init(event: .listeningStart, timestamp: date, bookHash: nil,
                                   chapter: 1, milliseconds: nil, result: nil, count: nil, answerID: nil))
        }
        let entries = try store.entries()
        XCTAssertEqual(entries.count, 3)
        let daily = PureReadUsageFeature.daily(entries, ledger: [])
        XCTAssertEqual(daily[PureReadLocalUsage.day(today)]?.first?.count, 2)
        XCTAssertEqual(daily[PureReadLocalUsage.day(yesterday)]?.first?.count, 1)
    }

    func testAverageUsesLocalDurationsAndRequiresUsage() throws {
        let now = Date()
        let events: [PureReadUsageEntry] = [
            .init(event: .question, timestamp: now, bookHash: nil, chapter: nil,
                  milliseconds: 300, result: nil, count: nil, answerID: nil),
            .init(event: .characterDuration, timestamp: now, bookHash: nil, chapter: nil,
                  milliseconds: 500, result: nil, count: nil, answerID: nil)
        ]
        let ledger = [PureReadAIUsageRecord(model: "test", taskKind: "问书", promptTokens: 0,
                                          completionTokens: 0, latencyMs: 900, succeeded: true)]
        let rows = PureReadUsageFeature.summarize(events, ledger: ledger)
        XCTAssertEqual(rows.first { $0.feature == .ask }?.averageMs, 300)
        XCTAssertNil(rows.first { $0.feature == .character }?.averageMs)
    }
}
