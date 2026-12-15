//
//  SwapRecord.swift
//  Scene Duplicator
//
//  The stage-1 record: written before any change, it holds a backup of every
//  affected action set, the plan, and what the new accessory's actions should
//  be. The post-removal check reads it back after the old accessory is removed.
//

import Foundation

nonisolated struct AccessoryRef: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var room: String?
}

nonisolated struct BackupAction: Codable, Hashable, Sendable {
    var id: UUID
    var characteristicID: UUID?
    var accessoryID: UUID?
    var accessoryName: String?
    var serviceName: String?
    var characteristicName: String?
    var characteristicType: String?
    var value: ActionValue?
    var summary: String
}

nonisolated struct BackupActionSet: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var kind: ActionSetKind
    var triggerNames: [String]
    var actions: [BackupAction]
}

/// One action the new accessory should have once stage 1 is done:
/// either added by the run or already there.
nonisolated struct ExpectedAction: Codable, Hashable, Sendable {
    var actionSetID: UUID
    var actionSetName: String
    var characteristicID: UUID
    var serviceName: String
    var characteristicName: String
    var value: ActionValue
    var addedByRun: Bool
    /// Left for the user to add in the Home app. Optional so older records still load.
    var manual: Bool?
}

nonisolated enum RecordOutcome: Codable, Hashable, Sendable {
    case pending
    case completed(verified: Bool)
    case failedRolledBack
    case failedRollbackIncomplete
}

nonisolated struct SwapRecord: Codable, Hashable, Sendable {
    var formatVersion = 1
    var id: UUID
    var createdAt: Date
    var homeName: String
    var oldAccessory: AccessoryRef
    var newAccessory: AccessoryRef
    var plan: SwapPlan
    /// Every affected action set as it was before the run.
    var actionSetsBefore: [BackupActionSet]
    var expectedActions: [ExpectedAction]
    /// Automations whose events or conditions referenced the old accessory.
    var flaggedTriggers: [TriggerReference]
    var outcome: RecordOutcome
    var finishedAt: Date?

    init(id: UUID = UUID(), createdAt: Date = Date(), home: HomeSnapshot, plan: SwapPlan) {
        self.id = id
        self.createdAt = createdAt
        homeName = home.homeName
        let old = home.accessory(plan.oldAccessoryID)
        let new = home.accessory(plan.newAccessoryID)
        oldAccessory = AccessoryRef(id: plan.oldAccessoryID, name: old?.name ?? "", room: old?.room)
        newAccessory = AccessoryRef(id: plan.newAccessoryID, name: new?.name ?? "", room: new?.room)
        self.plan = plan
        flaggedTriggers = plan.triggerReferences
        outcome = .pending

        let index = home.characteristicIndex
        let affected = Set(plan.actionSets.map(\.actionSetID))
        actionSetsBefore = home.actionSets.filter { affected.contains($0.id) }.map { set in
            BackupActionSet(id: set.id, name: set.name, kind: set.kind, triggerNames: set.triggerNames,
                            actions: set.actions.map { action in
                let location = action.characteristicID.flatMap { index[$0] }
                return BackupAction(id: action.id, characteristicID: action.characteristicID,
                                    accessoryID: location?.accessory.id, accessoryName: location?.accessory.name,
                                    serviceName: location?.service.name, characteristicName: location?.characteristic.name,
                                    characteristicType: location?.characteristic.type, value: action.value,
                                    summary: action.summary)
            })
        }

        expectedActions = plan.actionSets.flatMap { set in
            set.items.compactMap { item -> ExpectedAction? in
                let target: (UUID, ActionValue, Bool, Bool)?
                switch item.outcome {
                case .add(let id, let value): target = (id, value, true, false)
                case .alreadyPresent(let id, let value): target = (id, value, false, false)
                case .manual(let id, let value): target = (id, value, false, true)
                case .conflict, .blocked: target = nil
                }
                guard let (cid, value, added, manual) = target else { return nil }
                let location = index[cid]
                return ExpectedAction(actionSetID: set.actionSetID, actionSetName: set.displayName, characteristicID: cid,
                                      serviceName: location?.service.name ?? item.serviceName,
                                      characteristicName: location?.characteristic.name ?? item.characteristicName,
                                      value: value, addedByRun: added, manual: manual ? true : nil)
            }
        }
    }
}

/// Saves and loads stage-1 records.
protocol RecordStoring: AnyObject {
    func save(_ record: SwapRecord) throws -> URL
    func load(_ url: URL) throws -> SwapRecord
    func list() throws -> [URL]
}

nonisolated enum RecordStoreError: Error, CustomStringConvertible {
    case readBackMismatch
    var description: String { "Saved record didn't read back the same" }
}

/// Stores records as JSON in Documents/Swap Records (visible in the Files app).
final class FileRecordStore: RecordStoring {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.documentsDirectory.appending(path: "Swap Records", directoryHint: .isDirectory)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func url(for record: SwapRecord) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HHmmss"
        func clean(_ s: String) -> String {
            String(s.map { "/:\\".contains($0) ? "-" : $0 }.prefix(40))
        }
        let name = "\(f.string(from: record.createdAt)) \(clean(record.oldAccessory.name)) → \(clean(record.newAccessory.name)) \(record.id.uuidString.prefix(8)).json"
        return directory.appending(path: name)
    }

    /// Writes atomically, then reads the file back and checks it decodes to the same record.
    func save(_ record: SwapRecord) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = url(for: record)
        let data = try Self.encoder.encode(record)
        try data.write(to: url, options: [.atomic])
        let readBack = try load(url)
        // ISO 8601 drops sub-second precision, so compare with dates from the read-back copy.
        var expected = record
        expected.createdAt = readBack.createdAt
        expected.finishedAt = readBack.finishedAt
        guard readBack == expected else { throw RecordStoreError.readBackMismatch }
        return url
    }

    func load(_ url: URL) throws -> SwapRecord {
        try Self.decoder.decode(SwapRecord.self, from: Data(contentsOf: url))
    }

    func list() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
