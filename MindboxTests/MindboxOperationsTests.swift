//
//  MindboxOperationsTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 11.06.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import MindboxLogger
import UIKit
@testable import Mindbox

@Suite("Clicks and visits the app reports itself", .serialized)
struct MindboxOperationsTests {

    init() throws {
        DI.injectOrFail(PersistenceStorage.self).reset()
        try DI.injectOrFail(DatabaseRepositoryProtocol.self).erase()
        Mindbox.shared.assembly()
        EmbeddedBlockAppPresence.shared.reset()
    }

    // MARK: - Helpers

    private func waitForLogLines(startingWith prefix: String, since start: Date, count: Int) async throws -> [String] {
        try await pollUntil(
            value: {
                try MBLogStore.shared.fetchPeriod(start, .distantFuture)
                    .map { $0.message.trimmingCharacters(in: .newlines) }
                    .filter { $0.hasPrefix(prefix) }
            },
            condition: { $0.count >= count })
    }

    // MARK: - Caller in the log

    @Test("The click line names the app as the caller, the push and the button")
    func clickLineNamesAppPushAndButton() async throws {
        let start = Date()

        Mindbox.shared.pushClicked(uniqueKey: "clicked-push", buttonUniqueKey: "clicked-button")

        let lines = try await waitForLogLines(startingWith: "Track Click", since: start, count: 1)
        #expect(lines == ["Track Click, called from the app, uniqueKey: clicked-push, buttonUniqueKey: clicked-button"])
    }

    @MainActor
    @Test("The visit line tells MindboxAppDelegate from the app")
    func visitLineTellsDelegateFromApp() async throws {
        let start = Date()
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)

        _ = MindboxAppDelegate().application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
        Mindbox.shared.track(.universalLink(activity))

        let lines = try await waitForLogLines(startingWith: "Track Visit", since: start, count: 2)
        #expect(lines == [
            "Track Visit, called from Mindbox/MindboxAppDelegate.swift",
            "Track Visit, called from the app"
        ])
    }

    // MARK: - track() synchronicity

    @Test("track(.universalLink) applies its effects before returning (stays synchronous)")
    func trackAppliesEffectsSynchronously() {
        SessionTemporaryStorage.shared.lastTrackVisit = nil
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = URL(string: "https://test-site.s.mindbox.ru")

        Mindbox.shared.track(.universalLink(activity))

        #expect(SessionTemporaryStorage.shared.lastTrackVisit?.source == .link)
    }
}
