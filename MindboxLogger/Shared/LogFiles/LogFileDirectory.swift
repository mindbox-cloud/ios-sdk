import Foundation

struct LogFile: Equatable {
    let url: URL
    let sequence: Int
}

struct LogFileDirectory {
    private static let prefix = "app-"
    private static let suffix = ".jsonl"

    let url: URL

    static func caches() -> LogFileDirectory {
        LogFileDirectory(url: FileManager.default.cachesURL.appendingPathComponent("Mindbox/Logs/v1", isDirectory: true))
    }

    func files() throws -> [LogFile] {
        let names = try ifExists { try FileManager.default.contentsOfDirectory(atPath: url.path) } ?? []
        return names.compactMap(file(named:)).sorted { $0.sequence < $1.sequence }
    }

    func contents(of file: LogFile) throws -> Data? {
        try ifExists { try Data(contentsOf: file.url) }
    }

    func create(sequence: Int, now: Int64) throws -> LogFile {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.none]
        )
        let file = LogFile(url: url.appendingPathComponent("\(Self.prefix)\(sequence)-\(now)\(Self.suffix)"), sequence: sequence)
        try Data().write(to: file.url, options: .noFileProtection)
        return file
    }

    func remove(_ file: LogFile) throws {
        try FileManager.default.removeItemIfExists(at: file.url)
    }

    func removeAll() throws {
        try files().forEach(remove)
    }

    func size(of file: LogFile) throws -> Int {
        try withHandleAtEnd(of: file) { _, end in Int(end) }
    }

    func lastByte(of file: LogFile) throws -> UInt8? {
        try withHandleAtEnd(of: file) { handle, end -> UInt8? in
            guard end > 0 else {
                return nil
            }
            try handle.seek(toOffset: end - 1)
            return try handle.read(upToCount: 1)?.first
        }
    }

    private func ifExists<Result>(_ read: () throws -> Result) throws -> Result? {
        do {
            return try read()
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func file(named name: String) -> LogFile? {
        guard name.hasPrefix(Self.prefix), name.hasSuffix(Self.suffix) else {
            return nil
        }
        let parts = name.dropFirst(Self.prefix.count).dropLast(Self.suffix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let sequence = Int(parts[0]), Int64(parts[1]) != nil else {
            return nil
        }
        return LogFile(url: url.appendingPathComponent(name), sequence: sequence)
    }

    private func withHandleAtEnd<Result>(of file: LogFile, _ body: (FileHandle, UInt64) throws -> Result) throws -> Result {
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        return try body(handle, handle.seekToEnd())
    }
}

extension FileManager {
    var cachesURL: URL {
        urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    func removeItemIfExists(at url: URL) throws {
        do {
            try removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }
}
