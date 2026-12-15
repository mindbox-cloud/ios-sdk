import Foundation
@testable import MindboxLogger

final class IsolatedMBLogStore {

    let store: MBLogStore

    private let root: URL

    init() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("IsolatedMBLogStore-\(UUID().uuidString)", isDirectory: true)
        let launch = LaunchContext(id: "isolated", sdk: "2.18.0", bundle: "b", app: "1.0 (1)", os: "26.0.0", model: "m")
        let files = LogFileStore(
            directory: LogFileDirectory(url: root.appendingPathComponent("v1", isDirectory: true)),
            quota: 10_485_760,
            launch: launch,
            queue: DispatchQueue(label: "IsolatedMBLogStore")
        )
        self.root = root
        store = MBLogStore(store: files, legacyLocations: { [] })
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}
