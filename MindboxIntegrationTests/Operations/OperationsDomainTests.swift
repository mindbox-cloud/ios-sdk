//
//  OperationsDomainTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Domain the app names for its operations")
    struct OperationsDomainTests {
        @Test("With a domain of its own for operations the app sends them there, and the installation too")
        func operationsGoToTheirDomain() async throws {
            let app = try await App()
            try app.launch(operationsDomain: "anonymizer.example.com/mindbox")
            let installation = try await app.server.operation("MobilePush.ApplicationInstalled")

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Async", json: "{}")
            Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Sync", json: "{}") { _ in }

            let requests = [
                installation,
                try await app.server.operation("Integration.Async"),
                try await app.server.operation("Integration.Sync")
            ]
            #expect(requests.compactMap { $0.url.absoluteString.split(separator: "?").first } == [
                "https://anonymizer.example.com/mindbox/v3/operations/async",
                "https://anonymizer.example.com/mindbox/v3/operations/async",
                "https://anonymizer.example.com/mindbox/v3/operations/sync"
            ])
        }
    }
}
