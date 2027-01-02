//
//  FrameworkTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
@_spi(Internal) import Mindbox

extension OneAtATime.Visits {
    @MainActor
    @Suite("Framework the app is built with")
    struct FrameworkTests {
        private nonisolated static let flutter = "flutter/3.47.8; mindbox-flutter/2.16.0"

        private let app: App

        init() async throws {
            app = try await App()
        }

        @Test("A visit names the framework the app is built with, and no other operation does", arguments: [
            (flutter, flutter),
            ("react-native/0.85.0\nX: y", "invalid"),
            ("   ", "native; xcode/<version>"),
            (nil, "native; xcode/<version>")
        ] as [(String?, String)])
        func visitNamesTheFramework(framework: String?, header: String) async throws {
            app.launch(try configuration(framework: framework))
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Order", json: "{}")
            let _: Void = try await callback("the answer to an operation") { done in
                Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Price", json: "{}") { @Sendable _ in done(()) }
            }
            app.becomeActive()
            try await app.quit()

            #expect(app.server.operations.count == 4)
            #expect(frameworks() == ["mobile-track-visit: \(header)"])
        }

        @Test("An app rebuilt without Flutter is native from its next launch")
        func frameworkIsForgotten() async throws {
            app.launch(try configuration(framework: Self.flutter))
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
            try await app.relaunch()
            app.becomeActive()
            try await app.quit()

            #expect(frameworks() == ["mobile-track-visit: native; xcode/<version>"])
        }

        private func configuration(framework: String?) throws -> MBConfiguration {
            var configuration = try MBConfiguration(endpoint: app.endpoint, domain: "api.example.com")
            configuration.integrationFramework = framework
            return configuration
        }

        private func frameworks() -> [String] {
            app.server.operations.compactMap { operation in
                operation.headers["Mindbox-Integration-Framework"].map { header in
                    "\(operation.name): \(header.replacing(/xcode\/\S+/, with: "xcode/<version>"))"
                }
            }
        }
    }
}
