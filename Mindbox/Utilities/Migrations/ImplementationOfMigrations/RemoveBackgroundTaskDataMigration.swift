//
//  RemoveBackgroundTaskDataMigration.swift
//  Mindbox
//
//  Created by Sergei Semko on 6/26/25.
//  Copyright © 2025 Mindbox. All rights reserved.
//

import Foundation
import MindboxLogger

final class RemoveBackgroundTaskDataMigration: MigrationProtocol {

    static let backgroundExecutionKey = "backgroundExecution"

    private let userDefaultsSuite = MBPersistenceStorage.defaults
    private let fileManager = FileManager.default
    
    private let backgroundExecutionPlistName = "BackgroundExecution.plist"

    var description: String {
        "Migration removes background task data. Starting with SDK 2.14.0"
    }

    var isNeeded: Bool {
        
        let userDefaultsDeleteNeeded = userDefaultsSuite.value(forKey: Self.backgroundExecutionKey) != nil
        
        guard let documentsURL = fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)
            .first
        else {
            return userDefaultsDeleteNeeded
        }
        
        let fileURL = documentsURL.appendingPathComponent(backgroundExecutionPlistName)
        
        return userDefaultsDeleteNeeded || fileManager.fileExists(atPath: fileURL.path)
    }

    var version: Int {
        2
    }

    func run() throws {
        if let journal = userDefaultsSuite.data(forKey: Self.backgroundExecutionKey) {
            Logger.common(
                message: "[Migration] Background task data kept by SDK versions before 2.14.0 takes \(journal.count) bytes of UserDefaults, removing it.",
                level: .info,
                category: .migration
            )
        }
        userDefaultsSuite.removeObject(forKey: Self.backgroundExecutionKey)
        
        guard let documentsURL = fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)
            .first
        else { return }
        
        let fileURL = documentsURL.appendingPathComponent(backgroundExecutionPlistName)
        
        try? fileManager.removeItem(at: fileURL)
    }
}
