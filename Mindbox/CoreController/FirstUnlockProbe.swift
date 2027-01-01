//
//  FirstUnlockProbe.swift
//  Mindbox
//
//  Copyright © 2026 Mindbox. All rights reserved.
//

import Foundation

enum FirstUnlockProbe {

    static func hasBeenUnlockedSinceBoot(
        writingTo directory: URL = FileManager.default.temporaryDirectory
    ) -> Bool {
        let file = directory.appendingPathComponent("cloud.Mindbox.first-unlock-probe")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try Data([1]).write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
            return true
        } catch CocoaError.fileWriteNoPermission {
            return false
        } catch {
            return true
        }
    }
}
