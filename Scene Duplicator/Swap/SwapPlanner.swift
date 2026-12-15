//
//  SwapPlanner.swift
//  Scene Duplicator
//
//  Works out, without touching HomeKit, what adding a new accessory in place of
//  an old one would change: for every scene or automation action on the old
//  accessory, the matching action to add for the new accessory.
//

import Foundation

nonisolated enum BlockReason: Codable, Hashable, Sendable, CustomStringConvertible {
    case noMatchingService(serviceType: String)
    case ambiguousService(serviceType: String, oldCount: Int, newCount: Int)
    case noMatchingCharacteristic(characteristicType: String)
    case ambiguousCharacteristic(characteristicType: String)
    case typeMismatch(old: ValueKind, new: ValueKind)
    case unknownValueKind
    case unreadableValue
    case valueNotConvertible(ActionValue, ValueKind)
    case notWritable
    case outOfRange(ActionValue)
    case duplicateTarget

    var description: String {
        switch self {
        case .noMatchingService(let t): return "No matching service (\(t))"
        case .ambiguousService(let t, let o, let n): return "Service \(t): \(o) on old, \(n) on new"
        case .noMatchingCharacteristic(let t): return "No matching characteristic (\(t))"
        case .ambiguousCharacteristic(let t): return "Several characteristics of type \(t)"
        case .typeMismatch(let o, let n): return "Type \(o.rawValue) → \(n.rawValue)"
        case .unknownValueKind: return "Unknown value type"
        case .unreadableValue: return "Unreadable value"
        case .valueNotConvertible(let v, let k): return "\(v) can't be \(k.rawValue)"
        case .notWritable: return "Not writable"
        case .outOfRange(let v): return "\(v) out of range"
        case .duplicateTarget: return "Two actions map to one characteristic"
        }
    }
}

nonisolated enum PlanOutcome: Codable, Hashable, Sendable {
    /// Add an action writing `value` to the new accessory's characteristic.
    case add(newCharacteristicID: UUID, value: ActionValue)
    /// The new accessory already has the same action here.
    case alreadyPresent(newCharacteristicID: UUID, value: ActionValue)
    /// The user adds this in the Home app: third-party apps can't write
    /// automation-owned action sets (HomeKit error 80, missing entitlement).
    case manual(newCharacteristicID: UUID, value: ActionValue)
    /// The new accessory already has an action here with a different value.
    case conflict(newCharacteristicID: UUID, existing: ActionValue?)
    case blocked(BlockReason)

    var isBlocking: Bool {
        switch self {
        case .add, .alreadyPresent, .manual: return false
        case .conflict, .blocked: return true
        }
    }
}

nonisolated struct PlanItem: Codable, Hashable, Sendable {
    var oldActionID: UUID
    var oldCharacteristicID: UUID
    var serviceName: String
    var characteristicName: String
    var characteristicType: String
    var oldValue: ActionValue?
    var outcome: PlanOutcome
}

nonisolated struct ActionSetPlan: Codable, Hashable, Sendable {
    var actionSetID: UUID
    var name: String
    var kind: ActionSetKind
    var triggerNames: [String]
    var items: [PlanItem]

    var displayName: String {
        if kind == .automation || name.isEmpty {
            return triggerNames.isEmpty ? (name.isEmpty ? "Automation" : name) : triggerNames.joined(separator: ", ")
        }
        return name
    }
}

nonisolated struct TriggerReference: Codable, Hashable, Sendable {
    var triggerID: UUID
    var name: String
    var inEvents: Bool
    var inConditions: Bool
}

nonisolated enum PlanError: Codable, Hashable, Sendable, CustomStringConvertible {
    case oldAccessoryMissing
    case newAccessoryMissing
    case sameAccessory

    var description: String {
        switch self {
        case .oldAccessoryMissing: return "Old accessory not found"
        case .newAccessoryMissing: return "New accessory not found"
        case .sameAccessory: return "Same accessory"
        }
    }
}

/// One action the executor adds.
nonisolated struct PlannedAdd: Codable, Hashable, Sendable {
    var actionSetID: UUID
    var characteristicID: UUID
    var value: ActionValue
}

nonisolated struct SwapPlan: Codable, Hashable, Sendable {
    var oldAccessoryID: UUID
    var newAccessoryID: UUID
    var errors: [PlanError]
    var actionSets: [ActionSetPlan]
    var triggerReferences: [TriggerReference]

    var adds: [PlannedAdd] {
        actionSets.flatMap { set in
            set.items.compactMap { item in
                if case .add(let characteristicID, let value) = item.outcome {
                    return PlannedAdd(actionSetID: set.actionSetID, characteristicID: characteristicID, value: value)
                }
                return nil
            }
        }
    }

    /// Actions the user has to add by hand in the Home app.
    var manualItems: [(set: ActionSetPlan, item: PlanItem)] {
        actionSets.flatMap { set in
            set.items.compactMap { item in
                if case .manual = item.outcome { return (set, item) }
                return nil
            }
        }
    }

    var blockingItemCount: Int {
        actionSets.reduce(0) { $0 + $1.items.filter { $0.outcome.isBlocking }.count }
    }

    /// True only when there's at least one add and nothing is unresolved.
    var isExecutable: Bool {
        errors.isEmpty && blockingItemCount == 0 && !adds.isEmpty
    }
}

nonisolated enum SwapPlanner {
    static func plan(_ home: HomeSnapshot, old oldID: UUID, new newID: UUID) -> SwapPlan {
        var plan = SwapPlan(oldAccessoryID: oldID, newAccessoryID: newID, errors: [], actionSets: [], triggerReferences: [])
        if oldID == newID { plan.errors.append(.sameAccessory) }
        let old = home.accessory(oldID)
        let new = home.accessory(newID)
        if old == nil { plan.errors.append(.oldAccessoryMissing) }
        if new == nil { plan.errors.append(.newAccessoryMissing) }
        guard let old, let new, plan.errors.isEmpty else { return plan }

        let index = home.characteristicIndex
        let oldCharacteristicIDs = Set(old.services.flatMap { $0.characteristics.map(\.id) })
        let newCharacteristicIDs = Set(new.services.flatMap { $0.characteristics.map(\.id) })

        for set in home.actionSets {
            let oldActions = set.actions.filter { action in
                action.characteristicID.map(oldCharacteristicIDs.contains) ?? false
            }
            guard !oldActions.isEmpty else { continue }

            // Existing actions on the new accessory in this set, by characteristic.
            var existingNew: [UUID: [SnapAction]] = [:]
            for action in set.actions {
                if let cid = action.characteristicID, newCharacteristicIDs.contains(cid) {
                    existingNew[cid, default: []].append(action)
                }
            }

            var items: [PlanItem] = []
            for action in oldActions {
                guard let cid = action.characteristicID, let location = index[cid] else { continue }
                var outcome = outcome(for: action, at: location, old: old, new: new, existing: existingNew)
                if set.kind == .automation, case .add(let cid, let value) = outcome {
                    outcome = .manual(newCharacteristicID: cid, value: value)
                }
                items.append(PlanItem(
                    oldActionID: action.id,
                    oldCharacteristicID: cid,
                    serviceName: location.service.name,
                    characteristicName: location.characteristic.name,
                    characteristicType: location.characteristic.type,
                    oldValue: action.value,
                    outcome: outcome))
            }

            // Two old actions landing on one new characteristic can't both be added.
            var targets: [UUID: Int] = [:]
            for item in items {
                if let t = item.outcome.targetCharacteristicID { targets[t, default: 0] += 1 }
            }
            for i in items.indices {
                if let t = items[i].outcome.targetCharacteristicID, targets[t, default: 0] > 1 {
                    items[i].outcome = .blocked(.duplicateTarget)
                }
            }

            items.sort { a, b in
                order(of: a.oldCharacteristicID, in: old) < order(of: b.oldCharacteristicID, in: old)
            }

            plan.actionSets.append(ActionSetPlan(
                actionSetID: set.id, name: set.name, kind: set.kind,
                triggerNames: set.triggerNames, items: items))
        }

        plan.actionSets.sort { a, b in
            let ka = kindOrder(a.kind), kb = kindOrder(b.kind)
            if ka != kb { return ka < kb }
            let na = a.displayName.localizedStandardCompare(b.displayName)
            if na != .orderedSame { return na == .orderedAscending }
            return a.actionSetID.uuidString < b.actionSetID.uuidString
        }

        plan.triggerReferences = triggerReferences(home, old: old, oldCharacteristicIDs: oldCharacteristicIDs)
        return plan
    }

    private static func outcome(
        for action: SnapAction,
        at location: HomeSnapshot.CharacteristicLocation,
        old: SnapAccessory,
        new: SnapAccessory,
        existing: [UUID: [SnapAction]]
    ) -> PlanOutcome {
        let oldService = location.service
        let oldCharacteristic = location.characteristic

        // Service: same type, same position among services of that type.
        let oldSameType = old.services.filter { $0.type == oldService.type }
        let newSameType = new.services.filter { $0.type == oldService.type }
        if newSameType.isEmpty { return .blocked(.noMatchingService(serviceType: oldService.type)) }
        if oldSameType.count != newSameType.count {
            return .blocked(.ambiguousService(serviceType: oldService.type, oldCount: oldSameType.count, newCount: newSameType.count))
        }
        guard let position = oldSameType.firstIndex(where: { $0.id == oldService.id }) else {
            return .blocked(.noMatchingService(serviceType: oldService.type))
        }
        let newService = newSameType[position]

        // Characteristic: exactly one of the same type in both services.
        if oldService.characteristics.filter({ $0.type == oldCharacteristic.type }).count != 1 {
            return .blocked(.ambiguousCharacteristic(characteristicType: oldCharacteristic.type))
        }
        let candidates = newService.characteristics.filter { $0.type == oldCharacteristic.type }
        if candidates.isEmpty { return .blocked(.noMatchingCharacteristic(characteristicType: oldCharacteristic.type)) }
        if candidates.count > 1 { return .blocked(.ambiguousCharacteristic(characteristicType: oldCharacteristic.type)) }
        let newCharacteristic = candidates[0]

        if oldCharacteristic.kind == .unknown || newCharacteristic.kind == .unknown { return .blocked(.unknownValueKind) }
        if oldCharacteristic.kind != newCharacteristic.kind {
            return .blocked(.typeMismatch(old: oldCharacteristic.kind, new: newCharacteristic.kind))
        }
        if !newCharacteristic.writable { return .blocked(.notWritable) }
        guard let oldValue = action.value else { return .blocked(.unreadableValue) }
        guard let value = newCharacteristic.kind.normalize(oldValue) else {
            return .blocked(.valueNotConvertible(oldValue, newCharacteristic.kind))
        }
        if let n = value.numeric {
            if let min = newCharacteristic.minimum, n < min { return .blocked(.outOfRange(value)) }
            if let max = newCharacteristic.maximum, n > max { return .blocked(.outOfRange(value)) }
        }

        if let present = existing[newCharacteristic.id], !present.isEmpty {
            if present.count == 1, let existingValue = present[0].value, existingValue.matches(value) {
                return .alreadyPresent(newCharacteristicID: newCharacteristic.id, value: value)
            }
            return .conflict(newCharacteristicID: newCharacteristic.id, existing: present.first?.value)
        }
        return .add(newCharacteristicID: newCharacteristic.id, value: value)
    }

    private static func triggerReferences(_ home: HomeSnapshot, old: SnapAccessory, oldCharacteristicIDs: Set<UUID>) -> [TriggerReference] {
        let oldServiceIDs = Set(old.services.map(\.id))
        var objectIDs = oldCharacteristicIDs.union(oldServiceIDs)
        objectIDs.insert(old.id)
        let idStrings = objectIDs.map { $0.uuidString.uppercased() }

        var refs: [TriggerReference] = []
        for trigger in home.triggers {
            let inEvents = trigger.eventCharacteristicIDs.contains(where: oldCharacteristicIDs.contains)
            var inConditions = trigger.conditionObjectIDs.contains(where: objectIDs.contains)
            if !inConditions, let text = trigger.conditionText?.uppercased() {
                inConditions = idStrings.contains(where: text.contains)
            }
            if inEvents || inConditions {
                refs.append(TriggerReference(triggerID: trigger.id, name: trigger.name, inEvents: inEvents, inConditions: inConditions))
            }
        }
        return refs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func order(of characteristicID: UUID, in accessory: SnapAccessory) -> Int {
        var i = 0
        for service in accessory.services {
            for c in service.characteristics {
                if c.id == characteristicID { return i }
                i += 1
            }
        }
        return Int.max
    }

    private static func kindOrder(_ kind: ActionSetKind) -> Int {
        switch kind {
        case .scene: return 0
        case .builtIn: return 1
        case .automation: return 2
        case .other: return 3
        }
    }
}

nonisolated extension PlanOutcome {
    var targetCharacteristicID: UUID? {
        switch self {
        case .add(let id, _), .alreadyPresent(let id, _), .manual(let id, _), .conflict(let id, _): return id
        case .blocked: return nil
        }
    }
}
