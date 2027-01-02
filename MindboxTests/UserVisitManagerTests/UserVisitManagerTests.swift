//
//  UserVisitManagerTests.swift
//  Mindbox
//
//  Created by Egor Kitseliuk on 22.03.2024.
//  Copyright © 2024 Mindbox. All rights reserved.
//

import Testing
@testable import Mindbox

@Suite("Count of visits an in-app can ask for", .tags(.trackVisit))
struct UserVisitManagerTests {
    private let storage = MockPersistenceStorage()

    init() {
        SessionTemporaryStorage.shared.erase()
    }

    @Test("A session adds one visit however often the app is opened, and the first one after an update from a version without the count is the second", arguments: [
        (stored: 0, isInstalled: false, count: 1),
        (stored: 0, isInstalled: true, count: 2),
        (stored: 1, isInstalled: false, count: 2),
        (stored: 10, isInstalled: false, count: 11),
        (stored: 10, isInstalled: true, count: 11)
    ])
    func sessionAddsOneVisit(stored: Int, isInstalled: Bool, count: Int) {
        storage.userVisitCount = stored
        SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK = isInstalled
        defer { SessionTemporaryStorage.shared.isInstalledFromPersistenceStorageBeforeInitSDK = false }
        let visits = UserVisitManager(persistenceStorage: storage)

        visits.saveUserVisit()
        visits.saveUserVisit()

        #expect(storage.userVisitCount == count)

        SessionTemporaryStorage.shared.erase()
        visits.saveUserVisit()
        #expect(storage.userVisitCount == count + 1)
    }
}
