//
//  NotificationPermissionTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import Mindbox

extension OneAtATime.Pushes {
    @MainActor
    @Suite("Permission for notifications")
    struct NotificationPermissionTests {
        enum Moment: CaseIterable {
            case returnToTheApp
            case nextLaunch
            case requestOfTheApp
        }

        @Test("An app installed without the permission is registered as one without notifications")
        func registrationTellsThatNotificationsAreOff() async throws {
            let app = try await App()
            app.allowsNotifications = false
            try app.launch()

            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")
            #expect(installation.body["isNotificationsEnabled"] as? Bool == false)
        }

        @Test("The server learns once that the user has turned notifications off, and then that they are on again", arguments: Moment.allCases)
        func serverLearnsWhatTheUserHasChosen(at moment: Moment) async throws {
            let app = try await App()
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")

            app.allowsNotifications = false
            try await reach(moment, in: app)
            _ = try await app.server.operation("MobilePush.ApplicationInfoUpdated")
            Mindbox.shared.refreshNotificationPermissionStatus()
            try await app.relaunch()
            app.allowsNotifications = true
            try await reach(moment, in: app)
            try await app.quit()

            let updates = app.server.operations("MobilePush.ApplicationInfoUpdated")
            #expect(updates.map { $0.body["isNotificationsEnabled"] as? Bool } == [false, true])
        }

        private func reach(_ moment: Moment, in app: App) async throws {
            switch moment {
            case .returnToTheApp: app.becomeActive()
            case .nextLaunch: try await app.relaunch()
            case .requestOfTheApp: Mindbox.shared.refreshNotificationPermissionStatus()
            }
        }
    }
}
