//
//  TrackVisitManagerTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 3/20/26.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import UIKit
@testable import Mindbox

@Suite("TrackVisitManager", .tags(.trackVisit))
struct TrackVisitManagerTests {

    private func makeSUT() -> (sut: TrackVisitManager, dbSpy: SpyDatabaseRepository, sessionSpy: SpyInappSessionManager) {
        let dbSpy = SpyDatabaseRepository()
        let sessionSpy = SpyInappSessionManager()
        let sut = TrackVisitManager(databaseRepository: dbSpy, inappSessionManager: sessionSpy)
        SessionTemporaryStorage.shared.erase()
        SessionTemporaryStorage.shared.lastTrackVisit = nil
        return (sut, dbSpy, sessionSpy)
    }

    private func makeUserActivity(url: String = "https://test-site.s.mindbox.ru") -> NSUserActivity {
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = URL(string: url)
        return activity
    }

    private func decodeTrackVisit(from event: Event) throws -> TrackVisit {
        let data = try #require(event.body.data(using: .utf8))
        return try JSONDecoder().decode(TrackVisit.self, from: data)
    }

    // MARK: - trackDirect

    @Test("trackDirect sends direct event with source=direct and sets lastTrackVisit")
    func trackDirectSendsEvent() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 1)
        #expect(dbSpy.createdEvents[0].type == .trackVisit)
        let body = try decodeTrackVisit(from: dbSpy.createdEvents[0])
        #expect(body.source == .direct)
        #expect(body.requestUrl == nil)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.source == .direct)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.requestUrl == nil)
    }

    // MARK: - trackForeground

    @Test("trackForeground sends event with source=nil and does not modify lastTrackVisit")
    func trackForegroundDoesNotOverwriteLastTrackVisit() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        let savedTrackVisit = SessionTemporaryStorage.shared.lastTrackVisit

        try sut.trackForeground()

        #expect(dbSpy.createdEvents.count == 2)
        let foregroundBody = try decodeTrackVisit(from: dbSpy.createdEvents[1])
        #expect(foregroundBody.source == nil)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.source == savedTrackVisit?.source)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.requestUrl == savedTrackVisit?.requestUrl)
    }

    @Test("trackForeground does not affect skipNextDirectTrackVisit flag")
    func trackForegroundDoesNotAffectSkipFlag() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.trackForeground()
        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 2)
    }

    // MARK: - Universal link deduplication

    @Test("trackDirect is skipped after universal link")
    func trackDirectSkippedAfterUniversalLink() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 1)
        let body = try decodeTrackVisit(from: dbSpy.createdEvents[0])
        #expect(body.source == .link)
    }

    @Test("universal link event contains source=link and requestUrl")
    func universalLinkEventBody() throws {
        let (sut, dbSpy, _) = makeSUT()
        let url = "https://test-site.s.mindbox.ru/some/path"

        try sut.track(.universalLink(makeUserActivity(url: url)))

        let body = try decodeTrackVisit(from: dbSpy.createdEvents[0])
        #expect(body.source == .link)
        #expect(body.requestUrl?.absoluteString == url)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.source == .link)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.requestUrl == url)
    }

    // MARK: - Flag resets after skip

    @Test("skip flag resets after one skip — second trackDirect sends direct")
    func skipFlagResetsAfterSkip() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        try sut.trackDirect()
        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 2)
        let firstBody = try decodeTrackVisit(from: dbSpy.createdEvents[0])
        let secondBody = try decodeTrackVisit(from: dbSpy.createdEvents[1])
        #expect(firstBody.source == .link)
        #expect(secondBody.source == .direct)
    }

    // MARK: - Background drops an unused skip

    @Test("universal link opened in the active app does not skip the direct visit after background")
    func backgroundDropsUnusedSkip() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        sut.appDidEnterBackground()
        try sut.trackDirect()

        let sources = try dbSpy.createdEvents.map { try decodeTrackVisit(from: $0).source }
        #expect(sources == [.link, .direct])
    }

    @Test("universal link that opens the app from background still skips the direct visit")
    func openingFromBackgroundStillSkipsDirect() throws {
        let (sut, dbSpy, _) = makeSUT()

        sut.appDidEnterBackground()
        try sut.track(.universalLink(makeUserActivity()))
        try sut.trackDirect()

        let sources = try dbSpy.createdEvents.map { try decodeTrackVisit(from: $0).source }
        #expect(sources == [.link])
    }

    @Test("MBSessionManager drops the unused skip when the app enters background")
    func sessionManagerDropsUnusedSkipOnBackground() throws {
        let (sut, dbSpy, _) = makeSUT()
        let notificationCenter = NotificationCenter()
        let sessionManager = MBSessionManager(trackVisitManager: sut, notificationCenter: notificationCenter)

        try sut.track(.universalLink(makeUserActivity()))
        withExtendedLifetime(sessionManager) {
            notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }
        try sut.trackDirect()

        let sources = try dbSpy.createdEvents.map { try decodeTrackVisit(from: $0).source }
        #expect(sources == [.link, .direct])
    }

    // MARK: - Multiple universal links

    @Test("second universal link resets flag — only one direct is skipped")
    func multipleUniversalLinks() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        try sut.track(.universalLink(makeUserActivity(url: "https://test-site.g.mindbox.ru")))
        try sut.trackDirect()
        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 3)
        let sources = try dbSpy.createdEvents.map { try decodeTrackVisit(from: $0).source }
        #expect(sources == [.link, .link, .direct])
    }

    // MARK: - Keepalive does not break deduplication

    @Test("trackForeground between universal link and trackDirect does not consume skip flag")
    func keepaliveBetweenLinkAndDirect() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        try sut.trackForeground()
        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 2)
        let sources = try dbSpy.createdEvents.map { try decodeTrackVisit(from: $0).source }
        #expect(sources == [.link, nil])
    }

    // MARK: - checkInappSession on skip

    @Test("checkInappSession is called even when trackDirect is skipped")
    func checkInappSessionCalledOnSkip() throws {
        let (sut, dbSpy, sessionSpy) = makeSUT()

        try sut.track(.universalLink(makeUserActivity()))
        let countAfterLink = sessionSpy.checkInappSessionCallCount

        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 1)
        #expect(sessionSpy.checkInappSessionCallCount == countAfterLink + 1)
    }

    @Test("A visit whose write fails still runs the session check, and the failure still reaches the caller")
    func failedWriteStillChecksTheSession() {
        let (sut, dbSpy, sessionSpy) = makeSUT()
        dbSpy.failsToCreate = true

        #expect(throws: SpyDatabaseRepository.WriteFailed.self) {
            try sut.trackDirect()
        }
        #expect(sessionSpy.checkInappSessionCallCount == 1)
    }

    // MARK: - Normal foreground without push/link

    @Test("trackDirect sends event when no push or link preceded it")
    func trackDirectWithoutPrecedingPushOrLink() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.trackDirect()
        try sut.trackDirect()

        #expect(dbSpy.createdEvents.count == 2)
        let sources = try dbSpy.createdEvents.map { try decodeTrackVisit(from: $0).source }
        #expect(sources == [.direct, .direct])
    }

    // MARK: - handleLaunch with nil options

    @Test("track launch with nil options does not create event")
    func trackLaunchNilOptions() throws {
        let (sut, dbSpy, _) = makeSUT()

        try sut.track(.launch(nil))

        #expect(dbSpy.createdEvents.isEmpty)
    }
}

// MARK: - Test doubles

private final class SpyDatabaseRepository: DatabaseRepositoryProtocol {
    struct WriteFailed: Error {}

    var createdEvents: [Event] = []

    var failsToCreate = false

    var limit: Int { 100 }
    var lifeLimitDate: Date? { nil }
    var deprecatedLimit: Int { 0 }
    var onObjectsDidChange: (() -> Void)?

    func create(event: Event) throws {
        guard !failsToCreate else { throw WriteFailed() }

        createdEvents.append(event)
    }

    func readEvent(by transactionId: String) throws -> Event? { nil }
    func update(event: Event) throws {}
    func delete(event: Event) throws {}
    func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event] { [] }
    func removeDeprecatedEventsIfNeeded() throws {}
    func countDeprecatedEvents() throws -> Int { 0 }
    func erase(createdBefore time: DispatchTime, orOfTypes types: [Event.Operation]) throws {}
    func countEvents() throws -> Int { 0 }
}

private final class SpyInappSessionManager: InappSessionManagerProtocol {
    var checkInappSessionCallCount = 0

    func checkInappSession() {
        checkInappSessionCallCount += 1
    }
}
