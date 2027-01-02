//
//  Answer.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Mindbox

struct Answer<Response> {
    let result: Result<Response, MindboxError>
    let isOnMainThread: Bool
}

@MainActor
func answer<Response>(
    to callInBackground: @escaping @Sendable (@escaping @Sendable (Result<Response, MindboxError>) -> Void) -> Void
) async throws -> Answer<Response> {
    try await callback("the answer to the operation") { done in
        Task.detached {
            callInBackground { result in done(Answer(result: result, isOnMainThread: Thread.isMainThread)) }
        }
    }
}
