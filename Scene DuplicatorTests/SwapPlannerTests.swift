//
//  SwapPlannerTests.swift
//  Scene DuplicatorTests
//

import Foundation
import Testing
@testable import Scene_Duplicator

@Suite struct SwapPlannerTests {
    let tub = onOffSwitch("Tub", reachable: false)
    let tub2 = onOffSwitch("Tub 2")
    let lamp = onOffSwitch("Lamp")

    // MARK: Accessory selection

    @Test func sameAccessoryIsRefused() {
        let h = home([tub], [scene("Bath", [write(tub.powerID, .bool(true))])])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub.id)
        #expect(plan.errors == [.sameAccessory])
        #expect(plan.actionSets.isEmpty)
        #expect(!plan.isExecutable)
        #expect(plan.adds.isEmpty)
    }

    @Test func missingAccessoriesAreRefused() {
        let h = home([tub], [])
        #expect(SwapPlanner.plan(h, old: UUID(), new: tub.id).errors == [.oldAccessoryMissing])
        #expect(SwapPlanner.plan(h, old: tub.id, new: UUID()).errors == [.newAccessoryMissing])
        let both = SwapPlanner.plan(h, old: UUID(), new: UUID())
        #expect(both.errors.contains(.oldAccessoryMissing) && both.errors.contains(.newAccessoryMissing))
        #expect(!both.isExecutable)
    }

    // MARK: Scene counts

    @Test func oldAccessoryInNoScenes() {
        let h = home([tub, tub2, lamp], [scene("Evening", [write(lamp.powerID, .bool(true))])])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        #expect(plan.errors.isEmpty)
        #expect(plan.actionSets.isEmpty)
        #expect(plan.adds.isEmpty)
        #expect(!plan.isExecutable, "nothing to do must not offer to execute")
    }

    @Test func oldAccessoryInOneScene() throws {
        let bath = scene("Bath", [write(tub.powerID, .bool(true))])
        let h = home([tub, tub2], [bath])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        #expect(plan.isExecutable)
        #expect(plan.adds == [PlannedAdd(actionSetID: bath.id, characteristicID: tub2.powerID, value: .bool(true))])
        let set = try #require(plan.actionSets.first)
        #expect(set.name == "Bath")
        #expect(set.items.count == 1)
        #expect(set.items[0].oldCharacteristicID == tub.powerID)
        #expect(set.items[0].oldValue == .bool(true))
    }

    @Test func oldAccessoryInManyScenesKeepsEachValue() {
        let on = scene("Bath", [write(tub.powerID, .bool(true))])
        let off = scene("Good Night", kind: .builtIn, [write(tub.powerID, .bool(false)), write(lamp.powerID, .bool(false))])
        let alsoOn = scene("Morning", [write(lamp.powerID, .bool(true)), write(tub.powerID, .bool(true))])
        let unrelated = scene("Movie", [write(lamp.powerID, .bool(false))])
        let h = home([tub, tub2, lamp], [on, off, alsoOn, unrelated])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)

        #expect(plan.isExecutable)
        #expect(Set(plan.adds) == [
            PlannedAdd(actionSetID: on.id, characteristicID: tub2.powerID, value: .bool(true)),
            PlannedAdd(actionSetID: off.id, characteristicID: tub2.powerID, value: .bool(false)),
            PlannedAdd(actionSetID: alsoOn.id, characteristicID: tub2.powerID, value: .bool(true)),
        ])
        #expect(plan.adds.count == 3)
        #expect(!plan.actionSets.contains { $0.actionSetID == unrelated.id })
    }

    @Test func otherAccessoriesAreNeverTouched() {
        let s = scene("Bath", [write(lamp.powerID, .bool(true)), write(tub.powerID, .bool(true)), otherAction()])
        let h = home([tub, tub2, lamp], [s])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        #expect(plan.adds.allSatisfy { $0.characteristicID == tub2.powerID })
        #expect(plan.actionSets[0].items.count == 1, "only old-accessory actions become plan items")
        #expect(plan.actionSets[0].items.allSatisfy { $0.oldCharacteristicID == tub.powerID })
    }

    // MARK: Automations

    @Test func automationOwnedActionSetsBecomeManualItems() throws {
        let owned = scene("", kind: .automation, triggers: ["Bathroom Switch Single Press 2"], [write(tub.powerID, .bool(false))])
        let h = home([tub, tub2], [owned], triggers: [trigger("Bathroom Switch Single Press 2", sets: [owned.id])])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let set = try #require(plan.actionSets.first)
        #expect(set.kind == .automation)
        #expect(set.displayName == "Bathroom Switch Single Press 2")
        #expect(set.items[0].outcome == .manual(newCharacteristicID: tub2.powerID, value: .bool(false)))
        #expect(plan.adds.isEmpty, "automation-owned sets are never written")
        #expect(plan.manualItems.count == 1)
        #expect(plan.manualItems[0].set.actionSetID == owned.id)
        #expect(plan.blockingItemCount == 0, "manual items don't block")
        #expect(!plan.isExecutable, "manual-only plans offer nothing to execute")
        #expect(plan.triggerReferences.isEmpty, "running a set is not a trigger reference")
    }

    @Test func mixedPlanExecutesOnlyScenes() {
        let bath = scene("Bath", [write(tub.powerID, .bool(true))])
        let night = scene("Good Night", kind: .builtIn, [write(tub.powerID, .bool(false))])
        let press = scene("", kind: .automation, triggers: ["Single Press"], [write(tub.powerID, .bool(true))])
        let hold = scene("", kind: .automation, triggers: ["Long Press"], [write(tub.powerID, .bool(false))])
        let plan = SwapPlanner.plan(home([tub, tub2], [bath, night, press, hold]), old: tub.id, new: tub2.id)
        #expect(plan.isExecutable)
        #expect(Set(plan.adds.map(\.actionSetID)) == [bath.id, night.id])
        #expect(Set(plan.manualItems.map(\.set.actionSetID)) == [press.id, hold.id])
        #expect(plan.manualItems.first { $0.set.actionSetID == hold.id }!.item.outcome == .manual(newCharacteristicID: tub2.powerID, value: .bool(false)))
    }

    @Test func automationAlreadyHavingTheActionIsNotManual() {
        let done = scene("", kind: .automation, triggers: ["Press"], [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, tub2], [done]), old: tub.id, new: tub2.id)
        #expect(plan.manualItems.isEmpty)
        #expect(plan.actionSets[0].items[0].outcome == .alreadyPresent(newCharacteristicID: tub2.powerID, value: .bool(true)))
    }

    @Test func automationProblemsStillBlock() {
        // An automation whose action can't be matched still blocks: it needs a look before anything runs.
        let conflict = scene("", kind: .automation, triggers: ["Press"], [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(false))])
        let bath = scene("Bath", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, tub2], [conflict, bath]), old: tub.id, new: tub2.id)
        #expect(!plan.isExecutable)
        #expect(plan.blockingItemCount == 1)
    }

    @Test func scenesSortBeforeAutomations() {
        let auto = scene("", kind: .automation, triggers: ["Alpha"], [write(tub.powerID, .bool(true))])
        let built = scene("Good Morning", kind: .builtIn, [write(tub.powerID, .bool(true))])
        let user = scene("Zed", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, tub2], [auto, built, user]), old: tub.id, new: tub2.id)
        #expect(plan.actionSets.map(\.actionSetID) == [user.id, built.id, auto.id])
    }

    @Test func triggerEventsAndConditionsAreFlagged() {
        let event = trigger("When Tub turns on", events: [tub.powerID])
        let condition = trigger("Only if Tub off", conditions: [tub.powerID])
        let byAccessory = trigger("Accessory condition", conditions: [tub.id])
        let byService = trigger("Service condition", conditions: [tub.services[1].id])
        let byText = trigger("Text condition", text: "characteristic == <\(tub.powerID.uuidString.lowercased())>")
        let otherDevice = trigger("Lamp", events: [lamp.powerID], conditions: [lamp.powerID], text: lamp.powerID.uuidString)
        let newDevice = trigger("Tub 2 event", events: [tub2.powerID])
        let h = home([tub, tub2, lamp], [], triggers: [event, condition, byAccessory, byService, byText, otherDevice, newDevice])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)

        let names = Set(plan.triggerReferences.map(\.name))
        #expect(names == ["When Tub turns on", "Only if Tub off", "Accessory condition", "Service condition", "Text condition"])
        let e = plan.triggerReferences.first { $0.name == "When Tub turns on" }!
        #expect(e.inEvents && !e.inConditions)
        let c = plan.triggerReferences.first { $0.name == "Only if Tub off" }!
        #expect(!c.inEvents && c.inConditions)
    }

    @Test func triggerReferencesDoNotBlockExecution() {
        let s = scene("Bath", [write(tub.powerID, .bool(true))])
        let h = home([tub, tub2], [s], triggers: [trigger("When Tub turns on", events: [tub.powerID])])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        #expect(plan.isExecutable)
        #expect(plan.triggerReferences.count == 1)
    }

    // MARK: Matching

    @Test func multipleSameTypeServicesMapByPosition() throws {
        let oldA = power(), oldB = power(), newA = power(), newB = power()
        let old = accessory("Old double", [infoService(), service(name: "Left", [oldA]), service(name: "Right", [oldB])])
        let new = accessory("New double", [infoService(), service(name: "L", [newA]), service(name: "R", [newB])])
        let s = scene("Bath", [write(oldB.id, .bool(false)), write(oldA.id, .bool(true))])
        let plan = SwapPlanner.plan(home([old, new], [s]), old: old.id, new: new.id)
        #expect(plan.isExecutable)
        #expect(Set(plan.adds) == [
            PlannedAdd(actionSetID: s.id, characteristicID: newA.id, value: .bool(true)),
            PlannedAdd(actionSetID: s.id, characteristicID: newB.id, value: .bool(false)),
        ])
        // Items come out in the accessory's service order, not the scene's.
        #expect(plan.actionSets[0].items.map(\.oldCharacteristicID) == [oldA.id, oldB.id])
    }

    @Test func differentCountOfSameTypeServicesBlocks() {
        let oldA = power(), oldB = power()
        let old = accessory("Old double", [service([oldA]), service([oldB])])
        let new = onOffSwitch("New single")
        let s = scene("Bath", [write(oldA.id, .bool(true))])
        let plan = SwapPlanner.plan(home([old, new], [s]), old: old.id, new: new.id)
        #expect(!plan.isExecutable)
        #expect(plan.adds.isEmpty)
        guard case .blocked(.ambiguousService(_, 2, 1)) = plan.actionSets[0].items[0].outcome else {
            Issue.record("expected ambiguousService, got \(plan.actionSets[0].items[0].outcome)"); return
        }
    }

    @Test func missingServiceOnNewBlocks() {
        let outlet = accessory("Outlet", [service(T.outletService, name: "Outlet", [power()])])
        let s = scene("Bath", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, outlet], [s]), old: tub.id, new: outlet.id)
        #expect(!plan.isExecutable)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.noMatchingService(serviceType: T.switchService)))
    }

    @Test func missingCharacteristicOnNewBlocks() {
        let oldBulb = accessory("Old bulb", [service(T.lightbulbService, name: "Bulb", [power(), brightness()])])
        let newBulb = accessory("On/off bulb", [service(T.lightbulbService, name: "Bulb", [power()])])
        let s = scene("Bath", [
            write(oldBulb.characteristic(T.powerState, service: T.lightbulbService).id, .bool(true)),
            write(oldBulb.characteristic(T.brightness, service: T.lightbulbService).id, .int(40)),
        ])
        let plan = SwapPlanner.plan(home([oldBulb, newBulb], [s]), old: oldBulb.id, new: newBulb.id)
        #expect(!plan.isExecutable, "one blocked item blocks the whole run")
        #expect(plan.adds.count == 1)
        #expect(plan.blockingItemCount == 1)
        #expect(plan.actionSets[0].items.contains { $0.outcome == .blocked(.noMatchingCharacteristic(characteristicType: T.brightness)) })
    }

    @Test func duplicateCharacteristicTypeOnNewBlocks() {
        let weird = accessory("Weird", [service([power(), power()])])
        let s = scene("Bath", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, weird], [s]), old: tub.id, new: weird.id)
        #expect(!plan.isExecutable)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.ambiguousCharacteristic(characteristicType: T.powerState)))
    }

    @Test func valueKindMismatchBlocks() {
        let intPower = accessory("Int power", [service([power(kind: .integer)])])
        let s = scene("Bath", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, intPower], [s]), old: tub.id, new: intPower.id)
        #expect(!plan.isExecutable)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.typeMismatch(old: .bool, new: .integer)))
    }

    @Test func unknownKindBlocks() {
        let odd = accessory("Odd", [service([power(kind: .unknown)])])
        let s = scene("Bath", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, odd], [s]), old: tub.id, new: odd.id)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.unknownValueKind))
    }

    @Test func unreadableOldValueBlocks() {
        let s = scene("Bath", [write(tub.powerID, nil)])
        let plan = SwapPlanner.plan(home([tub, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(!plan.isExecutable)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.unreadableValue))
    }

    @Test func unconvertibleValueBlocks() {
        let s = scene("Bath", [write(tub.powerID, .int(2))])
        let plan = SwapPlanner.plan(home([tub, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.valueNotConvertible(.int(2), .bool)))
        let s2 = scene("Bath", [write(tub.powerID, .string("on"))])
        let plan2 = SwapPlanner.plan(home([tub, tub2], [s2]), old: tub.id, new: tub2.id)
        #expect(plan2.actionSets[0].items[0].outcome == .blocked(.valueNotConvertible(.string("on"), .bool)))
    }

    @Test func integerBoolFromHomeKitIsNormalizedToBool() {
        // HomeKit can hand back a power state as a plain NSNumber 1 rather than a CFBoolean.
        let s = scene("Bath", [write(tub.powerID, .int(1)), ])
        let plan = SwapPlanner.plan(home([tub, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(plan.adds == [PlannedAdd(actionSetID: s.id, characteristicID: tub2.powerID, value: .bool(true))])
    }

    @Test func notWritableBlocks() {
        let readOnly = accessory("Read only", [service([power(writable: false)])])
        let s = scene("Bath", [write(tub.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, readOnly], [s]), old: tub.id, new: readOnly.id)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.notWritable))
    }

    @Test func outOfRangeBlocks() {
        let oldBulb = accessory("Old", [service(T.lightbulbService, [brightness(max: 100)])])
        let newBulb = accessory("New", [service(T.lightbulbService, [brightness(max: 50)])])
        let s = scene("Bath", [write(oldBulb.characteristic(T.brightness, service: T.lightbulbService).id, .int(80))])
        let plan = SwapPlanner.plan(home([oldBulb, newBulb], [s]), old: oldBulb.id, new: newBulb.id)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.outOfRange(.int(80))))
    }

    // MARK: Any accessory type

    @Test func colorBulbCopiesEveryCharacteristic() {
        let old = colorBulb("Old bulb"), new = colorBulb("New bulb")
        let c = { (a: SnapAccessory, t: String) in a.characteristic(t, service: T.lightbulbService).id }
        let s = scene("Reading", [
            write(c(old, T.powerState), .bool(true)),
            write(c(old, T.brightness), .int(65)),
            write(c(old, T.hue), .double(212.5)),
            write(c(old, T.saturation), .int(40)),        // HomeKit may hand back a whole float as an integer
            write(c(old, T.colorTemperature), .int(370)),
        ])
        let plan = SwapPlanner.plan(home([old, new], [s]), old: old.id, new: new.id)
        #expect(plan.isExecutable)
        #expect(Set(plan.adds) == [
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.powerState), value: .bool(true)),
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.brightness), value: .int(65)),
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.hue), value: .double(212.5)),
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.saturation), value: .double(40)),
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.colorTemperature), value: .int(370)),
        ])
        #expect(plan.adds.count == 5)
    }

    @Test func colorBulbOnlyCopiesWhatTheSceneSets() {
        let old = colorBulb("Old"), new = colorBulb("New")
        let s = scene("Off", [write(old.characteristic(T.powerState, service: T.lightbulbService).id, .bool(false))])
        let plan = SwapPlanner.plan(home([old, new], [s]), old: old.id, new: new.id)
        #expect(plan.adds == [PlannedAdd(actionSetID: s.id, characteristicID: new.characteristic(T.powerState, service: T.lightbulbService).id, value: .bool(false))])
    }

    @Test func thermostatCopiesFloatAndModeValues() {
        let old = thermostat("Old"), new = thermostat("New")
        let c = { (a: SnapAccessory, t: String) in a.characteristic(t, service: T.thermostatService).id }
        let s = scene("Away", [write(c(old, T.targetTemperature), .double(17.5)), write(c(old, T.targetHeatingCooling), .int(1))])
        let plan = SwapPlanner.plan(home([old, new], [s]), old: old.id, new: new.id)
        #expect(plan.isExecutable)
        #expect(Set(plan.adds) == [
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.targetTemperature), value: .double(17.5)),
            PlannedAdd(actionSetID: s.id, characteristicID: c(new, T.targetHeatingCooling), value: .int(1)),
        ])
    }

    @Test func thermostatOutOfNewRangeBlocks() {
        let old = thermostat("Old")
        let new = accessory("Narrow", [service(T.thermostatService, [
            characteristic(T.targetTemperature, "Target Temperature", .float, min: 18, max: 30),
            characteristic(T.targetHeatingCooling, "Target Mode", .integer, min: 0, max: 3),
        ])])
        let s = scene("Away", [write(old.characteristic(T.targetTemperature, service: T.thermostatService).id, .double(12))])
        let plan = SwapPlanner.plan(home([old, new], [s]), old: old.id, new: new.id)
        #expect(plan.actionSets[0].items[0].outcome == .blocked(.outOfRange(.double(12))))
    }

    @Test func multiServiceAccessoryMapsEachServiceSeparately() {
        let old = fanLight("Old fan"), new = fanLight("New fan")
        let fan = { (a: SnapAccessory, t: String) in a.characteristic(t, service: T.fanService).id }
        let light = { (a: SnapAccessory, t: String) in a.characteristic(t, service: T.lightbulbService).id }
        let cozy = scene("Cozy", [write(fan(old, T.active), .int(1)), write(fan(old, T.rotationSpeed), .double(25)),
                                 write(light(old, T.powerState), .bool(true)), write(light(old, T.brightness), .int(30))])
        let auto = scene("", kind: .automation, triggers: ["Bedtime"], [write(light(old, T.powerState), .bool(false))])
        let plan = SwapPlanner.plan(home([old, new], [cozy, auto]), old: old.id, new: new.id)
        #expect(plan.isExecutable)
        #expect(Set(plan.adds) == [
            PlannedAdd(actionSetID: cozy.id, characteristicID: fan(new, T.active), value: .int(1)),
            PlannedAdd(actionSetID: cozy.id, characteristicID: fan(new, T.rotationSpeed), value: .double(25)),
            PlannedAdd(actionSetID: cozy.id, characteristicID: light(new, T.powerState), value: .bool(true)),
            PlannedAdd(actionSetID: cozy.id, characteristicID: light(new, T.brightness), value: .int(30)),
        ])
        #expect(plan.manualItems.map(\.item.outcome) == [.manual(newCharacteristicID: light(new, T.powerState), value: .bool(false))])
        // Items follow the accessory's service order: fan first, then light.
        #expect(plan.actionSets.first { $0.actionSetID == cozy.id }!.items.map(\.characteristicName) == ["Active", "Speed", "Power State", "Brightness"])
    }

    @Test func multiServiceToDeviceMissingOneServiceBlocksOnlyThoseItems() {
        let old = fanLight("Old fan")
        let lightOnly = accessory("Light only", [service(T.lightbulbService, [power(), brightness()])])
        let s = scene("Cozy", [write(old.characteristic(T.active, service: T.fanService).id, .int(1)),
                              write(old.characteristic(T.powerState, service: T.lightbulbService).id, .bool(true))])
        let plan = SwapPlanner.plan(home([old, lightOnly], [s]), old: old.id, new: lightOnly.id)
        #expect(!plan.isExecutable)
        #expect(plan.blockingItemCount == 1)
        #expect(plan.adds.count == 1)
    }

    @Test func dissimilarDevicesAreAllBlocked() {
        let bulb = colorBulb("Bulb"), heat = thermostat("Heat")
        let s = scene("Reading", [write(bulb.characteristic(T.powerState, service: T.lightbulbService).id, .bool(true)),
                                 write(bulb.characteristic(T.hue, service: T.lightbulbService).id, .double(10))])
        let plan = SwapPlanner.plan(home([bulb, heat], [s]), old: bulb.id, new: heat.id)
        #expect(plan.adds.isEmpty)
        #expect(plan.blockingItemCount == 2)
        #expect(!plan.isExecutable)
    }

    // MARK: Existing actions on the new accessory

    @Test func identicalExistingActionIsSkipped() {
        let s = scene("Bath", [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(plan.actionSets[0].items[0].outcome == .alreadyPresent(newCharacteristicID: tub2.powerID, value: .bool(true)))
        #expect(plan.adds.isEmpty)
        #expect(!plan.isExecutable, "nothing left to add")
    }

    @Test func identicalExistingActionWithDifferentEncodingIsSkipped() {
        let s = scene("Bath", [write(tub.powerID, .bool(true)), write(tub2.powerID, .int(1))])
        let plan = SwapPlanner.plan(home([tub, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(plan.actionSets[0].items[0].outcome == .alreadyPresent(newCharacteristicID: tub2.powerID, value: .bool(true)))
    }

    @Test func skipsMixWithAdds() {
        let done = scene("Bath", [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(true))])
        let todo = scene("Night", [write(tub.powerID, .bool(false))])
        let plan = SwapPlanner.plan(home([tub, tub2], [done, todo]), old: tub.id, new: tub2.id)
        #expect(plan.isExecutable)
        #expect(plan.adds == [PlannedAdd(actionSetID: todo.id, characteristicID: tub2.powerID, value: .bool(false))])
    }

    @Test func conflictingExistingActionBlocks() {
        let s = scene("Bath", [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(false))])
        let ok = scene("Night", [write(tub.powerID, .bool(false))])
        let plan = SwapPlanner.plan(home([tub, tub2], [s, ok]), old: tub.id, new: tub2.id)
        #expect(!plan.isExecutable, "a conflict anywhere stops the whole run")
        let item = plan.actionSets.first { $0.actionSetID == s.id }!.items[0]
        #expect(item.outcome == .conflict(newCharacteristicID: tub2.powerID, existing: .bool(false)))
    }

    @Test func unreadableExistingActionIsAConflict() {
        let s = scene("Bath", [write(tub.powerID, .bool(true)), write(tub2.powerID, nil)])
        let plan = SwapPlanner.plan(home([tub, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(plan.actionSets[0].items[0].outcome == .conflict(newCharacteristicID: tub2.powerID, existing: nil))
    }

    // MARK: Names

    @Test func duplicateAndUnicodeNamesStayDistinct() {
        let a = scene("Baño 🛁", [write(tub.powerID, .bool(true))])
        let b = scene("Baño 🛁", [write(tub.powerID, .bool(false))])
        let c = scene("", [write(tub.powerID, .bool(true))])
        let twin = onOffSwitch("Tub")  // a second accessory with the same name
        let plan = SwapPlanner.plan(home([tub, twin, tub2], [a, b, c]), old: tub.id, new: tub2.id)
        #expect(plan.isExecutable)
        #expect(plan.actionSets.count == 3)
        #expect(Set(plan.adds.map(\.actionSetID)) == [a.id, b.id, c.id])
        #expect(Set(plan.adds.map(\.characteristicID)) == [tub2.powerID])
        let byID = Dictionary(uniqueKeysWithValues: plan.adds.map { ($0.actionSetID, $0.value) })
        #expect(byID[a.id] == .bool(true))
        #expect(byID[b.id] == .bool(false))
    }

    @Test func sameNamedAccessoryIsNotTheOldOne() {
        let twin = onOffSwitch("Tub")
        let s = scene("Bath", [write(twin.powerID, .bool(true))])
        let plan = SwapPlanner.plan(home([tub, twin, tub2], [s]), old: tub.id, new: tub2.id)
        #expect(plan.actionSets.isEmpty)
    }

    @Test func planIsDeterministic() {
        let sets = (0..<12).map { i in scene("Scene \(i)", [write(tub.powerID, .bool(i.isMultiple(of: 2)))]) }
        let h = home([tub, tub2], sets)
        let a = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let b = SwapPlanner.plan(HomeSnapshot(homeName: h.homeName, accessories: h.accessories, actionSets: h.actionSets.reversed(), triggers: []), old: tub.id, new: tub2.id)
        #expect(a == b)
        #expect(a.actionSets.map(\.name) == (0..<12).map { "Scene \($0)" }.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    // MARK: Values

    @Test func valueMatching() {
        #expect(ActionValue.bool(true).matches(.int(1)))
        #expect(ActionValue.int(1).matches(.double(1)))
        #expect(!ActionValue.bool(true).matches(.bool(false)))
        #expect(!ActionValue.int(1).matches(.string("1")))
        #expect(ActionValue.string("a").matches(.string("a")))
        #expect(ActionValue.data(Data([1])).matches(.data(Data([1]))))
    }

    @Test func normalization() {
        #expect(ValueKind.bool.normalize(.int(0)) == .bool(false))
        #expect(ValueKind.bool.normalize(.double(1)) == nil)
        #expect(ValueKind.integer.normalize(.double(40)) == .int(40))
        #expect(ValueKind.integer.normalize(.double(40.5)) == nil)
        #expect(ValueKind.float.normalize(.int(3)) == .double(3))
        #expect(ValueKind.unknown.normalize(.bool(true)) == nil)
    }
}
