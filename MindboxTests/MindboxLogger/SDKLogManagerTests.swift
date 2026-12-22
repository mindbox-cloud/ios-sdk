//
//  SDKLogManagerTests.swift
//  MindboxTests
//
//  Created by Akylbek Utekeshev on 16.02.2023.
//  Copyright © 2023 Mikhail Barilov. All rights reserved.
//

import XCTest
@testable import Mindbox
@_spi(Internal) @testable import MindboxLogger

final class SDKLogManagerTests: XCTestCase {

    private enum Stub {
        static let deviceUUID = "216E6225-3170-4089-A6F0-3D1ED8F64153"
        static let target = "334db432a8f72f64a89664682f7bc032"
        static let foreignTarget = "248eccb79da2bbca61c133c59e4a1516"
        static let emptyStringTarget = "d41d8cd98f00b204e9800998ecf8427e"
    }

    var eventRepositoryMock: EventRepositoryMock!
    var logsManager: SDKLogsManager!
    var persistenceStorageMock: PersistenceStorage!

    override func setUp() {
        super.setUp()
        persistenceStorageMock = DI.injectOrFail(PersistenceStorage.self)
        persistenceStorageMock.deviceUUID = Stub.deviceUUID
        eventRepositoryMock = DI.injectOrFail(EventRepositoryMock.self)
        logsManager = DI.injectOrFail(SDKLogsManagerProtocol.self) as? SDKLogsManager
    }

    override func tearDown() {
        eventRepositoryMock = nil
        persistenceStorageMock = nil
        logsManager = nil
        super.tearDown()
    }

    func testBody_withMatchingTarget_shouldSendLogs() {
        logsManager.sendLogs(logs: [makeLog(target: Stub.target)])

        XCTAssertEqual(eventRepositoryMock.requests.count, 1)
    }

    func testBody_withForeignTarget_shouldNotSendLogs() {
        logsManager.sendLogs(logs: [makeLog(target: Stub.foreignTarget)])

        XCTAssertNil(eventRepositoryMock.lastBody)
        XCTAssertEqual(eventRepositoryMock.requests.count, 0)
    }

    func testBody_withUppercasedTargetHex_shouldSendLogs() {
        logsManager.sendLogs(logs: [makeLog(target: Stub.target.uppercased())])

        XCTAssertEqual(eventRepositoryMock.requests.count, 1)
    }

    func testBody_withRepeatedRequestID_shouldReturnOneRequest() {
        let logs = [
            makeLog(requestId: "1", target: Stub.target),
            makeLog(requestId: "1", target: Stub.target)
        ]

        logsManager.sendLogs(logs: logs)

        XCTAssertEqual(eventRepositoryMock.requests.count, 1)
    }

    func testBody_withNilDeviceUUID_shouldNotSendLogs() {
        persistenceStorageMock.deviceUUID = nil
        let logs = [
            makeLog(requestId: "1", target: Stub.target),
            makeLog(requestId: "2", target: Stub.emptyStringTarget)
        ]

        logsManager.sendLogs(logs: logs)

        XCTAssertEqual(eventRepositoryMock.requests.count, 0)
    }

    func testBody_withEmptyDeviceUUID_shouldNotSendLogs() {
        persistenceStorageMock.deviceUUID = ""
        logsManager.sendLogs(logs: [makeLog(target: Stub.emptyStringTarget)])

        XCTAssertEqual(eventRepositoryMock.requests.count, 0)
    }

    func testBody_withEmptyTarget_shouldNotSendLogs() {
        logsManager.sendLogs(logs: [makeLog(target: "")])

        XCTAssertEqual(eventRepositoryMock.requests.count, 0)
    }

    func testBody_withMalformedDatesEntry_shouldSendTheReasonAndStillProcessSubsequentEntries() {
        let logs = [
            Monitoring.Logs(requestId: "1", target: Stub.target, from: "not-a-date", to: "not-a-date"),
            makeLog(requestId: "2", target: Stub.target)
        ]

        logsManager.sendLogs(logs: logs)

        XCTAssertEqual(eventRepositoryMock.requests.map(\.requestId), ["1", "2"], "The valid entry after the malformed one must still be sent")
        XCTAssertEqual(eventRepositoryMock.requests.first?.status, "Failed to read logs: malformed dates from: \"not-a-date\", to: \"not-a-date\"")
        XCTAssertEqual(persistenceStorageMock.handledlogRequestIds, ["1", "2"], "Both entries must be marked handled and persisted")
    }

    func testBody_whenTheLogsCannotBeRead_shouldSendTheReasonInsteadOfNoData() throws {
        let folder = LogFileDirectory.caches().url.path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }

        logsManager.sendLogs(logs: [makeLog(target: Stub.target)])

        XCTAssertEqual(eventRepositoryMock.requests.count, 1)
        let body = try XCTUnwrap(eventRepositoryMock.lastBody)
        let reason = "Failed to read logs: list NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 13"
        XCTAssertTrue(body.status.hasPrefix(reason), body.status)
        XCTAssertEqual(body.content, [])
        XCTAssertEqual(persistenceStorageMock.handledlogRequestIds, ["1"])
    }

    func testBody_whenNewLinesCannotBeWritten_shouldEndWithTheDropReportUnderTheSameStatus() {
        let export = LogExport(firstLogTime: nil, lastLogTime: nil, lines: [], isTruncated: false, dropReport: "dropped 2 lines")

        let body = logsManager.getBody(export, from: Date(), to: Date(), requestID: "1")

        XCTAssertEqual(body.status, "No data found")
        XCTAssertEqual(body.content, ["dropped 2 lines"])
    }

    func test_status_shouldReturnOk() throws {
        let dateFrom = Date().addingTimeInterval(-60)
        let dateTo = Date()

        let testLog = "OK Log"

        let status = logsManager.getStatus(LogExport(firstLogTime: nil, lastLogTime: nil, lines: [testLog], isTruncated: false), from: dateFrom, to: dateTo)
        XCTAssertEqual(status, SDKLogsStatus.ok)
    }

    func test_status_shouldReturnNoData() throws {
        let dateFrom = Date().addingTimeInterval(-60)
        let dateTo = Date()

        let status = logsManager.getStatus(LogExport(firstLogTime: nil, lastLogTime: nil, lines: [], isTruncated: false), from: dateFrom, to: dateTo)
        XCTAssertEqual(status, SDKLogsStatus.noData)
    }

    func test_firstLog_shouldReturnElderLog() throws {
        let dateFrom = Date().addingTimeInterval(-120)
        let dateTo = Date().addingTimeInterval(-60)

        let logDate = Date()
        let stringLogDate = logDate.toString(withFormat: .utc)

        let status = logsManager.getStatus(LogExport(firstLogTime: logDate, lastLogTime: nil, lines: [], isTruncated: false), from: dateFrom, to: dateTo)
        XCTAssertEqual(status, SDKLogsStatus.elderLog(date: stringLogDate))
    }

    func test_lastLog_shouldReturnLatestLog() throws {
        let dateFrom = Date()
        let dateTo = Date()

        let logDate = Date().addingTimeInterval(-300)
        let stringLogDate = logDate.toString(withFormat: .utc)

        let status = logsManager.getStatus(LogExport(firstLogTime: nil, lastLogTime: logDate, lines: [], isTruncated: false), from: dateFrom, to: dateTo)
        XCTAssertEqual(status, SDKLogsStatus.latestLog(date: stringLogDate))
    }

    func test_status_shouldReturnLargeSize() throws {
        let dateFrom = Date().addingTimeInterval(-60)
        let dateTo = Date()

        let status = logsManager.getStatus(LogExport(firstLogTime: nil, lastLogTime: nil, lines: ["HelloWorld"], isTruncated: true), from: dateFrom, to: dateTo)
        XCTAssertEqual(status, SDKLogsStatus.largeSize)
    }

    func test_status_whenNoLineFitsTheLimit_shouldReturnLargeSizeNotNoData() throws {
        let dateFrom = Date().addingTimeInterval(-60)
        let dateTo = Date()

        let status = logsManager.getStatus(LogExport(firstLogTime: nil, lastLogTime: nil, lines: [], isTruncated: true), from: dateFrom, to: dateTo)
        XCTAssertEqual(status, SDKLogsStatus.largeSize)
    }

    private func makeLog(requestId: String = "1",
                         target: String,
                         from: Date = Date().addingTimeInterval(-60),
                         to: Date = Date()) -> Monitoring.Logs {
        .init(requestId: requestId,
              target: target,
              from: from.toString(withFormat: .utc),
              to: to.toString(withFormat: .utc))
    }
}
