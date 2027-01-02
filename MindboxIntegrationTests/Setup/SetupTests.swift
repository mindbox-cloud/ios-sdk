//
//  SetupTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import Mindbox

extension OneAtATime {
    @MainActor
    @Suite("The setup of the integration tests")
    struct SetupTests {

        @Test("An SDK stopped by a relaunch sends nothing when the app becomes active")
        func stoppedSDKSendsNothing() async throws {
            let app = try await App()
            try app.launch()
            for _ in 0..<3 {
                try await app.relaunch()
            }

            app.server.holdAnswers(to: "Integration.Single")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Single", json: "{}")
            _ = try await app.server.operation("Integration.Single")
            app.becomeActive()
            app.server.releaseAnswers(to: "Integration.Single")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Last", json: "{}")
            _ = try await app.server.operation("Integration.Last")
            _ = try await app.server.operation("mobile-track-visit")

            #expect(app.server.operations("Integration.Single").count == 1)
            #expect(app.server.operations("mobile-track-visit").count == 1)
        }
    }
}
