//
//  Fixtures.swift
//  Scene DuplicatorTests
//

import Foundation
@testable import Scene_Duplicator

// HomeKit type UUIDs, written out so tests don't need HomeKit.
enum T {
    static let switchService = "00000049-0000-1000-8000-0026BB765291"
    static let lightbulbService = "00000043-0000-1000-8000-0026BB765291"
    static let outletService = "00000047-0000-1000-8000-0026BB765291"
    static let infoService = "0000003E-0000-1000-8000-0026BB765291"
    static let powerState = "00000025-0000-1000-8000-0026BB765291"
    static let brightness = "00000008-0000-1000-8000-0026BB765291"
    static let name = "00000023-0000-1000-8000-0026BB765291"
    static let hue = "00000013-0000-1000-8000-0026BB765291"
    static let saturation = "0000002F-0000-1000-8000-0026BB765291"
    static let colorTemperature = "000000CE-0000-1000-8000-0026BB765291"
    static let thermostatService = "0000004A-0000-1000-8000-0026BB765291"
    static let targetTemperature = "00000035-0000-1000-8000-0026BB765291"
    static let targetHeatingCooling = "00000033-0000-1000-8000-0026BB765291"
    static let fanService = "000000B7-0000-1000-8000-0026BB765291"
    static let active = "000000B0-0000-1000-8000-0026BB765291"
    static let rotationSpeed = "00000029-0000-1000-8000-0026BB765291"
}

func characteristic(_ type: String, _ name: String, _ kind: ValueKind, min: Double? = nil, max: Double? = nil) -> SnapCharacteristic {
    SnapCharacteristic(id: UUID(), type: type, name: name, kind: kind, writable: true, minimum: min, maximum: max)
}

/// A colour bulb: power, brightness, hue, saturation, colour temperature.
func colorBulb(_ name: String) -> SnapAccessory {
    accessory(name, [infoService(), service(T.lightbulbService, name: "Light", [
        power(), brightness(),
        characteristic(T.hue, "Hue", .float, min: 0, max: 360),
        characteristic(T.saturation, "Saturation", .float, min: 0, max: 100),
        characteristic(T.colorTemperature, "Color Temperature", .integer, min: 140, max: 500),
    ])])
}

func thermostat(_ name: String) -> SnapAccessory {
    accessory(name, [infoService(), service(T.thermostatService, name: "Thermostat", [
        characteristic(T.targetTemperature, "Target Temperature", .float, min: 10, max: 38),
        characteristic(T.targetHeatingCooling, "Target Mode", .integer, min: 0, max: 3),
    ])])
}

/// A ceiling fan with a light: two different services.
func fanLight(_ name: String) -> SnapAccessory {
    accessory(name, [infoService(),
        service(T.fanService, name: "Fan", [characteristic(T.active, "Active", .integer, min: 0, max: 1),
                                            characteristic(T.rotationSpeed, "Speed", .float, min: 0, max: 100)]),
        service(T.lightbulbService, name: "Light", [power(), brightness()]),
    ])
}

func power(_ id: UUID = UUID(), kind: ValueKind = .bool, writable: Bool = true) -> SnapCharacteristic {
    SnapCharacteristic(id: id, type: T.powerState, name: "Power State", kind: kind, writable: writable, minimum: nil, maximum: nil)
}

func brightness(_ id: UUID = UUID(), min: Double? = 0, max: Double? = 100) -> SnapCharacteristic {
    SnapCharacteristic(id: id, type: T.brightness, name: "Brightness", kind: .integer, writable: true, minimum: min, maximum: max)
}

func nameCharacteristic() -> SnapCharacteristic {
    SnapCharacteristic(id: UUID(), type: T.name, name: "Name", kind: .string, writable: false, minimum: nil, maximum: nil)
}

func service(_ type: String = T.switchService, name: String = "Switch", _ characteristics: [SnapCharacteristic]) -> SnapService {
    SnapService(id: UUID(), type: type, name: name, characteristics: characteristics)
}

func service(_ characteristics: [SnapCharacteristic]) -> SnapService {
    service(T.switchService, name: "Switch", characteristics)
}

func service(name: String, _ characteristics: [SnapCharacteristic]) -> SnapService {
    service(T.switchService, name: name, characteristics)
}

func infoService() -> SnapService {
    service(T.infoService, name: "Accessory Information", [nameCharacteristic()])
}

func accessory(_ name: String, _ services: [SnapService], reachable: Bool = true) -> SnapAccessory {
    SnapAccessory(id: UUID(), name: name, room: "Bathroom", reachable: reachable, services: services)
}

/// A plain on/off switch, with an information service first like real accessories.
func onOffSwitch(_ name: String, reachable: Bool = true) -> SnapAccessory {
    accessory(name, [infoService(), service([power()])], reachable: reachable)
}

extension SnapAccessory {
    /// The first characteristic of `type` in services of `serviceType`, at service position `n`.
    func characteristic(_ type: String, service serviceType: String = T.switchService, n: Int = 0) -> SnapCharacteristic {
        services.filter { $0.type == serviceType }[n].characteristics.first { $0.type == type }!
    }
    var powerID: UUID { characteristic(T.powerState).id }
}

func write(_ characteristicID: UUID, _ value: ActionValue?) -> SnapAction {
    SnapAction(id: UUID(), characteristicID: characteristicID, value: value, summary: "")
}

func otherAction(_ summary: String = "Play music") -> SnapAction {
    SnapAction(id: UUID(), characteristicID: nil, value: nil, summary: summary)
}

func scene(_ name: String, kind: ActionSetKind = .scene, triggers: [String] = [], _ actions: [SnapAction]) -> SnapActionSet {
    SnapActionSet(id: UUID(), name: name, kind: kind, triggerNames: triggers, actions: actions)
}

func home(_ accessories: [SnapAccessory], _ sets: [SnapActionSet], triggers: [SnapTrigger] = []) -> HomeSnapshot {
    HomeSnapshot(homeName: "Home", accessories: accessories, actionSets: sets, triggers: triggers)
}

func trigger(_ name: String, sets: [UUID] = [], events: [UUID] = [], conditions: [UUID] = [], text: String? = nil) -> SnapTrigger {
    SnapTrigger(id: UUID(), name: name, enabled: true, actionSetIDs: sets, eventCharacteristicIDs: events,
                conditionObjectIDs: conditions, conditionText: text)
}
