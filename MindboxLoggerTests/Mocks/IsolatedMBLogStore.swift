import Foundation
@testable import MindboxLogger

final class IsolatedMBLogStore {

    static let launch = LaunchContext(id: "isolated", sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "m")

    let directory: LogFileDirectory
    let queue: DispatchQueue
    let console: RecordingLogConsole
    let store: MBLogStore

    private let root: URL

    init(legacyLocations: [URL] = []) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("IsolatedMBLogStore-\(UUID().uuidString)", isDirectory: true)
        let directory = LogFileDirectory(url: root.appendingPathComponent("v1", isDirectory: true))
        let queue = DispatchQueue(label: "IsolatedMBLogStore")
        let console = RecordingLogConsole()
        let files = LogFileStore(
            directory: directory,
            quota: 10_485_760,
            launch: Self.launch,
            queue: queue,
            console: console,
            consoleLevel: { .error },
            now: { Date(timeIntervalSince1970: 1_765_792_800.25) }
        )
        self.root = root
        self.directory = directory
        self.queue = queue
        self.console = console
        store = MBLogStore(store: files, legacyLocations: { legacyLocations })
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}
