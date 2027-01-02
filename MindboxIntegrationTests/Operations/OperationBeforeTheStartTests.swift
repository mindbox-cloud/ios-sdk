//
//  OperationBeforeTheStartTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Operations before the start of the SDK")
    struct OperationBeforeTheStartTests {
        @Test("A call before the SDK is initialized is answered with an error")
        func callBeforeTheStartIsAnswered() async throws {
            _ = try await App()

            let answer = try await answer {
                Mindbox.shared.executeSyncOperation(operationSystemName: "Integration.TooEarly", json: "{}", completion: $0)
            }

            #expect(answer.isOnMainThread)
            guard case let .failure(error) = answer.result else {
                Issue.record("\(answer.result)")
                return
            }
            #expect(error.errorKey == "Invalid_Configuration")
        }
    }
}
