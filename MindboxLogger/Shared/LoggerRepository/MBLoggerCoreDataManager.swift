//
//  MBLoggerCoreDataManager.swift
//  MindboxLogger
//
//  Created by Akylbek Utekeshev on 06.02.2023.
//  Copyright © 2023 Mikhail Barilov. All rights reserved.
//

import Foundation
import CoreData
import os
import UIKit.UIApplication

public class MBLoggerCoreDataManager {
    
    public static let shared = MBLoggerCoreDataManager(
        config: .default,
        loader: LoggerDatabaseLoader(LoggerDatabaseLoaderConfig(
            modelName: Constants.model,
            applicationGroupId: MBLoggerUtilitiesFetcher().applicationGroupIdentifier,
            storeURL: nil,
            descriptions: nil
        )),
        backgroundTasks: UIApplicationBackgroundTaskScheduler(name: Constants.backgroundTaskName)
    )
    
    enum StorageState {
        case initializing
        case enabled
        case disabled
    }
    @Locked private(set) var storageState: StorageState
    
    private let osLog = OSLogWriter(
        subsystem: Bundle.main.bundleIdentifier ?? "cloud.Mindbox.UndefinedHostApplication",
        category: LogCategory.loggerDatabase.rawValue
    )
    
    private func log(_ level: LogLevel, _ msg: @autoclosure () -> String) {
        guard level >= .error else {
            return
        }
        osLog.writeMessage(msg(), logLevel: level)
    }
    
    private enum Constants {
        static let model = "CDLogMessage"
        static let backgroundTaskName = "MB-BackgroundTask-writeLogsToCoreData-whenApplicationDidEnterBackground"
        static let loggerQueueLabel = "com.Mindbox.loggerManager"
    }
    
    private let loader: LoggerDatabaseLoading
    private var config: LoggerDBConfig
    private var trimmer: LogStoreTrimming?
    
    private var logBuffer: [LogMessage]
    private let queue: DispatchQueue
    #if DEBUG
    var debugBeforeForegroundWrite: (() -> Void)?
    #endif
    // Non-nil while a foreground insert is admitted or running. Overlapping transitions
    // can each lend it a lease until the insert returns.
    private let foregroundWriteLeases = Locked<[LoggerBackgroundTaskLease]?>(wrappedValue: nil)
    private let backgroundTasks: LoggerBackgroundTaskScheduling
    /// Written on main, read on `queue`. Starts `true` to require protected writes
    /// until the launch state is known, including when launched in background.
    @Locked private var isInBackground = true
    /// `queue` only.
    private var backgroundMessagesSinceFlushAttempt = 0
    /// `queue` only.
    private var isTrimDeferred = false
    private var writesImmediately = false
    
    private var writeCount = 0 {
        didSet {
            if writeCount >= self.config.writesPerTrimCheck && !writesImmediately {
                writeCount = 0
                queue.async { [weak self] in
                    self?.trimIfNeeded()
                }
            }
        }
    }
    
    // MARK: CoreData objects
    
    @Locked private var persistentContainer: MBPersistentContainer?
    @Locked private var context: NSManagedObjectContext?
    
    // MARK: Initializer
    
    private init(config: LoggerDBConfig, loader: LoggerDatabaseLoading, backgroundTasks: LoggerBackgroundTaskScheduling) {
        self.config = config
        self.loader = loader
        self.backgroundTasks = backgroundTasks
        
        self.logBuffer = []
        self.queue = DispatchQueue(label: Constants.loggerQueueLabel, qos: .utility)
        self.storageState = .initializing
        
        queue.async { [weak self] in self?.bootstrap() }

        // Observe before bootstrap finishes so an early transition is not missed.
        setupNotificationCenterObservers()
        // A background launch (silent push, background fetch, BGTask) posts no transition notification.
        // Reading the state on the next main-queue turn is also safe before `UIApplicationMain` runs.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.backgroundTasks.isApplicationInBackground else { return }
            self.leaveBackground(flushingBuffer: false)
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    private func bootstrap() {
        do {
            let loaded = try loader.loadContainer()
            self.persistentContainer = loaded.container
            self.context = loaded.context
            
            self.trimmer = LogStoreTrimmer(
                config: config,
                sizeMeasurer: SQLiteLogicalSizeMeasurer { [weak self] in
                    self?.context?.persistentStoreCoordinator?.persistentStores.first?.url
                }
            )

            self.logBuffer.reserveCapacity(config.batchSize)
            self.storageState = .enabled

            self.checkDatabaseSizeAndDeleteIfNeededThroughInit()
        } catch {
            self.context = nil
            self.persistentContainer = nil
            self.storageState = .disabled
            log(.error, "[MBLoggerCDManager] bootstrap failed: \(error.localizedDescription)")
        }
    }
    
    private var hasPersistentStore: Bool {
        guard let psc = persistentContainer?.persistentStoreCoordinator else { return false }
        return !psc.persistentStores.isEmpty
    }
    
    private var isStoreLoaded: Bool {
        storageState == .enabled && hasPersistentStore && context != nil
    }
}

// MARK: - CRUD Operations

public extension MBLoggerCoreDataManager {
    
    // MARK: Create
    
    func create(message: String, timestamp: Date, completion: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.isStoreLoaded else { completion?(); return }
            
            let newLogMessage = LogMessage(timestamp: timestamp, message: message)
            
            if self.writesImmediately {
                if !self.persist([newLogMessage]) {
                    self.appendInBackground(newLogMessage)
                }
            } else if self.isInBackground {
                self.appendInBackground(newLogMessage)
            } else {
                self.logBuffer.append(newLogMessage)
                if self.logBuffer.count >= self.config.batchSize {
                    self.writeBufferToCoreData()
                }
            }
            
            completion?()
        }
    }
    
    private func appendInBackground(_ message: LogMessage) {
        logBuffer.append(message)
        let limit = max(config.backgroundBufferLimit, config.batchSize)
        if logBuffer.count > limit {
            logBuffer.removeFirst(logBuffer.count - limit)
        }

        backgroundMessagesSinceFlushAttempt += 1
        // Retry once per batch, not per message, after a denied task.
        guard backgroundMessagesSinceFlushAttempt >= config.batchSize else { return }
        writeBufferUnderBackgroundTask()
    }

    private func writeBufferUnderBackgroundTask() {
        backgroundMessagesSinceFlushAttempt = 0
        guard !logBuffer.isEmpty, isStoreLoaded else { return }
        guard let lease = LoggerBackgroundTaskLease.begin(using: backgroundTasks) else { return }
        writeBufferToCoreData(using: lease)
    }

    private func writeBufferToCoreData(using lease: LoggerBackgroundTaskLease? = nil) {
        guard persist(logBuffer, using: lease) else { return }
        logBuffer.removeAll(keepingCapacity: true)
    }

    @discardableResult
    private func persist(_ logs: [LogMessage], using lease: LoggerBackgroundTaskLease? = nil) -> Bool {
        if let lease {
            return lease.run { insert(logs) }
        }
        #if DEBUG
        debugBeforeForegroundWrite?()
        #endif
        foregroundWriteLeases.wrappedValue = []
        defer {
            foregroundWriteLeases.exchange(nil)?.forEach { $0.foregroundWriteFinished() }
        }
        guard !isInBackground else { return false }
        insert(logs)
        return true
    }

    private func insert(_ logs: [LogMessage]) {
        guard storageState == .enabled, hasPersistentStore, let context else { return }
        guard !logs.isEmpty else { return }
        
        context.executePerformAndWait {
            if #available(iOS 13.0, *) {
                let insertDataObjects = logs.map { ["message": $0.message, "timestamp": $0.timestamp] }
                let batchInsertRequest = NSBatchInsertRequest(entityName: Constants.model, objects: insertDataObjects)
                
                do {
                    try context.execute(batchInsertRequest)
                } catch {
                    log(.error, "[MBLoggerCDManager] batch insert failed: \(error.localizedDescription)")
                }
            } else {
                for log in logs {
                    let entity = CDLogMessage(context: context)
                    entity.message   = log.message
                    entity.timestamp = log.timestamp
                }
                do {
                    try saveContext(context)
                } catch {
                    log(.error, "[MBLoggerCDManager] save failed (iOS12 path): \(error.localizedDescription)")
                }
            }
            
            writeCount += 1
        }
    }
    
    // MARK: Read
    
    func getFirstLog() throws -> LogMessage? {
        try fetchSingleLog(ascending: true)
    }
    
    func getLastLog() throws -> LogMessage? {
        try fetchSingleLog(ascending: false)
    }
    
    private func fetchSingleLog(ascending: Bool) throws -> LogMessage? {
        guard storageState == .enabled, hasPersistentStore, let context else { return nil }
        
        var fetchedLogMessage: LogMessage?
        try context.executePerformAndWait {
            let fetchRequest = NSFetchRequest<CDLogMessage>(entityName: Constants.model)
            fetchRequest.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: ascending)]
            fetchRequest.fetchLimit = 1
            if let result = try context.fetch(fetchRequest).first {
                fetchedLogMessage = LogMessage(timestamp: result.timestamp, message: result.message)
            }
        }
        return fetchedLogMessage
    }
    
    func fetchPeriod(_ from: Date, _ to: Date, ascending: Bool = true) throws -> [LogMessage] {
        guard storageState == .enabled, hasPersistentStore, let context else { return [] }
        
        var fetchedLogs: [LogMessage] = []
        
        try context.executePerformAndWait {
            let fetchRequest = NSFetchRequest<NSDictionary>(entityName: Constants.model)
            fetchRequest.resultType = .dictionaryResultType
            fetchRequest.propertiesToFetch = ["timestamp", "message", "objectID"]
            fetchRequest.predicate = NSPredicate(format: "timestamp >= %@ AND timestamp <= %@",
                                                 from as NSDate, to as NSDate)
            fetchRequest.fetchBatchSize = 50
            
            let sortDescriptor = NSSortDescriptor(key: "timestamp", ascending: ascending)
            fetchRequest.sortDescriptors = [sortDescriptor]
            
            let results = try context.fetch(fetchRequest)
            fetchedLogs = results.compactMap { dict -> LogMessage? in
                guard let timestamp = dict["timestamp"] as? Date,
                      let message = dict["message"] as? String else { return nil }
                return LogMessage(timestamp: timestamp, message: message)
            }
        }
        
        return fetchedLogs
    }
    
    // MARK: Delete
    
    func deleteOldestLogs(fraction: Double) throws {
        guard storageState == .enabled, hasPersistentStore, let context else { return }

        try context.executePerformAndWait {
            let fetchRequest = NSFetchRequest<NSFetchRequestResult>(entityName: Constants.model)
            let count = try context.count(for: fetchRequest)
            guard count > .zero else { return }

            let toDelete = min(count, max(1, Int((Double(count) * fraction).rounded(.toNearestOrAwayFromZero))))

            let idsReq = NSFetchRequest<NSFetchRequestResult>(entityName: Constants.model)
            idsReq.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
            idsReq.fetchLimit = toDelete
            idsReq.resultType = .managedObjectIDResultType

            let del = NSBatchDeleteRequest(fetchRequest: idsReq)
            del.resultType = .resultTypeObjectIDs

            if let res = try context.execute(del) as? NSBatchDeleteResult,
               let ids = res.result as? [NSManagedObjectID] {
                NSManagedObjectContext.mergeChanges(
                    fromRemoteContextSave: [NSDeletedObjectsKey: ids],
                    into: [context]
                )
            }
            
            Logger.common(message: "[MBLoggerCDManager] Out of \(count) logs, \(toDelete) were deleted", level: .info, category: .loggerDatabase)
        }
    }
}

// MARK: - Public methods

public extension MBLoggerCoreDataManager {
    
    func setImmediateWrite(_ enabled: Bool = true) {
        queue.async {
            self.writesImmediately = enabled
        }
    }
}

// MARK: - Only for debug

public extension MBLoggerCoreDataManager {
    func deleteAll() throws {
        guard storageState == .enabled, hasPersistentStore, let context else { return }
        
        self.logBuffer.removeAll(keepingCapacity: true)
        try context.executePerformAndWait {
            let fetchRequest = NSFetchRequest<NSFetchRequestResult>(entityName: Constants.model)
            let deleteRequest = NSBatchDeleteRequest(fetchRequest: fetchRequest)
            deleteRequest.resultType = .resultTypeObjectIDs
            
            let batchDeleteResult = try context.execute(deleteRequest) as? NSBatchDeleteResult
            
            if let objectIDs = batchDeleteResult?.result as? [NSManagedObjectID] {
                let changes: [AnyHashable: Any] = [NSDeletedObjectsKey: objectIDs]
                NSManagedObjectContext.mergeChanges(fromRemoteContextSave: changes, into: [context])
            }
        }
    }
}

// MARK: - NotificationCenter observers setup

private extension MBLoggerCoreDataManager {
    func setupNotificationCenterObservers() {
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationWillEnterForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: nil)
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationDidEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification,
                                               object: nil)
    }
    
    // UIKit posts both notifications on the main thread; a host app may not, so hop instead of trapping.
    // Both handlers then run on main, which keeps transitions and the launch-state read ordered.

    @objc
    func applicationWillEnterForeground() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.applicationWillEnterForeground() }
            return
        }
        leaveBackground(flushingBuffer: true)
    }

    /// Main thread only.
    func leaveBackground(flushingBuffer: Bool) {
        isInBackground = false
        queue.async { [weak self] in
            guard let self, !self.isInBackground else { return }
            self.backgroundMessagesSinceFlushAttempt = 0
            if flushingBuffer {
                self.writeBufferToCoreData()
            }
            if self.isTrimDeferred {
                self.isTrimDeferred = false
                self.trimIfNeeded()
            }
        }
    }

    @objc
    func applicationDidEnterBackground() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.applicationDidEnterBackground() }
            return
        }
        isInBackground = true
        guard storageState != .disabled else { return }
        let protectingWrite = foregroundWriteLeases.wrappedValue != nil
        guard let lease = LoggerBackgroundTaskLease.begin(using: backgroundTasks, protectingForegroundWrite: protectingWrite) else { return }
        if protectingWrite {
            let attached = foregroundWriteLeases.mutate { leases in
                guard leases != nil else { return false }
                leases?.append(lease)
                return true
            }
            if !attached { lease.foregroundWriteFinished() }
        }
        queue.async { [weak self] in
            guard let self, self.isInBackground else {
                lease.finish()
                return
            }
            self.backgroundMessagesSinceFlushAttempt = 0
            self.writeBufferToCoreData(using: lease)
        }
    }
}

// MARK: - Auxiliary private functions for iOS 12 batch saving

private extension MBLoggerCoreDataManager {
    func saveContext(_ context: NSManagedObjectContext) throws {
        guard context.hasChanges else { return }
        
        do {
            try context.save()
        } catch {
            switch error {
            case let error as NSError where error.domain == NSSQLiteErrorDomain && error.code == 13:
                fallthrough
            default:
                context.rollback()
            }
            throw error
        }
    }
}

// MARK: - Auxiliary private functions for checking the size of the database

private extension MBLoggerCoreDataManager {
    
    func checkDatabaseSizeAndDeleteIfNeededThroughInit() {
        queue.asyncAfter(deadline: .now() + .seconds(5)) { [weak self] in
            self?.trimIfNeeded()
        }
    }
    
    func trimIfNeeded(precomputedSizeKB: Int? = nil) {
        guard !isInBackground else {
            isTrimDeferred = true
            return
        }
        guard isStoreLoaded, let trimmer else { return }
        do {
            try trimmer.maybeTrim(precomputedSizeKB: precomputedSizeKB) { [weak self] fraction in
                guard let self else { return }
                try self.deleteOldestLogs(fraction: fraction)
            }
        } catch {
            log(.error, "[MBLoggerCDManager] trim failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Debug and tests

#if DEBUG
extension MBLoggerCoreDataManager {
    
    convenience init(
        debug: Bool,
        config: LoggerDBConfig,
        loader: LoggerDatabaseLoading,
        backgroundTasks: LoggerBackgroundTaskScheduling = UIApplicationBackgroundTaskScheduler(name: Constants.backgroundTaskName)
    ) {
        self.init(config: config, loader: loader, backgroundTasks: backgroundTasks)
    }
    
    // MARK: Introspection
    
    var debugBatchSize: Int { config.batchSize }
    var debugLimitTheNumberOfOperationsBeforeCheckingIfDeletionIsRequired: Int { config.writesPerTrimCheck }

    var debugWritesImmediately: Bool { writesImmediately }
    var debugIsInBackground: Bool { isInBackground }
    var debugIsTrimDeferred: Bool { isTrimDeferred }
    var debugWriteCount: Int { writeCount }

    var debugSerialQueue: DispatchQueue { queue }
    var debugHasPersistentStore: Bool { hasPersistentStore }
    var debugIsStoreLoaded: Bool { isStoreLoaded }

    var debugLogBufferCount: Int { logBuffer.count }
    var debugLogBufferCapacity: Int { logBuffer.capacity }

    var debugContext: NSManagedObjectContext? {
        get { context }
        set { context = newValue }
    }

    var debugStorageState: StorageState {
        get { storageState }
        set { storageState = newValue }
    }

    // MARK: Actions
    
    func debugWriteBufferToCD() {
        queue.async { self.writeBufferToCoreData() }
    }

    func debugFlushBufferInBackground() {
        queue.async { self.writeBufferUnderBackgroundTask() }
    }

    func debugTrimIfNeeded(precomputedSizeKB: Int?) {
        self.trimIfNeeded(precomputedSizeKB: precomputedSizeKB)
    }

    func debugResetCooldown() {
        queue.async { [weak self] in self?.trimmer?.resetCooldown() }
    }

    func debugResetWriteCount() {
        queue.async { [weak self] in self?.writeCount = 0 }
    }

    func debugComputeTrimFraction(sizeKB: Int, limitKB: Int) -> Double? {
        trimmer?.computeTrimFraction(sizeKB: sizeKB, limitKB: limitKB)
    }
}
#endif
