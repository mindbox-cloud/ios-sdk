//
//  ShownInAppsDictionaryMigrationTests.swift
//  Mindbox
//
//  Created by Akylbek Utekeshev on 03.06.2025.
//  Copyright © 2025 Mindbox. All rights reserved.
//

import XCTest
@testable import Mindbox
@testable import MindboxLogger

final class ShownInAppsDictionaryMigrationTests: XCTestCase {

    private var shownInAppsDictionaryMigration: MigrationProtocol!
    private var migrationManager: MigrationManagerProtocol!
    private var persistenceStorageMock: PersistenceStorage!

    private var logStore: MBLogStore!

    private let shownInAppsDictionaryBeforeMigration: [String: Date] = [
        "36920d7e-3c42-4194-9a11-b0b5c550460c": Date(),
        "37bed734-aa34-4c10-918b-873f67505d46": Date()
    ]

    @available(*, deprecated, message: "Suppress `deprecated` shownInappsDictionary warning")
    override func setUp() {
        super.setUp()
        shownInAppsDictionaryMigration = ShownInAppsDictionaryMigration()

        logStore = MBLogStore.shared

        persistenceStorageMock = DI.injectOrFail(PersistenceStorage.self)
        persistenceStorageMock.deviceUUID = "00000000-0000-0000-0000-000000000000"
        persistenceStorageMock.installationDate = Date()
        persistenceStorageMock.shownDatesByInApp = nil
        persistenceStorageMock.shownInappsDictionary = shownInAppsDictionaryBeforeMigration
        persistenceStorageMock.versionCodeForMigration = 1

        let testMigrations: [MigrationProtocol] = [
            shownInAppsDictionaryMigration
        ]

        migrationManager = MigrationManager(
            persistenceStorage: persistenceStorageMock,
            migrations: testMigrations,
            sdkVersionCode: 1
        )
    }

    override func tearDown() {
        shownInAppsDictionaryMigration = nil
        logStore = nil
        migrationManager = nil
        persistenceStorageMock = nil
        super.tearDown()
    }
    
    // MARK: - Scenarios

    @available(*, deprecated, message: "Suppress `deprecated` shownInappsDictionary warning")
    func test_ShownInAppsDictionaryMigration_withIsNeededTrue_shouldPerformSuccessfully() throws {
        try logStore.deleteAll()

        migrationManager.migrate()

        XCTAssertNotNil(persistenceStorageMock.shownDatesByInApp)
        XCTAssertNil(persistenceStorageMock.shownInappsDictionary)
        XCTAssertEqual(shownInAppsDictionaryBeforeMigration.count, 
                      persistenceStorageMock.shownDatesByInApp?.count)

        guard let migratedDictionary = persistenceStorageMock.shownDatesByInApp else {
            XCTFail("Migrated dictionary should not be nil")
            return
        }

        for (id, date) in shownInAppsDictionaryBeforeMigration {
            XCTContext.runActivity(named: "Check shownInAppsId \(id) is in shownDatesByInApp") { _ in
                guard let dates = migratedDictionary[id] else {
                    XCTFail("The shownInAppsId \(id) should be in shownDatesByInApp")
                    return
                }
                XCTAssertEqual(dates.count, 1, "Each in-app should have exactly one show date")
                XCTAssertEqual(dates.first, date, "The show date should match the original date")
            }
        }

        let lastLog = try newestMigrationLog()
        let expectedLogMessage = "[Migrations] Migrations have been successful\n"
        XCTAssertEqual(lastLog?.message, expectedLogMessage)
    }

    @available(*, deprecated, message: "Suppress `deprecated` shownInappsDictionary warning")
    func test_ShownInAppsDictionaryMigration_withIsNeededFalse_shouldHaveBeenSkipped() throws {
        try logStore.deleteAll()

        let testMigrations: [MigrationProtocol] = [
            shownInAppsDictionaryMigration
        ]

        let shownDatesByInApp: [String: [Date]] = [
            "1": [Date()],
            "2": [Date()]
        ]

        persistenceStorageMock.shownDatesByInApp = shownDatesByInApp
        persistenceStorageMock.shownInappsDictionary = nil

        migrationManager = MigrationManager(persistenceStorage: persistenceStorageMock,
                                          migrations: testMigrations, 
                                          sdkVersionCode: 1)

        migrationManager.migrate()

        XCTAssertNotNil(persistenceStorageMock.shownDatesByInApp)
        XCTAssertNil(persistenceStorageMock.shownInappsDictionary)
        XCTAssertEqual(shownDatesByInApp, 
                      persistenceStorageMock.shownDatesByInApp)

        guard let migratedDictionary = persistenceStorageMock.shownDatesByInApp else {
            XCTFail("Migrated dictionary should not be nil")
            return
        }

        for (_, dates) in migratedDictionary {
            XCTAssertEqual(dates.count, 1, "Each in-app should have exactly one show date")
        }

        let lastLog = try newestMigrationLog()
        let expectedLogMessage = "[Migrations] Migrations have been skipped\n"
        XCTAssertEqual(lastLog?.message, expectedLogMessage)
    }

    func test_ShownInAppsDictionaryMigration_withDoubleCall_shouldBePerformedOnlyTheFirstTime() throws {
        try logStore.deleteAll()

        migrationManager.migrate()

        let firstLog = try newestMigrationLog()
        let firstExpectedMessage = "[Migrations] Migrations have been successful\n"
        XCTAssertEqual(firstLog?.message, firstExpectedMessage)

        migrationManager.migrate()

        let secondLog = try newestMigrationLog()
        let secondExpectedMessage = "[Migrations] Migrations have been skipped\n"
        XCTAssertEqual(secondLog?.message, secondExpectedMessage)
    }

    private func newestMigrationLog() throws -> LogMessage? {
        try logStore.fetchPeriod(.distantPast, .distantFuture).last { $0.message.hasPrefix("[Migrations]") }
    }
} 
