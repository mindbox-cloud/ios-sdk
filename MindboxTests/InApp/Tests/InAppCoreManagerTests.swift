//
//  InAppCoreManagerTests.swift
//  MindboxTests
//
//  Created by Sergei Semko on 13.08.2026.
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation
import Testing
@_spi(Internal) @testable import Mindbox

@Suite("In-app core manager operation announcement", .tags(.embeddedBlocks))
struct InAppCoreManagerTests {

    private final class SchedulerStub: InappScheduleManagerProtocol {
        weak var delegate: InAppMessagesDelegate?

        private(set) var processingDurations: [TimeInterval] = []

        func scheduleInApp(_ inAppFormData: InAppFormData, processingDuration: TimeInterval) {
            processingDurations.append(processingDuration)
        }
        func showInAppNow(_ inAppFormData: InAppFormData,
                          processingDuration: TimeInterval,
                          proceedIf requesterIsActive: @escaping () -> Bool,
                          completion: @escaping (Result<Void, InappShowNowError>) -> Void) {}
    }

    private let queue = DispatchQueue(label: "test.core-manager.events")
    private let coreManager: InAppCoreManager

    init() {
        TestConfiguration.configure()
        SessionTemporaryStorage.shared.erase()

        coreManager = InAppCoreManager(configManager: InAppConfigurationManagerStub(),
                                       inappScheduler: SchedulerStub(),
                                       serialQueue: queue)
        coreManager.didPreparedConfiguration()
    }

    private final class AnnouncementSpy {
        private(set) var events: [ApplicationEvent] = []
        private var token: NSObjectProtocol?

        init() {
            token = NotificationCenter.default.addObserver(forName: .inAppOperationOccurred,
                                                           object: nil,
                                                           queue: nil) { [weak self] notification in
                guard let event = notification.object as? ApplicationEvent else { return }
                self?.events.append(event)
            }
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    @Test("A handled operation is announced with its event")
    func handledOperationIsAnnounced() {
        SessionTemporaryStorage.shared.observedCustomOperations.insert("block.refresh.operation")
        let spy = AnnouncementSpy()
        let event = ApplicationEvent(name: "block.refresh.operation", model: nil)

        coreManager.sendEvent(.applicationEvent(event))
        queue.sync {}

        #expect(spy.events.count == 1)
        #expect(spy.events.first === event)
    }

    @Test("An operation the config does not know is not announced")
    func unknownOperationIsNotAnnounced() {
        let spy = AnnouncementSpy()

        coreManager.sendEvent(.applicationEvent(ApplicationEvent(name: "operation.nobody.knows", model: nil)))
        queue.sync {}

        #expect(spy.events.isEmpty)
    }

    @Test("The start event is not announced")
    func startIsNotAnnounced() {
        let spy = AnnouncementSpy()

        coreManager.sendEvent(.start)
        queue.sync {}

        #expect(spy.events.isEmpty)
    }

    private static func formData(appReturnWait: TimeInterval) -> InAppFormData {
        let modal = ModalFormVariant(content: InappFormVariantContent(background: ContentBackground(layers: []), elements: nil))
        var formData = InAppFormData(inAppId: "in-app",
                                     isPriority: false,
                                     delayTime: nil,
                                     imagesDict: [:],
                                     firstImageValue: "",
                                     content: .modal(modal),
                                     frequency: .once(OnceFrequency(kind: .session)))
        formData.uncountedWait = appReturnWait
        return formData
    }

    @Test("The processing time of a trigger leaves out the wait for the app to return", arguments: [(0, 16.5), (15, 1.5)])
    func processingTimeLeavesOutTheAppReturnWait(appReturnWait: TimeInterval, expected: TimeInterval) {
        let configManager = InAppConfigurationManagerStub()
        configManager.holdsInapps = true
        let scheduler = SchedulerStub()
        var time: TimeInterval = 100
        let coreManager = InAppCoreManager(configManager: configManager, inappScheduler: scheduler, serialQueue: queue, now: { time })

        coreManager.sendEvent(.start)
        coreManager.didPreparedConfiguration()
        queue.sync {}
        time += 16.5
        configManager.heldInapps.removeFirst()(Self.formData(appReturnWait: appReturnWait))

        #expect(scheduler.processingDurations == [expected])
    }

    @Test("An answer that lands after the events were discarded does not start the queue before the new config")
    func lateAnswerDoesNotStartTheNewQueue() {
        let configManager = InAppConfigurationManagerStub()
        configManager.holdsInapps = true
        let coreManager = InAppCoreManager(configManager: configManager, inappScheduler: SchedulerStub(), serialQueue: queue)

        coreManager.sendEvent(.start)
        coreManager.didPreparedConfiguration()
        queue.sync {}
        #expect(configManager.heldInapps.count == 1)

        coreManager.discardEvents()
        coreManager.sendEvent(.start)
        queue.sync {}
        configManager.heldInapps.removeFirst()(nil)
        queue.sync {}
        #expect(configManager.heldInapps.isEmpty)

        coreManager.didPreparedConfiguration()
        queue.sync {}
        #expect(configManager.heldInapps.count == 1)
    }
}
