//
//  TrackVisitManagerTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 3/20/26.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@testable import Mindbox

@Suite("Visits no opening of the app shows", .tags(.trackVisit))
struct TrackVisitManagerTests {
    private static let link = "https://shop.example.com/sale"

    private let database = SpyDatabaseRepository()
    private let session = SpyInappSessionManager()
    private let visits: TrackVisitManager

    init() {
        visits = TrackVisitManager(databaseRepository: database, inappSessionManager: session)
        SessionTemporaryStorage.shared.erase()
        SessionTemporaryStorage.shared.lastTrackVisit = nil
    }

    @Test("A visit counted by time has no source and does not replace the visit of the opening")
    func visitByTimeChangesNothingAround() throws {
        try visits.trackForeground()
        try visits.trackDirect()
        try visits.track(.universalLink(opening()))
        try visits.trackForeground()
        try visits.trackDirect()

        #expect(try database.sources() == [nil, .direct, .link, nil])
    }

    @Test("The last opening is kept for pages, and a visit counted by time does not replace it")
    func lastOpeningIsKeptForPages() throws {
        try visits.trackDirect()
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.source == .direct)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.requestUrl == nil)

        try visits.track(.universalLink(opening()))
        try visits.trackForeground()
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.source == .link)
        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.requestUrl == Self.link)
    }

    @Test("Each opening checks whether the session of in-apps is over, also when its visit is not sent again or cannot be written")
    func eachOpeningChecksTheSession() throws {
        try visits.track(.universalLink(opening()))
        try visits.trackDirect()
        #expect(session.checks == 2)

        database.failsToCreate = true
        #expect(throws: SpyDatabaseRepository.WriteFailed.self) { try visits.trackDirect() }
        #expect(session.checks == 3)
    }

    private func opening() -> NSUserActivity {
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = URL(string: Self.link)
        return activity
    }
}

private final class SpyDatabaseRepository: DatabaseRepositoryProtocol {
    struct WriteFailed: Error {}

    var failsToCreate = false
    private var created: [Event] = []

    var limit: Int { 100 }
    var lifeLimitDate: Date? { nil }
    var deprecatedLimit: Int { 0 }
    var onObjectsDidChange: (() -> Void)?

    func sources() throws -> [TrackVisitSource?] {
        try created.map { try JSONDecoder().decode(TrackVisit.self, from: Data($0.body.utf8)).source }
    }

    func create(event: Event) throws {
        guard !failsToCreate else { throw WriteFailed() }
        created.append(event)
    }

    func readEvent(by transactionId: String) throws -> Event? { nil }
    func update(event: Event) throws {}
    func delete(event: Event) throws {}
    func query(fetchLimit: Int, retryDeadline: TimeInterval) throws -> [Event] { [] }
    func removeDeprecatedEventsIfNeeded() throws {}
    func countDeprecatedEvents() throws -> Int { 0 }
    func erase() throws {}
    func countEvents() throws -> Int { 0 }
}

private final class SpyInappSessionManager: InappSessionManagerProtocol {
    private(set) var checks = 0

    func checkInappSession() { checks += 1 }
}
