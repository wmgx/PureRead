import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadSearch

final class PureReadSearchAdversarialTests: XCTestCase {
    func testZeroSourcesCompletesImmediatelyWithoutHanging() async {
        let scheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(maxConcurrency: 8, maxSlowSourceConcurrency: 2, interleaveByHost: true, perTaskTimeoutSeconds: 5)
        )

        let planned = await scheduler.planExecutionOrder([PureReadSearchTaskDescriptor](), descriptor: { $0 })
        XCTAssertTrue(planned.isEmpty)

        let started = Date()
        var outcomes: [PureReadScheduledOutcome<String>] = []
        let stream = scheduler.runStream(
            items: [PureReadSearchTaskDescriptor](),
            descriptor: { $0 },
            timeoutPayload: { $0.sourceID }
        ) { desc in
            (payload: desc.sourceID, resultCount: 0, succeeded: true)
        }
        for await outcome in stream {
            outcomes.append(outcome)
        }

        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
    }

    func testFiveHundredSourcesHostInterleavingAndConcurrencyCap() async {
        let scheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(maxConcurrency: 12, maxSlowSourceConcurrency: 3, interleaveByHost: true)
        )

        // 20 hosts x 25 sources grouped consecutively by host to maximize burst pressure
        var descriptors: [PureReadSearchTaskDescriptor] = []
        descriptors.reserveCapacity(500)
        for hostIdx in 0..<20 {
            for seq in 0..<25 {
                let globalIdx = hostIdx * 25 + seq
                descriptors.append(PureReadSearchTaskDescriptor(
                    sourceID: "src-\(hostIdx)-\(seq)",
                    host: "host-\(hostIdx).test",
                    isComplexOrSlow: (globalIdx % 5 == 0)
                ))
            }
        }

        let planned = await scheduler.planExecutionOrder(descriptors, descriptor: { $0 })
        XCTAssertEqual(planned.count, 500)
        // First wave of 20 items must span all 20 distinct hosts with no same-host clustering
        XCTAssertEqual(Set(planned.prefix(20).map(\.host)).count, 20)
        for i in 1..<planned.count {
            XCTAssertNotEqual(planned[i].host, planned[i - 1].host, "Adjacent items at index \(i) should not share host")
        }

        let activeTotal = LockedBox(0)
        let peakTotal = LockedBox(0)
        let activeSlow = LockedBox(0)
        let peakSlow = LockedBox(0)

        var receivedIDs: [String] = []
        receivedIDs.reserveCapacity(500)

        let stream = scheduler.runStream(items: descriptors, descriptor: { $0 }) { desc in
            let currentTotal = activeTotal.withLock { c -> Int in
                c += 1
                return c
            }
            peakTotal.withLock { $0 = max($0, currentTotal) }

            if desc.isComplexOrSlow {
                let currentSlow = activeSlow.withLock { c -> Int in
                    c += 1
                    return c
                }
                peakSlow.withLock { $0 = max($0, currentSlow) }
                try? await Task.sleep(nanoseconds: 3_000_000)
                activeSlow.withLock { $0 -= 1 }
            } else {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }

            activeTotal.withLock { $0 -= 1 }
            return (payload: desc.sourceID, resultCount: 1, succeeded: true)
        }

        for await outcome in stream {
            receivedIDs.append(outcome.sourceID)
        }

        XCTAssertEqual(receivedIDs.count, 500)
        XCTAssertEqual(Set(receivedIDs).count, 500)
        XCTAssertLessThanOrEqual(peakTotal.value, 12, "Total concurrency must never exceed maxConcurrency")
        XCTAssertGreaterThanOrEqual(peakTotal.value, 2, "Scheduler should execute items concurrently")
        XCTAssertLessThanOrEqual(peakSlow.value, 3, "Slow concurrency must never exceed maxSlowSourceConcurrency")
    }

    func testSlowSourcesStartConcurrentlyWithFastSourcesFromWaveZero() async {
        let scheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(maxConcurrency: 4, maxSlowSourceConcurrency: 2, interleaveByHost: false)
        )

        // 8 fast sources (60ms each) + 2 slow-flagged sources (10ms each).
        // With wave-0 parallel slow slots, both slow sources start immediately alongside 2 fast sources
        // BEFORE any fast source completes, instead of being starved until all 8 fast sources drain.
        let descriptors: [PureReadSearchTaskDescriptor] =
            (0..<8).map { PureReadSearchTaskDescriptor(sourceID: "fast-\($0)", host: "f\($0).test", isComplexOrSlow: false) }
            + (0..<2).map { PureReadSearchTaskDescriptor(sourceID: "slow-\($0)", host: "s\($0).test", isComplexOrSlow: true) }

        let completedFast = LockedBox(0)
        let slowStartedWithZeroFastDone = LockedBox(0)
        let activeFast = LockedBox(0)
        let peakFast = LockedBox(0)
        let activeSlow = LockedBox(0)
        let peakSlow = LockedBox(0)
        let activeTotal = LockedBox(0)
        let peakTotal = LockedBox(0)

        var finishedOrder: [String] = []
        let stream = scheduler.runStream(items: descriptors, descriptor: { $0 }) { desc in
            let curTotal = activeTotal.withLock { c -> Int in c += 1; return c }
            peakTotal.withLock { $0 = max($0, curTotal) }

            if desc.isComplexOrSlow {
                if completedFast.value == 0 {
                    slowStartedWithZeroFastDone.withLock { $0 += 1 }
                }
                let curSlow = activeSlow.withLock { c -> Int in c += 1; return c }
                peakSlow.withLock { $0 = max($0, curSlow) }
                try? await Task.sleep(nanoseconds: 10_000_000)
                activeSlow.withLock { $0 -= 1 }
            } else {
                let curFast = activeFast.withLock { c -> Int in c += 1; return c }
                peakFast.withLock { $0 = max($0, curFast) }
                try? await Task.sleep(nanoseconds: 60_000_000)
                activeFast.withLock { $0 -= 1 }
                completedFast.withLock { $0 += 1 }
            }

            activeTotal.withLock { $0 -= 1 }
            return (payload: desc.sourceID, resultCount: 1, succeeded: true)
        }

        for await outcome in stream {
            finishedOrder.append(outcome.sourceID)
        }

        XCTAssertEqual(finishedOrder.count, 10)
        XCTAssertEqual(slowStartedWithZeroFastDone.value, 2, "Both slow sources should start in wave 0 before any fast source finishes")
        XCTAssertEqual(Set(finishedOrder.prefix(2)), Set(["slow-0", "slow-1"]), "Wave-0 slow tasks should finish ahead of slower-sleeping fast tasks")
        XCTAssertLessThanOrEqual(peakSlow.value, 2)
        XCTAssertLessThanOrEqual(peakTotal.value, 4)
        XCTAssertGreaterThanOrEqual(peakFast.value, 3, "Once slow queue drains, fast sources should expand into reclaimed slots")
    }

    func testPerTaskTimeoutWatchdogCancelsHangingTaskPromptly() async {
        let store = PureReadTelemetryStore()
        let scheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(
                maxConcurrency: 4,
                maxSlowSourceConcurrency: 1,
                interleaveByHost: true,
                perTaskTimeoutSeconds: 0.15
            ),
            telemetryStore: store
        )

        let descriptors = [
            PureReadSearchTaskDescriptor(sourceID: "fast-ok", host: "ok.test", isComplexOrSlow: false),
            PureReadSearchTaskDescriptor(sourceID: "hang-30s", host: "hang.test", isComplexOrSlow: true)
        ]

        let hangingTaskCancelled = LockedBox(false)
        let started = Date()
        var outcomesByID: [String: PureReadScheduledOutcome<String>] = [:]

        let stream = scheduler.runStream(
            items: descriptors,
            descriptor: { $0 },
            timeoutPayload: { desc in "timeout:\(desc.sourceID)" }
        ) { desc in
            if desc.sourceID == "hang-30s" {
                do {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                    return (payload: "never", resultCount: 1, succeeded: true)
                } catch {
                    hangingTaskCancelled.withLock { $0 = true }
                    return (payload: "cancelled", resultCount: 0, succeeded: false)
                }
            } else {
                try? await Task.sleep(nanoseconds: 10_000_000)
                return (payload: "ok", resultCount: 4, succeeded: true)
            }
        }

        for await outcome in stream {
            outcomesByID[outcome.sourceID] = outcome
        }

        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 0.5, "Watchdog must cancel 30s hanging task in <0.5s, actual=\(elapsed)s")
        XCTAssertTrue(hangingTaskCancelled.value, "Hanging task should receive cancellation promptly")

        let ok = outcomesByID["fast-ok"]
        XCTAssertEqual(ok?.succeeded, true)
        XCTAssertEqual(ok?.payload, "ok")
        XCTAssertEqual(ok?.resultCount, 4)

        let timedOut = outcomesByID["hang-30s"]
        XCTAssertEqual(timedOut?.succeeded, false)
        XCTAssertEqual(timedOut?.payload, "timeout:hang-30s")
        XCTAssertEqual(timedOut?.resultCount, 0)

        let hangTelemetry = await store.telemetry(for: "hang-30s")
        XCTAssertEqual(hangTelemetry?.failureCount, 1)
        XCTAssertEqual(hangTelemetry?.consecutiveFailures, 1)
    }

    func testChronicZombieSourceDemotionPersistsAfterCooldownExpiry() async {
        let policy = PureReadDefaultSourceScoringPolicy(failureCooldownSeconds: 300)
        let t0 = Date()
        let afterCooldown = t0.addingTimeInterval(3_600) // 1 hour later, well past 300s cooldown

        func makeFailures(_ count: Int, id: String) -> PureReadSourceTelemetry {
            var t = PureReadSourceTelemetry(sourceID: id)
            for _ in 0..<count {
                t.record(succeeded: false, latencySeconds: 1.0, resultCount: 0, now: t0)
            }
            return t
        }

        let transientFail = makeFailures(2, id: "transient")
        let zombie5 = makeFailures(5, id: "zombie-5")
        let zombie10 = makeFailures(10, id: "zombie-10")
        let zombie15 = makeFailures(15, id: "zombie-15")
        var recovered = makeFailures(8, id: "recovered")
        recovered.record(succeeded: true, latencySeconds: 0.4, resultCount: 5, now: t0)

        let freshScore = policy.priorityScore(for: "fresh", telemetry: nil, isPreferred: false, now: afterCooldown)
        let transientScore = policy.priorityScore(for: "transient", telemetry: transientFail, isPreferred: false, now: afterCooldown)
        let zombie5Score = policy.priorityScore(for: "zombie-5", telemetry: zombie5, isPreferred: false, now: afterCooldown)
        let zombie10Score = policy.priorityScore(for: "zombie-10", telemetry: zombie10, isPreferred: false, now: afterCooldown)
        let zombie15Score = policy.priorityScore(for: "zombie-15", telemetry: zombie15, isPreferred: false, now: afterCooldown)
        let recoveredScore = policy.priorityScore(for: "recovered", telemetry: recovered, isPreferred: false, now: afterCooldown)

        XCTAssertGreaterThan(freshScore, transientScore)
        XCTAssertEqual(transientScore - zombie5Score, 75.0, accuracy: 0.001, "5 consecutive failures should incur 75.0 zombie penalty")
        XCTAssertEqual(transientScore - zombie10Score, 450.0, accuracy: 0.001, "10 consecutive failures should hit 450.0 zombie penalty cap")
        XCTAssertEqual(zombie15Score, zombie10Score, accuracy: 0.001, "Zombie penalty must cap at 450.0")
        XCTAssertGreaterThan(recoveredScore, zombie5Score, "Recovering with a success must clear consecutive failure zombie penalty")

        // Verify end-to-end ranking via PureReadTelemetryStore after cooldown expires
        let store = PureReadTelemetryStore()
        for _ in 0..<2 {
            await store.record(sourceID: "transient", succeeded: false, latencySeconds: 1.0, resultCount: 0, now: t0)
        }
        for _ in 0..<5 {
            await store.record(sourceID: "zombie-5", succeeded: false, latencySeconds: 1.0, resultCount: 0, now: t0)
        }
        for _ in 0..<10 {
            await store.record(sourceID: "zombie-10", succeeded: false, latencySeconds: 1.0, resultCount: 0, now: t0)
        }
        let ranked = await store.ranked(
            ["zombie-10", "zombie-5", "transient", "fresh"],
            id: { $0 },
            policy: policy,
            now: afterCooldown
        )
        XCTAssertEqual(ranked, ["fresh", "transient", "zombie-5", "zombie-10"])
    }

    func testCancellingStreamDoesNotPoisonTelemetryWithTimeouts() async {
        let store = PureReadTelemetryStore()
        let scheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(
                maxConcurrency: 8,
                maxSlowSourceConcurrency: 4,
                interleaveByHost: true,
                perTaskTimeoutSeconds: 2.0
            ),
            telemetryStore: store
        )

        let descriptors = (0..<20).map { idx in
            PureReadSearchTaskDescriptor(
                sourceID: "slow-cancel-\(idx)",
                host: "host-\(idx).test",
                isComplexOrSlow: idx % 4 == 0
            )
        }

        let startedCount = LockedBox(0)
        let consumer = Task {
            let stream = scheduler.runStream(
                items: descriptors,
                descriptor: { $0 },
                timeoutPayload: { "timeout:\($0.sourceID)" }
            ) { desc in
                startedCount.withLock { $0 += 1 }
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    return (payload: desc.sourceID, resultCount: 1, succeeded: true)
                } catch {
                    return (payload: "cancelled:\(desc.sourceID)", resultCount: 0, succeeded: false)
                }
            }
            for await _ in stream {
                // Consume until cancelled
            }
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        consumer.cancel()
        await consumer.value
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertGreaterThan(startedCount.value, 0, "Expected in-flight tasks to have started before cancellation")
        let allTelemetry = await store.allTelemetry()
        let totalFailures = allTelemetry.values.reduce(0) { $0 + $1.failureCount }
        XCTAssertEqual(totalFailures, 0, "Cancelling stream must not poison telemetry with failures: \(allTelemetry)")
        XCTAssertTrue(allTelemetry.isEmpty, "Cancelled in-flight sources should not record telemetry entries: \(allTelemetry)")
    }
}
