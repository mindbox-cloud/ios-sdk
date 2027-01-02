//
//  LogFolder.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox
import MindboxLogger

enum LogFolder {
    private static let url = URL.cachesDirectory.appending(path: "Mindbox/Logs/v1", directoryHint: .isDirectory)

    static func replace(with files: [(name: String, lines: [String])] = []) throws {
        let replacement = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        for file in files {
            try Data(file.lines.map { $0 + "\n" }.joined().utf8).write(to: replacement.appending(path: file.name))
        }
        try letTheLoggerOpenItsFile()
        try #require(renamex_np(replacement.path, url.path, UInt32(RENAME_SWAP)) == 0, "errno \(errno)")
        try FileManager.default.removeItem(at: replacement)
    }

    private static func letTheLoggerOpenItsFile() throws {
        let line = "The log folder is about to be replaced, \(UUID())"
        Mindbox.logger.log(level: .debug, message: line)
        let written = try MBLogStore.shared.fetchPeriod(.now.addingTimeInterval(-60), .distantFuture)
        try #require(written.contains { $0.message.contains(line) })
    }

    static func size() throws -> Int {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])
            .reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    }

    static func whileItCannotBeRead<Result>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> Result
    ) async throws -> Result {
        try setPermissions(0o300)
        defer { letItBeRead() }
        return try await body()
    }

    static func letItBeRead() {
        try? setPermissions(0o700)
    }

    private static func setPermissions(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }
}
