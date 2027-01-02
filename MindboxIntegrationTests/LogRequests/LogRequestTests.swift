//
//  LogRequestTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.LogRequests {
    @MainActor
    @Suite("Support asks a phone for its logs")
    struct LogRequestTests {
        private let app: App

        init() async throws {
            app = try await App()
            try LogFolder.replace()
            try app.launch()
        }

        @Test("The logs tell what the app has just sent and what the server has answered, and the next answer does not repeat the previous one")
        func logsTellWhatHasJustHappened() async throws {
            app.server.answer("Integration.Segment", with: #"{"status": "Success", "segment": "gold"}"#)
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
            _ = try await answer {
                Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.Segment", json: #"{"customer": "Anna"}"#, completion: $0)
            }.result.get()

            let first = try #require(try await app.answers(to: [LogRequest(id: "1")]).first)
            let second = try #require(try await app.answers(to: [LogRequest(id: "2")]).first)

            #expect([first.status, second.status] == ["OK", "OK"])
            for answer in [first, second] {
                #expect(answer.lines.first?.contains(" | launch | sdk \(Mindbox.shared.sdkVersion), app ") == true)
                #expect(answer.lines.contains { $0.contains("operation=Integration.Segment") && $0.contains(#"{"customer": "Anna"}"#) })
                #expect(answer.lines.contains { $0.contains(#"{"status": "Success", "segment": "gold"}"#) })
            }
            #expect(!second.lines.contains { $0.contains(#""content":["#) })
        }

        @Test("A phone answers only the requests for itself, each once, whatever launch it is")
        func phoneAnswersItsOwnRequestsOnce() async throws {
            let requests = [LogRequest(id: "1", phone: .another), LogRequest(id: "2"), LogRequest(id: "2")]

            _ = try await app.answers(to: requests, count: 1)
            _ = try await app.answers(to: requests + [LogRequest(id: "3")], count: 1)
            try await app.quit()

            #expect(app.server.operations("MobileSdk.Logs").map { LogAnswer($0).id } == ["2", "3"])
        }

        @Test("When the logs cannot be read or the request is broken, the answer says why, and the other requests are answered as usual")
        func answerSaysWhyThereAreNoLogs() async throws {
            var requests = [LogRequest(id: "1", from: "yesterday"), LogRequest(id: "2")]
            var answers = try await app.answers(to: requests)
            requests.append(LogRequest(id: "3"))
            answers += try await LogFolder.whileItCannotBeRead { [requests] in try await app.answers(to: requests, count: 1) }
            requests.append(LogRequest(id: "4"))
            answers += try await app.answers(to: requests, count: 1)
            try await app.quit()

            #expect(app.server.operations("MobileSdk.Logs").map { LogAnswer($0).id ?? "" }.sorted() == ["1", "2", "3", "4"])
            #expect(answers.map(\.status) == [
                #"Failed to read logs: malformed dates from: "yesterday", to: "2100-01-01T00:00:00""#,
                "OK",
                "Failed to read logs: list NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 13",
                "OK"
            ])
            #expect(answers.map(\.lines.isEmpty) == [true, false, true, false])
        }
    }
}
