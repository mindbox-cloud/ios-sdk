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
    }

    override func tearDown() {
        persistenceStorage = nil
        databaseRepository = nil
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

    func waitForControllerQueue() {
        let handled = expectation(description: "Controller queue has handled the calls made so far")
        Mindbox.shared.coreController?.controllerQueue.async { handled.fulfill() }
        wait(for: [handled], timeout: 30)
    }
}
