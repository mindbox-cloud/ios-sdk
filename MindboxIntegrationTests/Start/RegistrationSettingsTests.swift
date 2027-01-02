//
//  RegistrationSettingsTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Start {
    @MainActor
    @Suite("What the app sets for its registration")
    struct RegistrationSettingsTests {
        private let app: App

        init() async throws {
            app = try await App()
        }

        @Test("The ids of the app's previous service reach the server with the registration, and a wrong id is sent as an empty one", arguments: [
            ("F47AC10B-58CC-4372-A567-0E02B2C3D479", "F47AC10B-58CC-4372-A567-0E02B2C3D479"),
            ("not-a-uuid", "")
        ])
        func previousIdsAreSent(id: String, sent: String) async throws {
            app.launch(try MBConfiguration(endpoint: app.endpoint, domain: "api.example.com", previousInstallationId: id))
            let withInstallationId = try await app.server.operation("MobilePush.ApplicationInstalled")
            let anotherApp = try await App()
            anotherApp.launch(try MBConfiguration(endpoint: anotherApp.endpoint, domain: "api.example.com", previousDeviceUUID: id))
            let withDeviceUUID = try await anotherApp.server.operation("MobilePush.ApplicationInstalled")

            #expect(withInstallationId.previousIds == ["installationId": sent])
            #expect(withDeviceUUID.previousIds == ["installationId": "", "externalDeviceUUID": sent])
        }

        @Test("The customer of a new app is subscribed when the app asks for it")
        func customerIsSubscribed() async throws {
            app.launch(try MBConfiguration(endpoint: app.endpoint, domain: "api.example.com", subscribeCustomerIfCreated: true))

            #expect(try await app.server.operation("MobilePush.ApplicationInstalled").body["subscribe"] as? Bool == true)
        }

        @Test("An app that does not want a customer registers only the phone, and the customer comes when the app allows it")
        func customerComesLater() async throws {
            app.launch(try MBConfiguration(endpoint: app.endpoint, domain: "api.example.com", shouldCreateCustomer: false))
            let phone = try await app.server.operation("MobilePush.ApplicationInstalledWithoutCustomer")
            try await app.quit()
            try app.launch()
            let customer = try await app.server.operation("MobilePush.ApplicationInstalled")

            #expect(phone.body["ianaTimeZone"] == nil)
            #expect(customer.body["ianaTimeZone"] as? String == TimeZone.current.identifier)
            #expect(customer.deviceUUID == phone.deviceUUID)
        }

        @Test("An app that changes its endpoint and no longer wants a customer registers the phone there")
        func movedAppMayComeWithoutACustomer() async throws {
            try app.launch()
            let customer = try await app.server.operation("MobilePush.ApplicationInstalled")
            try await app.quit()
            app.launch(try MBConfiguration(endpoint: "\(app.endpoint)-moved", domain: "api.example.com", shouldCreateCustomer: false))
            let phone = try await app.server.operation("MobilePush.ApplicationInstalledWithoutCustomer")

            #expect(phone.endpoint == "\(app.endpoint)-moved")
            #expect(phone.deviceUUID == customer.deviceUUID)
        }
    }
}

private extension ServerRequest {
    var previousIds: [String: String] {
        body.filter { ["installationId", "externalDeviceUUID"].contains($0.key) }.compactMapValues { $0 as? String }
    }
}
