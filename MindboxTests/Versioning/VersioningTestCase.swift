//
//  VersioningTest.swift
//  MindboxTests
//
//  Created by Maksim Kazachkov on 09.04.2021.
//  Copyright © 2021 Mindbox. All rights reserved.
//

@testable import Mindbox
import XCTest

// swiftlint:disable force_try

class VersioningTestCase: XCTestCase {
    private var queues: [DispatchQueue] = []

    var persistenceStorage: PersistenceStorage!
    var databaseRepository: DatabaseRepositoryProtocol!

    override func setUp() {
        super.setUp()

        persistenceStorage = DI.injectOrFail(PersistenceStorage.self)
        persistenceStorage.reset()

        databaseRepository = DI.injectOrFail(DatabaseRepositoryProtocol.self)
        try! databaseRepository.erase()

        Mindbox.shared.assembly()
        EmbeddedBlockAppPresence.shared.reset()
        let timer = DI.injectOrFail(TimerManager.self)
        timer.invalidate()

        queues = []
    }

    override func tearDown() {
        persistenceStorage = nil
        databaseRepository = nil
        queues.removeAll()
        super.tearDown()
    }

    func testInfoUpdateVersioningByAPNSToken() {
        initConfiguration()

        let infoUpdateLimit = 50

        makeMockAsyncCallWithDelay(limit: infoUpdateLimit) { _ in
            let deviceToken = APNSTokenGenerator().generate()
            Mindbox.shared.apnsTokenUpdate(deviceToken: deviceToken)
        }

        waitForControllerQueue()

        do {
            let events = try self.databaseRepository.query(fetchLimit: infoUpdateLimit)
            XCTAssertNotEqual(events.count, 0)
            XCTAssertEqual(events.count, infoUpdateLimit)

            events.forEach {
                XCTAssertTrue($0.type == .infoUpdated)
            }

            events
                .sorted { $0.enqueueTimeStamp < $1.enqueueTimeStamp }
                .compactMap { BodyDecoder<MobileApplicationInfoUpdated>(decodable: $0.body)?.body }
                .enumerated()
                .makeIterator()
                .forEach { offset, element in
                    XCTAssertEqual(offset + 1, element.version, "Element version mismatch at offset \(offset + 1)")
                }
        } catch {
            XCTFail(error.localizedDescription)
        }
    }

    @available(*, deprecated, message: "Suppress `deprecated` notificationsRequestAuthorization(granted:) warning")
    func testInfoUpdateVersioningByDeprecatedMethod() {
        setupCyclicStatusProvider()
        initConfiguration()

        let infoUpdateLimit = 50

        makeMockSequentialCall(limit: infoUpdateLimit) { _ in
            Mindbox.shared.notificationsRequestAuthorization(granted: true)
        }

        verifyVersioning(limit: infoUpdateLimit)
    }
    
    func testInfoUpdateVersioningByRefreshNotificationPermissionStatus() {
        setupCyclicStatusProvider()
        initConfiguration()

        let infoUpdateLimit = 50

        makeMockSequentialCall(limit: infoUpdateLimit) { _ in
            Mindbox.shared.refreshNotificationPermissionStatus()
        }

        verifyVersioning(limit: infoUpdateLimit)
    }
}

private extension VersioningTestCase {

    func initConfiguration() {
        let configuration = try! MBConfiguration(
            endpoint: "mpush-test-iOS-test",
            domain: "api.mindbox.ru",
            previousInstallationId: "",
            previousDeviceUUID: UUID().uuidString,
            subscribeCustomerIfCreated: true
        )
        Mindbox.shared.initialization(configuration: configuration)
        waitForControllerQueue()
        try! databaseRepository.erase()
    }

    func makeMockAsyncCallWithDelay(limit: Int, mockSDKCall: @escaping ((Int) -> Void)) {
        let dispatchGroup = DispatchGroup()

        for index in 1...limit {
            dispatchGroup.enter()
            DispatchQueue.global().async {
                mockSDKCall(index)
                dispatchGroup.leave()
            }
        }

        let result = dispatchGroup.wait(timeout: .now() + TimeInterval(limit / 2))
        XCTAssertEqual(result, .success, "Timeout while waiting for async calls")

        XCTAssertEqual(dispatchGroup.wait(timeout: .now()), .success, "Not all calls completed")
    }

    func makeMockSequentialCall(limit: Int, mockSDKCall: @escaping ((Int) -> Void)) {
        let serialQueue = DispatchQueue(label: "com.Mindbox.testInfoUpdateVersioning.serial")

        for index in 1...limit {
            serialQueue.sync {
                mockSDKCall(index)
            }
        }
    }

    func makeMockAsyncCall(limit: Int, mockSDKCall: @escaping ((Int) -> Void)) {
        (1 ... limit)
            .map { index in
                DispatchWorkItem {
                    mockSDKCall(index)
                }
            }
            .enumerated()
            .makeIterator()
            .forEach { index, workItem in
                let queue = DispatchQueue(label: "com.Mindbox.testInfoUpdateVersioning-\(index)", attributes: .concurrent)
                queues.append(queue)
                queue.async(execute: workItem)
            }
    }

    func waitForControllerQueue() {
        let handled = expectation(description: "Controller queue has handled the calls made so far")
        Mindbox.shared.coreController?.controllerQueue.async { handled.fulfill() }
        wait(for: [handled], timeout: 60)
    }

    func setupCyclicStatusProvider() {
        MBInject.container.register(
            UNAuthorizationStatusProviding.self,
            scope: .container
        ) {
            let seq: [UNAuthorizationStatus] = [.authorized, .denied]
            return CyclicUNAuthorizationStatusProvider(sequence: seq)
        }
    }
    
    func verifyVersioning(limit: Int, file: StaticString = #file, line: UInt = #line) {
        waitForControllerQueue()

        do {
            let events = try self.databaseRepository.query(fetchLimit: limit)
            XCTAssertNotEqual(events.count, 0, file: file, line: line)
            XCTAssertEqual(events.count, limit, file: file, line: line)

            events.forEach({
                XCTAssertTrue($0.type == .infoUpdated, file: file, line: line)
            })
            events
                .sorted { $0.enqueueTimeStamp < $1.enqueueTimeStamp }
                .compactMap { BodyDecoder<MobileApplicationInfoUpdated>(decodable: $0.body)?.body }
                .enumerated()
                .makeIterator()
                .forEach { offset, element in
                    XCTAssertEqual(offset + 1, element.version, "Element version mismatch at offset \(offset + 1)", file: file, line: line)
                }
        } catch {
            XCTFail(error.localizedDescription, file: file, line: line)
        }
    }
}
