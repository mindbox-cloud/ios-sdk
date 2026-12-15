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

    func run() {
        for directory in directories {
            for name in Self.fileNames {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}
