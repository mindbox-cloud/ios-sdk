//
//  MBPersistenceStorageDateTests.swift
//  MindboxTests
//
//  Created by Mindbox on 08.06.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Testing
import Foundation
import MindboxLogger
@testable import Mindbox

// MARK: - Real MBPersistenceStorage: installed state + date round-trips

@Suite(.serialized)
struct MBPersistenceStorageDateTests {

    private let storage: PersistenceStorage

    init() {
        storage = DI.injectOrFail(PersistenceStorage.self)
        storage.reset()
    }

    // MARK: - isInstalled

    @Test("isInstalled is false when no installation-date string is stored")
    func isInstalledFalseWithoutString() {
        #expect(storage.installationDate == nil)
        #expect(storage.isInstalled == false, "isInstalled must be false when nothing is persisted.")
    }

    @Test("isInstalled becomes true once an installationDate is stored, false again after clearing")
    func isInstalledTracksStringPresence() {
        storage.installationDate = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(storage.isInstalled, "isInstalled must be true once an installationDate is persisted.")

        storage.installationDate = nil
        #expect(storage.isInstalled == false, "isInstalled must be false after the installationDate is cleared.")
    }

    // MARK: - Round-trip for all six UTC-backed date properties

    @Test("All six UTC date properties round-trip setter → getter at second precision")
    func allDatesRoundTrip() {
        let cases: [(name: String, set: (Date?) -> Void, get: () -> Date?)] = [
            ("installationDate",
             { storage.installationDate = $0 }, { storage.installationDate }),
            ("firstInitializationDateTime",
             { storage.firstInitializationDateTime = $0 }, { storage.firstInitializationDateTime }),
            ("apnsTokenSaveDate",
             { storage.apnsTokenSaveDate = $0 }, { storage.apnsTokenSaveDate }),
            ("lastInfoUpdateDate",
             { storage.lastInfoUpdateDate = $0 }, { storage.lastInfoUpdateDate }),
            ("deprecatedEventsRemoveDate",
             { storage.deprecatedEventsRemoveDate = $0 }, { storage.deprecatedEventsRemoveDate }),
            ("configDownloadDate",
             { storage.configDownloadDate = $0 }, { storage.configDownloadDate }),
        ]

        let expectedEpoch = 1_700_000_000

        for testCase in cases {
            testCase.set(Date(timeIntervalSince1970: TimeInterval(expectedEpoch)))
            let readBack = testCase.get()

            let epoch = readBack.map { Int($0.timeIntervalSince1970) }
            #expect(
                epoch == expectedEpoch,
                "\(testCase.name) must round-trip through storage. Expected \(expectedEpoch), got \(String(describing: epoch))."
            )

            testCase.set(nil)
            #expect(
                testCase.get() == nil,
                "\(testCase.name) must be nil after being cleared."
            )
        }
    }

    private func sizeWarnings(defaults: UserDefaults, suiteName: String?, notifications: Int) throws -> [LogMessage] {
        let notificationCenter = NotificationCenter()
        let sizeLogQueue = DispatchQueue(label: "MBPersistenceStorageDateTests.sizeLog")
        let start = Date()
        let storage = MBPersistenceStorage(
            defaults: defaults,
            suiteName: suiteName,
            notificationCenter: notificationCenter,
            sizeLogQueue: sizeLogQueue
        )

        return try withExtendedLifetime(storage) {
            for _ in 0..<notifications {
                notificationCenter.post(name: UserDefaults.sizeLimitExceededNotification, object: nil)
            }
            sizeLogQueue.sync {}

            return try MBLogStore.shared.fetchPeriod(start, .distantFuture)
                .filter { $0.message.contains("nears its 4 MB limit") }
        }
    }

    @Test("A UserDefaults size warning, which iOS posts without an object on every write, is logged once per launch")
    func sizeLimitWarningLoggedOnce() throws {
        let warnings = try sizeWarnings(defaults: MBPersistenceStorage.defaults, suiteName: nil, notifications: 2)

        #expect(warnings.map(\.level) == [.error])
    }

    @Test("The size warning tells apart the app's bytes, the SDK's own, the journal of old versions included, and in-app page data")
    func sizeLimitWarningTellsWhoFillsTheStore() throws {
        let pageDataName = "cloud.Mindbox.webview.localState"
        let pageData = try #require(UserDefaults(suiteName: pageDataName))
        let suiteName = "MBPersistenceStorageDateTests.sizeLog"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let originalDefaults = MBPersistenceStorage.defaults
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            pageData.removePersistentDomain(forName: pageDataName)
            MBPersistenceStorage.defaults = originalDefaults
        }
        defaults.removePersistentDomain(forName: suiteName)
        pageData.removePersistentDomain(forName: pageDataName)
        defaults.set(7, forKey: "MBPersistenceStorage-userVisitCount")
        defaults.set(Data(count: 20), forKey: "backgroundExecution")
        defaults.set(String(repeating: "x", count: 1000), forKey: "notifications")
        pageData.set("seen", forKey: "mb_custom.note")

        let warning = try #require(try sizeWarnings(defaults: defaults, suiteName: suiteName, notifications: 1).first)

        #expect(warning.message.contains(
            "The SDK store takes 1164 bytes, SDK keys take 135 of them. The separate store for in-app page data takes 66 bytes."
        ))
    }
}
