//
//  LoggerBackgroundTaskLeaseTests.swift
//  MindboxLoggerTests
//
//  Created by Victor Kudelin on 03.12.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import UIKit
import Testing
@testable import MindboxLogger

@Suite("LoggerBackgroundTaskLease")
struct LoggerBackgroundTaskLeaseTests {

    let tasks = FakeBackgroundTaskScheduler()

    @Test("A denied task yields no lease and ends nothing")
    func deniedTask() {
        tasks.grantsTasks.wrappedValue = false
        #expect(LoggerBackgroundTaskLease.begin(using: tasks) == nil)
        #expect(tasks.ended.isEmpty)
    }

    @Test("run executes the work under the task and ends it once")
    func runEndsOnce() throws {
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        var activeDuringWork = 0
        #expect(lease.run { activeDuringWork = tasks.activeCount })
        lease.finish()

        #expect(activeDuringWork == 1)
        #expect(tasks.ended.count == 1)
        #expect(tasks.isBalanced)
    }

    @Test("Expiration before the work starts ends the task immediately and cancels the work")
    func expirationWhilePending() throws {
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        tasks.expireActiveTasks()
        #expect(tasks.activeCount == 0)

        var ran = false
        #expect(lease.run { ran = true } == false)
        #expect(!ran)
        #expect(tasks.isBalanced)
    }

    @Test("Expiration while the work runs ends the task only after the work returns")
    func expirationWhileRunning() throws {
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        var activeAfterExpiration = -1
        lease.run {
            tasks.expireActiveTasks()
            activeAfterExpiration = tasks.activeCount
        }

        #expect(activeAfterExpiration == 1)
        #expect(tasks.activeCount == 0)
        #expect(tasks.isBalanced)
    }

    @Test("Expiration inside beginBackgroundTask is honored once the identifier is known")
    func expirationBeforeAttach() throws {
        tasks.expiresImmediately.wrappedValue = true
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        #expect(tasks.activeCount == 0)
        #expect(lease.run {} == false)
        #expect(tasks.isBalanced)
    }

    @Test("finish without work ends the task, and a later run does nothing")
    func finishWithoutWork() throws {
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        lease.finish()
        var ran = false
        #expect(lease.run { ran = true } == false)
        #expect(!ran)
        #expect(tasks.ended.count == 1)
    }

    @Test("A repeated run cannot release a task while its original work is running")
    func repeatedRunWhileRunning() throws {
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        var nestedWorkRan = false
        lease.run {
            #expect(!lease.run { nestedWorkRan = true })
            #expect(tasks.activeCount == 1)
        }
        #expect(!nestedWorkRan)
        #expect(tasks.isBalanced)
    }

    @Test("finish cannot release a task while its work is running")
    func finishWhileRunning() throws {
        let lease = try #require(LoggerBackgroundTaskLease.begin(using: tasks))
        lease.run {
            lease.finish()
            #expect(tasks.activeCount == 1)
        }
        #expect(tasks.isBalanced)
    }

    @Test("A lease dropped without finishing still ends its task")
    func deinitEndsTask() {
        _ = LoggerBackgroundTaskLease.begin(using: tasks)
        #expect(tasks.began.count == 1)
        #expect(tasks.isBalanced)
    }
}
