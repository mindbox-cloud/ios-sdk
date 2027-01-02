//
//  Features.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing

extension OneAtATime {
    @Suite("Advertising id", .tags(.trackingIds))
    enum AdvertisingIdentifier {}

    @Suite("Start of the app", .tags(.start))
    enum Start {}

    @Suite("Log requests", .tags(.logRequests))
    enum LogRequests {}

    @Suite("Operations", .tags(.customOperation))
    enum Operations {}

    @Suite("Pushes", .tags(.notifications))
    enum Pushes {}

    @Suite("Visits", .tags(.trackVisit))
    enum Visits {}
}
