//
//  LogsOfEarlierLaunchesTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.LogRequests {
    @MainActor
    @Suite("Logs the earlier launches of the app left on the phone")
    struct LogsOfEarlierLaunchesTests {
        private let app: App

        init() async throws {
            app = try await App()
        }

        @Test("Support gets the lines of the period it asked for, in the order of time, after the line that names the SDK, the app and the phone")
        func supportGetsTheLinesOfThePeriod() async throws {
            try LogFolder.replace(with: [(name: "app-7-\(Int(Date.now.timeIntervalSince1970 * 1000)).jsonl", lines: [
                #"{"time":1790762300000,"launch":{"format":1,"id":"A","process":"app","sdk":"2.18.0","bundle":"com.example.app","app":"3.1 (45)","os":"18.2.0","model":"iPhone13,2"}}"#,
                #"{"time":1790762399999,"level":"debug","category":"General","message":"a moment before"}"#,
                #"{"time":1790762400000,"level":"info","category":"General","message":"at the start"}"#,
                #"{"time":1790762401250,"level":"error","category":"Network","message":"two\nlines and a \"quote\""}"#,
                #"{"time":1790762401200,"level":"debug","category":"Network","message":"written late"}"#,
                #"{"time":1790762405000,"level":"debug","category":"General","message":"torn by a cra"#,
                #"{"time":1790762410000,"level":"fault","category":"Database","message":"at the end"}"#,
                #"{"time":1790762410001,"level":"debug","category":"General","message":"a moment after"}"#
            ])])
            try app.launch()

            let answers = try await app.answers(to: [
                LogRequest(id: "1", from: "2026-09-30T10:00:00", to: "2026-09-30T10:00:10"),
                LogRequest(id: "2", from: "2026-09-01T00:00:00", to: "2026-09-02T00:00:00")
            ])

            #expect(answers.map(\.id) == ["1", "2"])
            #expect(answers.map(\.status) == ["OK", "No data found. The elder log has date: 2026-09-30T09:59:59Z"])
            #expect(answers.map(\.lines) == [
                [
                    "2026-09-30T09:58:20.000Z | launch | sdk 2.18.0, app 3.1 (45), iOS 18.2.0, iPhone13,2",
                    "2026-09-30T10:00:00.000Z | info | General | at the start",
                    "2026-09-30T10:00:01.200Z | debug | Network | written late",
                    "2026-09-30T10:00:01.250Z | error | Network | two\nlines and a \"quote\"",
                    "2026-09-30T10:00:10.000Z | fault | Database | at the end"
                ],
                []
            ])
        }

        @Test("A period too long for one answer comes from its start without gaps, in a size the server accepts, and the answer says it is cut")
        func tooLongPeriodIsCut() async throws {
            let day = try DayOfLogs(8, size: 1_300_000)
            try LogFolder.replace(with: [day.file])
            try app.launch()

            let answer = try #require(try await app.answers(to: [LogRequest(id: "1", from: "2026-09-08T00:00:00", to: "2026-09-08T23:59:59")]).first)

            #expect(answer.status == "The requested log size is too large")
            #expect(answer.lines == Array(day.exported.prefix(answer.lines.count)))
            #expect((700_000..<943_718).contains(answer.size))
        }

        @Test("The logs take about 10 MB of the phone: the oldest go first and the newest stay")
        func logsTakeTenMegabytes() async throws {
            let days = try (8...16).map { try DayOfLogs($0, size: 1_050_000) }
            try LogFolder.replace(with: days.map(\.file))
            try app.launch()
            app.server.answer("Integration.Catalog", with: #"{"status": "Success", "catalog": "\#(String(repeating: "sneakers ", count: 50_000))"}"#)

            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
            for _ in 0..<6 {
                _ = try await answer {
                    Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Catalog", json: "{}", completion: $0)
                }.result.get()
            }
            let answers = try await app.answers(to: [
                LogRequest(id: "1", from: "2026-09-08T00:00:00", to: "2026-09-08T00:00:02"),
                LogRequest(id: "2", from: "2026-09-16T00:00:00", to: "2026-09-16T00:00:02")
            ])

            #expect(answers.first?.status?.hasPrefix("No data found. The elder log has date: ") == true)
            #expect(answers.last?.status == "OK")
            #expect(answers.last?.lines == Array(try #require(days.last).exported.prefix(3)))
            #expect((9_000_000..<12_000_000).contains(try LogFolder.size()))
        }

        private struct DayOfLogs {
            let file: (name: String, lines: [String])
            let exported: [String]

            init(_ day: Int, size: Int) throws {
                let midnight = try Date("2026-09-\(String(format: "%02d", day))T00:00:00Z", strategy: .iso8601)
                let message = #"[Url]: https://api.example.com/v3/operations/async?operation=Order [Body]: {\"items\":[\#(String(repeating: #"{\"sku\":\"running sneakers 42\",\"price\":99.5},"#, count: 20))]}"#
                let count = size / (message.utf8.count + 70)
                file = (name: "app-\(day)-\(Int(midnight.timeIntervalSince1970) * 1000).jsonl", lines: (0..<count).map { second in
                    #"{"time":\#((Int(midnight.timeIntervalSince1970) + second) * 1000),"level":"debug","category":"Network","message":"\#(message)"}"#
                })
                exported = (0..<count).map { second in
                    let time = midnight.addingTimeInterval(TimeInterval(second)).formatted(.iso8601).replacing("Z", with: ".000Z")
                    return "\(time) | debug | Network | \(message.replacing(#"\""#, with: "\""))"
                }
            }
        }
    }
}
