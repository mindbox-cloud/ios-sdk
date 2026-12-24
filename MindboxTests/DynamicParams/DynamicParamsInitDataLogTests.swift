//
//  DynamicParamsInitDataLogTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 22.12.2026.
//  Copyright © 2026 Mindbox.
//

import Foundation
import Testing
import UIKit
@_spi(Internal) @testable import Mindbox
@testable import MindboxLogger

@MainActor
@Suite("The initDataUpdated log of a by-url web layer", .serialized)
struct DynamicParamsInitDataLogTests {

    init() {
        TestConfiguration.configure()
    }

    private func sendInitDataUpdated(lengthOnly: Bool, marker: String) async throws -> [String] {
        let loggerStore = MBLoggerCoreDataManager.shared
        let startedAt = Date()
        let facade = MindboxWebViewFacade(params: nil,
                                          operation: nil,
                                          userAgent: "qa",
                                          inAppId: "by-url-log",
                                          prewarmService: nil,
                                          log: { _ in },
                                          logError: { _ in })
        facade.logsParamsLengthOnly = lengthOnly

        facade.sendInitDataUpdated(params: ["marker": .string(marker)])

        var lines: [String] = []
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 50_000_000)
            loggerStore.debugWriteBufferToCD()
            lines = try loggerStore.fetchPeriod(startedAt, Date().addingTimeInterval(5))
                .map(\.message)
                .filter { $0.contains("Bridge -> JS: sending request") && $0.contains("action=initDataUpdated") }
            if !lines.isEmpty { break }
        }
        withExtendedLifetime(facade) {}
        return lines
    }

    @Test("With the flag on, initDataUpdated is logged with the payload length and no payload")
    func lengthOnlyHidesThePayload() async throws {
        let marker = "marker-\(UUID().uuidString)"

        let lines = try await sendInitDataUpdated(lengthOnly: true, marker: marker)

        #expect(!lines.isEmpty)
        #expect(lines.contains { $0.contains("payload length=") })
        #expect(!lines.contains { $0.contains(marker) })
    }

    @Test("With the flag off, initDataUpdated is logged with its full payload")
    func defaultLogsTheFullPayload() async throws {
        let marker = "marker-\(UUID().uuidString)"

        let lines = try await sendInitDataUpdated(lengthOnly: false, marker: marker)

        let ours = lines.filter { $0.contains(marker) }
        #expect(!ours.isEmpty)
        #expect(!ours.contains { $0.contains("payload length=") })
    }
}
