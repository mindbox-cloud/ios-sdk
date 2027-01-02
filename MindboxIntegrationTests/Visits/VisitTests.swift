//
//  VisitTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Visits {
    @MainActor
    @Suite("Visits of the app")
    struct VisitTests {
        enum Step: Sendable {
            case open
            case leave
            case link(String)
            case linkFromObjectiveC(String)
            case launchWithoutLink
        }

        private nonisolated static let sale = "https://shop.example.com/sale?size=42"
        private nonisolated static let cart = "https://shop.example.com/cart"

        private let app: App
        private let installation: ServerRequest

        init() async throws {
            app = try await App()
            try app.launch()
            installation = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("An opening of the app reaches the server as a visit of this phone, with its time zone")
        func openingIsAVisit() async throws {
            app.becomeActive()

            let visit = try await app.server.operation("mobile-track-visit")
            #expect(visit.method == "POST")
            #expect(visit.url.host == "api.example.com")
            #expect(visit.deviceUUID == installation.deviceUUID)
            #expect(visit.body["source"] as? String == "direct")
            #expect(visit.body["ianaTimeZone"] as? String == TimeZone.current.identifier)
            #expect(visit.body["sdkVersionNumeric"] is Int)
        }

        @Test("Each link is a visit, an opening of the app without a link is a direct one, and the app that becomes active again without having been left makes none", arguments: [
            ([.open], ["direct"]),
            ([.open, .open], ["direct"]),
            ([.open, .leave, .open], ["direct", "direct"]),
            ([.launchWithoutLink, .open], ["direct"]),
            ([.link(sale), .open], ["link \(sale)"]),
            ([.linkFromObjectiveC(sale), .open], ["link \(sale)"]),
            ([.link(sale), .open, .leave, .open], ["link \(sale)", "direct"]),
            ([.open, .leave, .link(sale), .open], ["direct", "link \(sale)"]),
            ([.open, .link(sale), .leave, .open], ["direct", "link \(sale)", "direct"]),
            ([.link(sale), .link(cart), .open, .leave, .open], ["link \(sale)", "link \(cart)", "direct"])
        ] as [([Step], [String])])
        func linksAndOpeningsAreVisits(steps: [Step], visits: [String]) async throws {
            for step in steps {
                try await make(step)
            }
            try await app.quit()

            #expect(app.server.operations("mobile-track-visit").map(Self.source) == visits)
        }

        private func make(_ step: Step) async throws {
            switch step {
            case .open:
                app.becomeActive()
                try await app.finishStart()
            case .leave:
                try await app.enterBackground()
            case let .link(address):
                Mindbox.shared.track(.universalLink(Self.opening(of: address)))
            case let .linkFromObjectiveC(address):
                let data = TrackVisitData()
                data.universalLink = Self.opening(of: address)
                Mindbox.shared.track(data: data)
            case .launchWithoutLink:
                Mindbox.shared.track(.launch(nil))
            }
        }

        private static func opening(of address: String) -> NSUserActivity {
            let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            activity.webpageURL = URL(string: address)
            return activity
        }

        private static func source(of visit: ServerRequest) -> String {
            [visit.body["source"], visit.body["requestUrl"]].compactMap { $0 as? String }.joined(separator: " ")
        }
    }
}
