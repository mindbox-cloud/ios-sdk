//
//  DeliveryPausesTests.swift
//  MindboxTests
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("When an operation is sent again", .tags(.customOperation))
struct DeliveryPausesTests {

    // MARK: - Pause the server asked for

    @Test("An operation the server asked to slow down waits 150 to 250 s, each next time twice as long, up to an hour, and from the first value once the server has taken or rejected it", arguments: [
        (0, .delivered, [150, 300, 600, 1200, 2400, 3600, 3600]),
        (1, .discarded, [250, 500, 1000, 2000, 3600, 3600, 3600])
    ] as [(Double, DeliveryResult, [TimeInterval])])
    func pauseGrowsUntilTheServerAnswers(placeInRange: Double, answer: DeliveryResult, pauses: [TimeInterval]) {
        var now: TimeInterval = 1_000
        let manager = DeliveryPauseManager(now: { now }, random: { $0.lowerBound + ($0.upperBound - $0.lowerBound) * placeInRange })

        for pause in pauses {
            #expect(manager.register(.throttled, for: "order") == pause)
            #expect(manager.remainingPause(for: "order") == pause)
            #expect(manager.remainingPause(for: "cart") == nil)
            now += pause - 1
            #expect(manager.remainingPause(for: "order") == 1)
            now += 1
            #expect(manager.remainingPause(for: "order") == nil)
            for failure in [DeliveryResult.serverFailure, .noResponse, .retryLater] {
                #expect(manager.register(failure, for: "order") == nil)
            }
        }

        _ = manager.register(.throttled, for: "order")
        #expect(manager.register(answer, for: "order") == nil)
        #expect(manager.remainingPause(for: "order") == nil)
        #expect(manager.register(.throttled, for: "order") == pauses.first)
    }

    @Test("A new installation forgets every pause")
    func resetForgetsEveryPause() {
        let manager = DeliveryPauseManager(now: { 0 }, random: \.lowerBound)
        for operation in ["order", "order", "cart"] {
            _ = manager.register(.throttled, for: operation)
        }

        manager.reset()

        #expect(manager.remainingPause(for: "order") == nil)
        #expect(manager.remainingPause(for: "cart") == nil)
        #expect(manager.register(.throttled, for: "order") == 150)
    }

    // MARK: - Delay before the next round

    enum Step: Sendable {
        case first(DeliveryResult, String)
        case again(DeliveryResult, String)
        case pausedBeforeFirst(String)
        case pausedAfterRetry(String)
        case removed(Set<String>)
        case reset
        case now
        case endOfRound
    }

    struct Story: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let steps: [Step]
        let delays: [TimeInterval]

        init(_ name: String, _ steps: [Step], _ delays: [TimeInterval]) {
            testDescription = name
            self.steps = steps
            self.delays = delays
        }
    }

    private static let threeRoundsDown = ["a", "b"].threeRounds
    private static let afterThreeRounds: [TimeInterval] = [120, 240, 480]

    private static let singleStories: [Story] = [
        Story("a server that stays down is asked twice as rarely each round, at least once an hour",
              Array(repeating: [.again(.serverFailure, "a"), .endOfRound], count: 7).flatMap { $0 },
              [120, 240, 480, 960, 1920, 3600, 3600]),
        Story("the first attempt says nothing of the server",
              [.first(.serverFailure, "a"), .endOfRound],
              [60]),
        Story("many failures of one round count once",
              [.again(.serverFailure, "a"), .again(.serverFailure, "b"), .again(.serverFailure, "c"), .now, .endOfRound, .endOfRound],
              [60, 120, 120]),
        Story("the same operation failed twice: the round is over though nobody said so",
              [.again(.serverFailure, "a"), .again(.serverFailure, "b"), .again(.serverFailure, "a"), .now, .again(.serverFailure, "b"), .now, .endOfRound, .endOfRound],
              [120, 120, 240, 240]),
        Story("the operation recovered within the round",
              [.again(.serverFailure, "a"), .again(.delivered, "a"), .endOfRound],
              [60]),
        Story("one of two recovered within the round",
              [.again(.serverFailure, "a"), .again(.serverFailure, "b"), .again(.delivered, "a"), .endOfRound],
              [120]),
        Story("the last failed operation is held by a pause",
              [.again(.serverFailure, "a"), .endOfRound, .pausedAfterRetry("a"), .now],
              [120, 60]),
        Story("one of the failed operations is no longer stored, then the other",
              threeRoundsDown + [.removed(["a", "unknown"]), .now, .endOfRound, .removed(["b"]), .now],
              afterThreeRounds + [480, 480, 60]),
        Story("no connection says nothing of the server",
              threeRoundsDown + [.again(.noResponse, "a"), .again(.noResponse, "b"), .now, .endOfRound],
              afterThreeRounds + [480, 480]),
        Story("a new installation begins anew",
              threeRoundsDown + [.again(.serverFailure, "a"), .reset, .now, .endOfRound, .again(.serverFailure, "c"), .endOfRound, .again(.delivered, "c"), .now],
              afterThreeRounds + [60, 60, 120, 60]),
        Story("an operation held by a pause before its first attempt has not been tried yet",
              [.pausedBeforeFirst("a"), .again(.serverFailure, "a"), .endOfRound, .again(.serverFailure, "a"), .endOfRound],
              [60, 120]),
        Story("an operation held by a pause after an attempt has been tried",
              [.pausedAfterRetry("a"), .again(.serverFailure, "a"), .endOfRound],
              [120])
    ]

    private static let answersThatKeepTheFirstDelay: [Story] = [DeliveryResult.throttled, .noResponse, .retryLater].map { answer in
        Story("\(answer) does not make the delay longer",
              [.again(answer, "a"), .endOfRound, .again(answer, "a"), .endOfRound],
              [60, 60])
    }

    private static let answersToOthers: [Story] = [DeliveryResult.delivered, .discarded, .throttled, .retryLater, .noResponse].map { answer in
        Story("\(answer) of another operation does not shorten the delay",
              threeRoundsDown + [.again(answer, "c"), .pausedBeforeFirst("d"), .now, .endOfRound],
              afterThreeRounds + [480, 480])
    }

    private static let answersThatEndTheFailure: [Story] = [DeliveryResult.delivered, .discarded, .throttled, .retryLater].map { answer in
        Story("the delay is the first one again only when the last failed operation gets \(answer)",
              threeRoundsDown + [.again(answer, "a"), .now, .again(answer, "b"), .now, .endOfRound],
              afterThreeRounds + [480, 60, 60])
    }

    private static let endsWithinTheRound: [Story] = [
        Step.again(.delivered, "a"), .again(.discarded, "a"), .again(.throttled, "a"), .again(.retryLater, "a"), .pausedAfterRetry("a")
    ].map { step in
        Story("\(step) ends the failure of the round, though a new operation has failed",
              [.again(.serverFailure, "a"), .first(.serverFailure, "new"), step, .endOfRound, .again(.serverFailure, "new"), .endOfRound],
              [60, 120])
    }

    @Test("The delay before the next round follows what the server answers", arguments: singleStories + answersThatKeepTheFirstDelay + answersToOthers + answersThatEndTheFailure + endsWithinTheRound)
    func delayFollowsTheServer(story: Story) {
        let manager = DeliveryRetryDelayManager(random: { _ in 1 })
        var delays: [TimeInterval] = []

        for step in story.steps {
            switch step {
            case let .first(result, id): manager.register(result, transactionId: id, isRetry: false)
            case let .again(result, id): manager.register(result, transactionId: id, isRetry: true)
            case let .pausedBeforeFirst(id): manager.registerPostponed(transactionId: id, isRetry: false)
            case let .pausedAfterRetry(id): manager.registerPostponed(transactionId: id, isRetry: true)
            case let .removed(ids): manager.forget(transactionIds: ids)
            case .reset: manager.reset()
            case .now: delays.append(manager.current)
            case .endOfRound: delays.append(manager.completeRound())
            }
        }

        #expect(delays == story.delays)
    }

    @Test("Phones do not come back all at once: each step of the delay is up to a quarter shorter or longer, and stays so until the next step")
    func delayIsSpread() {
        var ranges: [ClosedRange<Double>] = []
        var factors = [0.75, 1.25, 1.0, 0.8]
        let manager = DeliveryRetryDelayManager(firstDelay: 60, maxDelay: 120, random: { range in
            ranges.append(range)
            return factors.removeFirst()
        })
        func fail() -> TimeInterval {
            manager.register(.serverFailure, transactionId: "a", isRetry: true)
            return manager.completeRound()
        }

        let firstStep = [manager.current, manager.completeRound()]
        let longestStep = [fail(), fail()]
        manager.register(.delivered, transactionId: "a", isRetry: true)
        let backAtFirst = manager.current
        manager.reset()
        let afterReset = manager.current
        let grownAgain = fail()

        #expect(firstStep == [45, 45])
        #expect(longestStep == [150, 150])
        #expect([backAtFirst, afterReset] == [60, 60])
        #expect(grownAgain == 96)
        #expect(ranges == Array(repeating: 0.75...1.25, count: 4))
    }
}

private extension [String] {
    var threeRounds: [DeliveryPausesTests.Step] {
        (0..<3).flatMap { _ in map { .again(.serverFailure, $0) } + [.endOfRound] }
    }
}
