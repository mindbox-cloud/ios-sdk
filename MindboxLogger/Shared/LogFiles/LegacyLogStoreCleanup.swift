import Foundation

struct LegacyLogStoreCleanup {
    private static let fileNames = ["CDLogMessage.sqlite", "CDLogMessage.sqlite-wal", "CDLogMessage.sqlite-shm"]

    let directories: [URL]

    static func locations(applicationGroupIdentifier: String?) -> [URL] {
        let caches = FileManager.default.cachesURL
        guard let applicationGroupIdentifier,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: applicationGroupIdentifier) else {
            return [caches]
        }
        return [container, caches]
    }

    func run(errorConsole: LogStoreErrorConsole) {
        for directory in directories {
            for name in Self.fileNames {
                let file = directory.appendingPathComponent(name)
                errorConsole.attempt("remove \(name)") { try FileManager.default.removeItemIfExists(at: file) }
            }
        }
    }
}
