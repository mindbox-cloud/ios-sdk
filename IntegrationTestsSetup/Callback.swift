//
//  Callback.swift
//  IntegrationTestsSetup
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Synchronization

struct DidNotCome: Error, CustomStringConvertible {
    let description: String
}

@MainActor
func callback<Value>(
    _ what: @escaping @Sendable @autoclosure () -> String,
    from call: (@escaping @Sendable (Value) -> Void) throws -> Void
) async throws -> Value {
    let deadline = 30
    return try await withCheckedThrowingContinuation { continuation in
        let once = Once(continuation)
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(deadline)) {
            once.resume { .failure(DidNotCome(description: "Did not come in \(deadline) s: \(what())")) }
        }
        do {
            try call { value in
                once.resume { .success(value) }
            }
        } catch {
            once.resume { .failure(error) }
        }
    }
}

private final class Once<Value>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value, Error>?>

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = Mutex(continuation)
    }

    func resume(with result: () -> Result<Value, Error>) {
        let waiting = continuation.withLock { $0.take() }
        waiting?.resume(with: result())
    }
}
