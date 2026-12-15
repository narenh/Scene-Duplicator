//
//  HomeSnapshot.swift
//  Scene Duplicator
//
//  Plain value copy of the parts of a HomeKit home that the device swap reads.
//  No HomeKit import: the planner and executor work only on these types, so
//  they can be tested without a real home.
//

import Foundation

/// A value a scene action writes to a characteristic.
nonisolated enum ActionValue: Codable, Hashable, Sendable, CustomStringConvertible {
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case data(Data)

    var description: String {
        switch self {
        case .bool(let b): return b ? "On" : "Off"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .string(let s): return "\"\(s)\""
        case .data(let d): return "\(d.count) bytes"
        }
    }

    /// The value as a number, when it is one (Bool counts as 0 or 1).
    var numeric: Double? {
        switch self {
        case .bool(let b): return b ? 1 : 0
        case .int(let i): return Double(i)
        case .double(let d): return d
        case .string, .data: return nil
        }
    }

    /// True when both values would make HomeKit write the same thing.
    /// Numbers compare by value, so `.bool(true)`, `.int(1)` and `.double(1)` match.
    func matches(_ other: ActionValue) -> Bool {
        if let a = numeric, let b = other.numeric { return a == b }
        switch (self, other) {
        case (.string(let a), .string(let b)): return a == b
        case (.data(let a), .data(let b)): return a == b
        default: return false
        }
    }
}

/// The kind of value a characteristic takes, from its HomeKit metadata format.
nonisolated enum ValueKind: String, Codable, Hashable, Sendable {
    case bool, integer, float, string, data, unknown

    /// `value` converted to the form a characteristic of this kind takes,
    /// or nil when it can't be converted without changing its meaning.
    func normalize(_ value: ActionValue) -> ActionValue? {
        switch self {
        case .bool:
            switch value {
            case .bool: return value
            case .int(let i) where i == 0 || i == 1: return .bool(i == 1)
            default: return nil
            }
        case .integer:
            switch value {
            case .int: return value
            case .bool(let b): return .int(b ? 1 : 0)
            case .double(let d) where d.rounded() == d && abs(d) < 9.0e15: return .int(Int64(d))
            default: return nil
            }
        case .float:
            switch value {
            case .double: return value
            case .int(let i): return .double(Double(i))
            default: return nil
            }
        case .string:
            if case .string = value { return value }
            return nil
        case .data:
            if case .data = value { return value }
            return nil
        case .unknown:
            return nil
        }
    }
}

nonisolated struct SnapCharacteristic: Codable, Hashable, Sendable {
    var id: UUID
    /// HomeKit characteristic type UUID string.
    var type: String
    var name: String
    var kind: ValueKind
    var writable: Bool
    var minimum: Double?
    var maximum: Double?
}

nonisolated struct SnapService: Codable, Hashable, Sendable {
    var id: UUID
    /// HomeKit service type UUID string.
    var type: String
    var name: String
    var characteristics: [SnapCharacteristic]
}

nonisolated struct SnapAccessory: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var room: String?
    var reachable: Bool
    var services: [SnapService]
}

nonisolated struct SnapAction: Codable, Hashable, Sendable {
    var id: UUID
    /// The characteristic written, or nil for actions that aren't characteristic writes.
    var characteristicID: UUID?
    /// The target value, or nil when it couldn't be read.
    var value: ActionValue?
    /// Short text for actions that aren't characteristic writes.
    var summary: String
}

nonisolated enum ActionSetKind: Codable, Hashable, Sendable {
    /// A scene the user made in the Home app.
    case scene
    /// A Home-provided scene (Good Morning, Good Night, Arrive Home, Leave Home).
    case builtIn
    /// The hidden action set an automation runs.
    case automation
    case other(String)
}

nonisolated struct SnapActionSet: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var kind: ActionSetKind
    /// Names of automations that run this action set.
    var triggerNames: [String]
    var actions: [SnapAction]
}

nonisolated struct SnapTrigger: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var enabled: Bool
    var actionSetIDs: [UUID]
    /// Characteristics the automation's events watch.
    var eventCharacteristicIDs: [UUID]
    /// Characteristics, services and accessories found in the automation's conditions.
    var conditionObjectIDs: [UUID]
    /// The conditions as text, for a fallback search for IDs.
    var conditionText: String?
}

nonisolated struct HomeSnapshot: Codable, Hashable, Sendable {
    var homeName: String
    var accessories: [SnapAccessory]
    var actionSets: [SnapActionSet]
    var triggers: [SnapTrigger]

    func accessory(_ id: UUID) -> SnapAccessory? {
        accessories.first { $0.id == id }
    }

    func actionSet(_ id: UUID) -> SnapActionSet? {
        actionSets.first { $0.id == id }
    }

    struct CharacteristicLocation: Hashable, Sendable {
        var accessory: SnapAccessory
        var service: SnapService
        var characteristic: SnapCharacteristic
    }

    /// Every characteristic in the home, by ID.
    var characteristicIndex: [UUID: CharacteristicLocation] {
        var index: [UUID: CharacteristicLocation] = [:]
        for accessory in accessories {
            for service in accessory.services {
                for characteristic in service.characteristics {
                    index[characteristic.id] = CharacteristicLocation(
                        accessory: accessory, service: service, characteristic: characteristic)
                }
            }
        }
        return index
    }
}
