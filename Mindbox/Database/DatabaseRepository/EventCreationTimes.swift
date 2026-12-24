//
//  EventCreationTimes.swift
//  Mindbox
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation

struct EventCreationTimes {
    private var times: [String: DispatchTime] = [:]

    var transactionIds: [String] {
        Array(times.keys)
    }

    mutating func record(_ transactionId: String) {
        times[transactionId] = .now()
    }

    mutating func forget(_ transactionId: String) {
        times[transactionId] = nil
    }

    mutating func forgetEvents(createdBefore time: DispatchTime) {
        times = times.filter { $0.value >= time }
    }
}
