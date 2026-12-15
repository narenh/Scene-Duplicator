//
//  HomeKitHome.swift
//  Scene Duplicator
//
//  The only swap code that touches HomeKit: reads an HMHome into a
//  HomeSnapshot and performs single action adds and removes.
//

import Foundation
import HomeKit

nonisolated enum HomeKitHomeError: Error, CustomStringConvertible {
    case actionSetNotFound
    case characteristicNotFound
    case addedActionNotFound
    var description: String {
        switch self {
        case .actionSetNotFound: return "Action set not found"
        case .characteristicNotFound: return "Characteristic not found"
        case .addedActionNotFound: return "Added action not found"
        }
    }
}

final class HomeKitHome: HomeWriting {
    let home: HMHome

    init(_ home: HMHome) { self.home = home }

    // MARK: Reading

    func snapshot() async throws -> HomeSnapshot { Self.snapshot(of: home) }

    static func snapshot(of home: HMHome) -> HomeSnapshot {
        let accessories = home.accessories.map { accessory in
            SnapAccessory(
                id: accessory.uniqueIdentifier,
                name: accessory.name,
                room: accessory.room?.name,
                reachable: accessory.isReachable,
                services: accessory.services.map { service in
                    SnapService(
                        id: service.uniqueIdentifier,
                        type: service.serviceType,
                        name: service.name,
                        characteristics: service.characteristics.map { characteristic($0) })
                })
        }

        // Trigger-owned action sets may not all be in home.actionSets; take both.
        var triggerNames: [UUID: [String]] = [:]
        var sets: [HMActionSet] = home.actionSets
        for trigger in home.triggers {
            for set in trigger.actionSets {
                triggerNames[set.uniqueIdentifier, default: []].append(trigger.name)
                if !sets.contains(where: { $0.uniqueIdentifier == set.uniqueIdentifier }) { sets.append(set) }
            }
        }

        let actionSets = sets.map { set in
            SnapActionSet(
                id: set.uniqueIdentifier,
                name: set.name,
                kind: kind(of: set),
                triggerNames: (triggerNames[set.uniqueIdentifier] ?? []).sorted(),
                actions: set.actions.map { action($0) })
        }

        let triggers = home.triggers.map { trigger($0) }
        return HomeSnapshot(homeName: home.name, accessories: accessories, actionSets: actionSets, triggers: triggers)
    }

    static func characteristic(_ c: HMCharacteristic) -> SnapCharacteristic {
        SnapCharacteristic(
            id: c.uniqueIdentifier,
            type: c.characteristicType,
            name: c.localizedDescription,
            kind: valueKind(c.metadata?.format),
            writable: c.properties.contains(HMCharacteristicPropertyWritable),
            minimum: c.metadata?.minimumValue?.doubleValue,
            maximum: c.metadata?.maximumValue?.doubleValue)
    }

    static func valueKind(_ format: String?) -> ValueKind {
        switch format {
        case HMCharacteristicMetadataFormatBool?: return .bool
        case HMCharacteristicMetadataFormatInt?, HMCharacteristicMetadataFormatUInt8?,
             HMCharacteristicMetadataFormatUInt16?, HMCharacteristicMetadataFormatUInt32?,
             HMCharacteristicMetadataFormatUInt64?: return .integer
        case HMCharacteristicMetadataFormatFloat?: return .float
        case HMCharacteristicMetadataFormatString?: return .string
        case HMCharacteristicMetadataFormatData?: return .data
        default: return .unknown
        }
    }

    static func kind(of set: HMActionSet) -> ActionSetKind {
        switch set.actionSetType {
        case HMActionSetTypeUserDefined: return .scene
        case HMActionSetTypeTriggerOwned: return .automation
        case HMActionSetTypeWakeUp, HMActionSetTypeSleep, HMActionSetTypeHomeDeparture, HMActionSetTypeHomeArrival: return .builtIn
        default: return .other(set.actionSetType)
        }
    }

    static func action(_ action: HMAction) -> SnapAction {
        if let write = action as? HMCharacteristicWriteAction<NSCopying> {
            return SnapAction(id: action.uniqueIdentifier, characteristicID: write.characteristic.uniqueIdentifier,
                              value: actionValue(write.targetValue), summary: "")
        }
        return SnapAction(id: action.uniqueIdentifier, characteristicID: nil, value: nil, summary: String(describing: type(of: action)))
    }

    static func actionValue(_ value: Any) -> ActionValue? {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if CFNumberIsFloatType(n) { return .double(n.doubleValue) }
            return .int(n.int64Value)
        }
        if let s = value as? String { return .string(s) }
        if let d = value as? Data { return .data(d) }
        return nil
    }

    static func object(for value: ActionValue) -> NSCopying {
        switch value {
        case .bool(let b): return NSNumber(value: b)
        case .int(let i): return NSNumber(value: i)
        case .double(let d): return NSNumber(value: d)
        case .string(let s): return s as NSString
        case .data(let d): return d as NSData
        }
    }

    static func trigger(_ trigger: HMTrigger) -> SnapTrigger {
        var events: [UUID] = []
        var conditionObjects: [UUID] = []
        var conditionText: String?
        if let eventTrigger = trigger as? HMEventTrigger {
            for event in eventTrigger.events + eventTrigger.endEvents {
                if let e = event as? HMCharacteristicEvent<NSCopying> {
                    events.append(e.characteristic.uniqueIdentifier)
                } else if let e = event as? HMCharacteristicThresholdRangeEvent {
                    events.append(e.characteristic.uniqueIdentifier)
                }
            }
            if let predicate = eventTrigger.predicate {
                conditionText = predicate.predicateFormat
                var constants: [Any] = []
                collect(predicate, into: &constants)
                for c in constants {
                    if let x = c as? HMCharacteristic { conditionObjects.append(x.uniqueIdentifier) }
                    if let x = c as? HMService { conditionObjects.append(x.uniqueIdentifier) }
                    if let x = c as? HMAccessory { conditionObjects.append(x.uniqueIdentifier) }
                }
            }
        }
        return SnapTrigger(id: trigger.uniqueIdentifier, name: trigger.name, enabled: trigger.isEnabled,
                           actionSetIDs: trigger.actionSets.map(\.uniqueIdentifier),
                           eventCharacteristicIDs: events, conditionObjectIDs: conditionObjects, conditionText: conditionText)
    }

    /// Collects constant values from a predicate tree. Only reads the expression
    /// properties valid for each expression type: the others raise exceptions.
    private static func collect(_ predicate: NSPredicate, into out: inout [Any]) {
        if let compound = predicate as? NSCompoundPredicate {
            for case let sub as NSPredicate in compound.subpredicates { collect(sub, into: &out) }
        } else if let comparison = predicate as? NSComparisonPredicate {
            collect(comparison.leftExpression, into: &out)
            collect(comparison.rightExpression, into: &out)
        }
    }

    private static func collect(_ expression: NSExpression, into out: inout [Any]) {
        switch expression.expressionType {
        case .constantValue:
            if let v = expression.constantValue {
                if let list = v as? [NSExpression] { list.forEach { collect($0, into: &out) } } else { out.append(v) }
            }
        case .function:
            collect(expression.operand, into: &out)
            expression.arguments?.forEach { collect($0, into: &out) }
        case .aggregate:
            if let list = expression.collection as? [NSExpression] { list.forEach { collect($0, into: &out) } }
        default:
            break
        }
    }

    // MARK: Writing

    private func findSet(_ id: UUID) -> HMActionSet? {
        if let s = home.actionSets.first(where: { $0.uniqueIdentifier == id }) { return s }
        for t in home.triggers { if let s = t.actionSets.first(where: { $0.uniqueIdentifier == id }) { return s } }
        return nil
    }

    private func findCharacteristic(_ id: UUID) -> HMCharacteristic? {
        for a in home.accessories { for s in a.services { for c in s.characteristics where c.uniqueIdentifier == id { return c } } }
        return nil
    }

    private static func characteristicID(of action: HMAction) -> UUID? {
        (action as? HMCharacteristicWriteAction<NSCopying>)?.characteristic.uniqueIdentifier
    }

    func addAction(actionSetID: UUID, characteristicID: UUID, value: ActionValue) async throws -> UUID {
        guard let set = findSet(actionSetID) else { throw HomeKitHomeError.actionSetNotFound }
        guard let characteristic = findCharacteristic(characteristicID) else { throw HomeKitHomeError.characteristicNotFound }
        let action = HMCharacteristicWriteAction(characteristic: characteristic, targetValue: Self.object(for: value))
        try await set.addAction(action)
        guard let added = set.actions.first(where: { Self.characteristicID(of: $0) == characteristicID }) else {
            throw HomeKitHomeError.addedActionNotFound
        }
        return added.uniqueIdentifier
    }

    func removeAction(actionSetID: UUID, actionID: UUID?, characteristicID: UUID) async throws -> Bool {
        guard let set = findSet(actionSetID) else { throw HomeKitHomeError.actionSetNotFound }
        let target = actionID.flatMap { id in set.actions.first { $0.uniqueIdentifier == id } }
            ?? set.actions.first { Self.characteristicID(of: $0) == characteristicID }
        guard let target else { return false }
        try await set.removeAction(target)
        return true
    }
}
