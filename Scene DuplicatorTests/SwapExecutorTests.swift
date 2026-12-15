//
//  SwapExecutorTests.swift
//  Scene DuplicatorTests
//

import Foundation
import Testing
@testable import Scene_Duplicator

struct FakeError: Error, CustomStringConvertible {
    var description: String
}

/// An in-memory home that behaves like HomeKit for adds and removes, with failure injection.
final class FakeHome: HomeWriting {
    var home: HomeSnapshot
    var addCalls = 0
    var log: [String] = []
    /// Zero-based add call that throws.
    var failAddAt: Int?
    /// Zero-based add call that never answers.
    var hangAddAt: Int?
    /// Zero-based add call that lands, then never answers (a timeout after HomeKit wrote it).
    var landThenHangAt: Int?
    /// Characteristic IDs whose removal throws.
    var failRemoveFor: Set<UUID> = []
    /// Value written instead of the requested one, to simulate a bad write.
    var corruptValue: ActionValue?
    var failSnapshotAfterAdds = false
    /// Runs before each add; tests use it to check ordering or change the home mid-run.
    var beforeAdd: ((Int) -> Void)?

    init(_ home: HomeSnapshot) { self.home = home }

    /// Writes the executor made to automation-owned sets. Must stay empty.
    var automationWrites = 0

    func snapshot() async throws -> HomeSnapshot {
        if failSnapshotAfterAdds && addCalls > 0 { throw FakeError(description: "snapshot failed") }
        return home
    }

    func addAction(actionSetID: UUID, characteristicID: UUID, value: ActionValue) async throws -> UUID {
        let n = addCalls
        addCalls += 1
        beforeAdd?(n)
        log.append("add \(n)")
        if n == failAddAt { throw FakeError(description: "add \(n) failed") }
        if n == hangAddAt { try await Task.sleep(for: .seconds(3600)); throw CancellationError() }
        guard let i = home.actionSets.firstIndex(where: { $0.id == actionSetID }) else { throw FakeError(description: "no set") }
        if home.actionSets[i].kind == .automation {
            // What real HomeKit does for third-party apps.
            automationWrites += 1
            throw FakeError(description: "Missing entitlement for API")
        }
        if home.actionSets[i].actions.contains(where: { $0.characteristicID == characteristicID }) {
            throw FakeError(description: "duplicate action")  // HomeKit refuses two actions on one characteristic
        }
        let id = UUID()
        home.actionSets[i].actions.append(SnapAction(id: id, characteristicID: characteristicID, value: corruptValue ?? value, summary: ""))
        if n == landThenHangAt { try await Task.sleep(for: .seconds(3600)); throw CancellationError() }
        return id
    }

    func removeAction(actionSetID: UUID, actionID: UUID?, characteristicID: UUID) async throws -> Bool {
        log.append("remove \(characteristicID.uuidString.prefix(4))")
        if failRemoveFor.contains(characteristicID) { throw FakeError(description: "remove failed") }
        guard let i = home.actionSets.firstIndex(where: { $0.id == actionSetID }) else { throw FakeError(description: "no set") }
        if let actionID, let j = home.actionSets[i].actions.firstIndex(where: { $0.id == actionID }) {
            home.actionSets[i].actions.remove(at: j); return true
        }
        if let j = home.actionSets[i].actions.firstIndex(where: { $0.characteristicID == characteristicID }) {
            home.actionSets[i].actions.remove(at: j); return true
        }
        return false
    }
}

final class MemoryStore: RecordStoring {
    var saved: [SwapRecord] = []
    var failSave = false
    var failSecondSave = false

    func save(_ record: SwapRecord) throws -> URL {
        if failSave || (failSecondSave && !saved.isEmpty) { throw FakeError(description: "disk full") }
        saved.append(record)
        return URL(filePath: "/tmp/\(record.id).json")
    }
    func load(_ url: URL) throws -> SwapRecord { saved.last! }
    func list() throws -> [URL] { [] }
}

@MainActor @Suite struct SwapExecutorTests {
    let tub = onOffSwitch("Tub", reachable: false)
    let tub2 = onOffSwitch("Tub 2")
    let lamp = onOffSwitch("Lamp")

    /// Four scenes with Tub, an automation-owned set with Tub, a scene without, and a Tub-triggered automation.
    func fixture() -> HomeSnapshot {
        home([tub, tub2, lamp], [
            scene("A", [write(tub.powerID, .bool(true)), write(lamp.powerID, .bool(true))]),
            scene("B", [write(tub.powerID, .bool(false)), otherAction()]),
            scene("C", [write(tub.powerID, .bool(true))]),
            scene("D", kind: .builtIn, [write(tub.powerID, .bool(true))]),
            scene("", kind: .automation, triggers: ["Sunset"], [write(tub.powerID, .bool(true))]),
            scene("Lamp only", [write(lamp.powerID, .bool(false))]),
        ], triggers: [trigger("When Tub turns on", events: [tub.powerID])])
    }

    func newActions(_ h: HomeSnapshot) -> [UUID: ActionValue?] {
        var out: [UUID: ActionValue?] = [:]
        for s in h.actionSets { for a in s.actions where a.characteristicID == tub2.powerID { out[s.id] = a.value } }
        return out
    }

    @Test func successAddsEveryActionAndVerifies() async throws {
        let h = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        #expect(plan.adds.count == 4)
        fake.beforeAdd = { _ in #expect(store.saved.count == 1, "record must be saved before any write") }

        let report = await SwapExecutor(writer: fake, store: store).run(plan)

        #expect(report.status == .completed)
        #expect(report.added.count == 4)
        #expect(report.rollback.isEmpty)
        #expect(report.verification.count == 5, "the automation set is checked as unchanged too")
        #expect(report.verification.allSatisfy { $0.ok })
        #expect(report.otherChanges.isEmpty)
        let byName = Dictionary(uniqueKeysWithValues: fake.home.actionSets.map { ($0.name + $0.triggerNames.joined(), $0) })
        #expect(newActions(fake.home)[byName["A"]!.id] == .bool(true))
        #expect(newActions(fake.home)[byName["B"]!.id] == .bool(false))
        #expect(newActions(fake.home)[byName["C"]!.id] == .bool(true))
        #expect(newActions(fake.home)[byName["D"]!.id] == .bool(true))
        #expect(newActions(fake.home)[byName["Sunset"]!.id] == nil, "automation-owned set left for the user")
        #expect(fake.automationWrites == 0)
        #expect(store.saved[1].expectedActions.contains { $0.actionSetID == byName["Sunset"]!.id && $0.manual == true })
        #expect(newActions(fake.home)[byName["Lamp only"]!.id] == nil)
        // Old accessory's actions are left alone.
        for s in h.actionSets {
            let now = fake.home.actionSet(s.id)!
            #expect(s.actions.allSatisfy(now.actions.contains), "nothing removed from \(s.name)")
        }
        // Record: saved before and updated after.
        #expect(store.saved.count == 2)
        #expect(store.saved[0].outcome == .pending)
        #expect(store.saved[1].outcome == .completed(verified: true))
        #expect(store.saved[1].finishedAt != nil)
    }

    @Test func runAgainAfterSuccessHasNothingToDo() async {
        let h = fixture()
        let fake = FakeHome(h)
        _ = await SwapExecutor(writer: fake, store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        let again = SwapPlanner.plan(fake.home, old: tub.id, new: tub2.id)
        #expect(again.adds.isEmpty)
        #expect(!again.isExecutable)
        for set in again.actionSets {
            for item in set.items {
                switch item.outcome {
                case .alreadyPresent: #expect(set.kind != .automation)
                case .manual: #expect(set.kind == .automation)
                default: Issue.record("\(item.outcome)")
                }
            }
        }
    }

    @Test func refusesUnexecutablePlanWithoutWriting() async {
        let h = home([tub, tub2], [scene("A", [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(false))])])
        let fake = FakeHome(h), store = MemoryStore()
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        guard case .refused = report.status else { Issue.record("\(report.status)"); return }
        #expect(fake.addCalls == 0)
        #expect(store.saved.isEmpty)
        #expect(fake.home == h)
    }

    @Test func refusesWhenHomeChangedSincePreview() async {
        let h = fixture()
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        var changed = h
        changed.actionSets[2].actions[0].value = .bool(false)  // someone edited scene C
        let fake = FakeHome(changed), store = MemoryStore()
        let report = await SwapExecutor(writer: fake, store: store).run(plan)
        #expect(report.status == .refused("Home changed since preview"))
        #expect(fake.addCalls == 0)
        #expect(store.saved.isEmpty)
        #expect(fake.home == changed)
    }

    @Test func refusesWhenBackupFails() async {
        let h = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        store.failSave = true
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        guard case .refused(let why) = report.status else { Issue.record("\(report.status)"); return }
        #expect(why.hasPrefix("Backup failed"))
        #expect(fake.addCalls == 0)
        #expect(fake.home == h)
    }

    @Test func refusesWhenHomeCantBeRead() async {
        final class Unreadable: HomeWriting {
            func snapshot() async throws -> HomeSnapshot { throw FakeError(description: "nope") }
            func addAction(actionSetID: UUID, characteristicID: UUID, value: ActionValue) async throws -> UUID { Issue.record("wrote"); return UUID() }
            func removeAction(actionSetID: UUID, actionID: UUID?, characteristicID: UUID) async throws -> Bool { Issue.record("wrote"); return false }
        }
        let h = fixture()
        let report = await SwapExecutor(writer: Unreadable(), store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        guard case .refused = report.status else { Issue.record("\(report.status)"); return }
    }

    @Test func failureMidwayRollsBackEverything() async {
        let h = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        fake.failAddAt = 2
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let report = await SwapExecutor(writer: fake, store: store).run(plan)

        #expect(report.status == .failedRolledBack)
        #expect(report.added == Array(plan.adds.prefix(2)))
        #expect(report.failedAdd == plan.adds[2])
        #expect(report.failure == "add 2 failed")
        // The failed one first (nothing to remove), then the two that landed, newest first.
        #expect(report.rollback.map(\.add) == [plan.adds[2], plan.adds[1], plan.adds[0]])
        #expect(report.rollback[0].removed == false && report.rollback[0].error == nil)
        #expect(report.rollback[1].removed && report.rollback[2].removed)
        #expect(fake.home == h, "home is exactly as it was")
        #expect(report.verification.allSatisfy { $0.ok })
        #expect(fake.addCalls == 3, "no adds after the failure")
        #expect(store.saved.last?.outcome == .failedRolledBack)
    }

    @Test func failureOnFirstAddLeavesHomeUntouched() async {
        let h = fixture()
        let fake = FakeHome(h)
        fake.failAddAt = 0
        let report = await SwapExecutor(writer: fake, store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .failedRolledBack)
        #expect(report.added.isEmpty)
        #expect(fake.home == h)
    }

    @Test func rollbackFailureIsReported() async {
        let h = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        fake.failAddAt = 3
        fake.failRemoveFor = [tub2.powerID]
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let report = await SwapExecutor(writer: fake, store: store).run(plan)

        #expect(report.status == .failedRollbackIncomplete)
        #expect(report.rollback.count == 4)
        #expect(report.rollback.allSatisfy { $0.error == "remove failed" })
        // The read-back shows the three actions still in place.
        let leftovers = report.verification.filter { !$0.ok }
        #expect(leftovers.count == 3)
        #expect(leftovers.allSatisfy { $0.problems.contains { $0.hasPrefix("Unexpected: Tub 2") } })
        #expect(store.saved.last?.outcome == .failedRollbackIncomplete)
    }

    @Test func partialRollbackFailureStillUndoesTheRest() async {
        // Two different accessories' characteristics: removal fails for one only.
        let oldBulb = colorBulb("Old"), newBulb = colorBulb("New")
        let p = { (a: SnapAccessory) in a.characteristic(T.powerState, service: T.lightbulbService).id }
        let b = { (a: SnapAccessory) in a.characteristic(T.brightness, service: T.lightbulbService).id }
        let h = home([oldBulb, newBulb], [
            scene("A", [write(p(oldBulb), .bool(true)), write(b(oldBulb), .int(50))]),
            scene("B", [write(p(oldBulb), .bool(false))]),
        ])
        let fake = FakeHome(h)
        let plan = SwapPlanner.plan(h, old: oldBulb.id, new: newBulb.id)
        fake.failAddAt = plan.adds.count - 1
        fake.failRemoveFor = [b(newBulb)]
        let report = await SwapExecutor(writer: fake, store: MemoryStore()).run(plan)
        #expect(report.status == .failedRollbackIncomplete)
        #expect(report.rollback.filter { $0.error != nil }.map(\.add.characteristicID) == [b(newBulb)])
        // Only the brightness action is left over.
        let leftovers = fake.home.actionSets.flatMap(\.actions).filter { $0.characteristicID.map(Set([p(newBulb), b(newBulb)]).contains) ?? false }
        #expect(leftovers.map(\.characteristicID) == [b(newBulb)])
    }

    @Test func timeoutIsAFailureAndRollsBack() async {
        let h = fixture()
        let fake = FakeHome(h)
        fake.hangAddAt = 1
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let report = await SwapExecutor(writer: fake, store: MemoryStore(), timeout: 0.2).run(plan)
        #expect(report.status == .failedRolledBack)
        #expect(report.failedAdd == plan.adds[1])
        #expect(report.failure?.contains("No answer") == true)
        #expect(fake.home == h)
    }

    @Test func timeoutAfterTheWriteLandedIsStillRolledBack() async {
        let h = fixture()
        let fake = FakeHome(h)
        fake.landThenHangAt = 1
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let report = await SwapExecutor(writer: fake, store: MemoryStore(), timeout: 0.2).run(plan)
        #expect(report.status == .failedRolledBack)
        #expect(report.rollback.first?.removed == true, "the late write is found and removed by characteristic")
        #expect(fake.home == h)
    }

    @Test func verificationCatchesWrongValue() async {
        let h = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        fake.corruptValue = .bool(false)
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completedWithProblems)
        let bad = report.verification.filter { !$0.ok }
        #expect(bad.count == 3, "A, C and D wanted On; B wanted Off and got Off")
        #expect(bad.allSatisfy { $0.problems == ["Tub 2 Power State: Off, expected On"] })
        #expect(store.saved.last?.outcome == .completed(verified: false))
    }

    @Test func verificationCatchesOtherSetsChangingDuringRun() async {
        let h = fixture()
        let fake = FakeHome(h)
        let lampOnly = h.actionSets.first { $0.name == "Lamp only" }!.id
        fake.beforeAdd = { n in
            if n == 1, let i = fake.home.actionSets.firstIndex(where: { $0.id == lampOnly }) {
                fake.home.actionSets[i].actions[0].value = .bool(true)
            }
        }
        let report = await SwapExecutor(writer: fake, store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completedWithProblems)
        #expect(report.otherChanges == ["Lamp only: changed"])
        #expect(report.verification.allSatisfy { $0.ok })
    }

    @Test func verificationCatchesDeletedActionSet() async {
        let h = fixture()
        let fake = FakeHome(h)
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let lastSet = plan.adds.last!.actionSetID
        fake.beforeAdd = { n in
            if n == plan.adds.count - 1 {
                // Removed out from under us after its add was queued: the fake add then fails.
                fake.home.actionSets.removeAll { $0.id == lastSet }
            }
        }
        let report = await SwapExecutor(writer: fake, store: MemoryStore()).run(plan)
        #expect(report.status == .failedRollbackIncomplete)
        #expect(report.verification.contains { $0.actionSetID == lastSet && $0.problems == ["Action set missing"] })
        // Everything that could be undone was.
        let others = h.actionSets.filter { $0.id != lastSet }
        #expect(others.allSatisfy { fake.home.actionSet($0.id) == $0 })
    }

    @Test func unreadableHomeAfterRunIsNotReportedAsVerified() async {
        let h = fixture()
        let fake = FakeHome(h)
        fake.failSnapshotAfterAdds = true
        let report = await SwapExecutor(writer: fake, store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completedWithProblems)
        #expect(report.verification.allSatisfy { $0.problems == ["Couldn't re-read home"] })
    }

    @Test func recordUpdateFailureIsReportedButChangesStand() async {
        let h = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        store.failSecondSave = true
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completed)
        #expect(report.recordUpdateError == "disk full")
        #expect(store.saved.count == 1)
    }

    @Test func multiServiceSwapEndToEnd() async {
        let old = fanLight("Old fan"), new = fanLight("New fan")
        let fan = { (a: SnapAccessory, t: String) in a.characteristic(t, service: T.fanService).id }
        let light = { (a: SnapAccessory, t: String) in a.characteristic(t, service: T.lightbulbService).id }
        let h = home([old, new], [
            scene("Cozy", [write(fan(old, T.active), .int(1)), write(fan(old, T.rotationSpeed), .double(25)),
                           write(light(old, T.powerState), .bool(true)), write(light(old, T.brightness), .int(30))]),
        ])
        let fake = FakeHome(h), store = MemoryStore()
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: old.id, new: new.id))
        #expect(report.status == .completed)
        let cozy = fake.home.actionSets[0]
        let got = Dictionary(uniqueKeysWithValues: cozy.actions.compactMap { a in a.characteristicID.map { ($0, a.value) } })
        #expect(got[fan(new, T.active)] == .int(1))
        #expect(got[fan(new, T.rotationSpeed)] == .double(25))
        #expect(got[light(new, T.powerState)] == .bool(true))
        #expect(got[light(new, T.brightness)] == .int(30))
        #expect(cozy.actions.count == 8)
    }
}

@MainActor @Suite struct ManualAutomationTests {
    let tub = onOffSwitch("Tub", reachable: false)
    let tub2 = onOffSwitch("Tub 2")

    func fixture() -> (HomeSnapshot, scene: UUID, press: UUID) {
        let bath = scene("Bath", [write(tub.powerID, .bool(true))])
        let press = scene("", kind: .automation, triggers: ["Bathroom Switch Single Press 2"], [write(tub.powerID, .bool(false))])
        return (home([tub, tub2], [bath, press], triggers: [trigger("Bathroom Switch Single Press 2", sets: [press.id])]), bath.id, press.id)
    }

    @Test func automationSetsNeverReachTheExecutor() async {
        let (h, bath, press) = fixture()
        let fake = FakeHome(h)
        let report = await SwapExecutor(writer: fake, store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completed)
        #expect(report.added.map(\.actionSetID) == [bath])
        #expect(fake.automationWrites == 0)
        #expect(fake.addCalls == 1)
        #expect(fake.home.actionSet(press) == h.actionSet(press))
    }

    @Test func runReportCarriesManualItemsForTheResultScreen() async {
        let (h, _, press) = fixture()
        let report = await SwapExecutor(writer: FakeHome(h), store: MemoryStore()).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completed)
        let manual = report.plan?.manualItems ?? []
        #expect(manual.count == 1)
        #expect(manual.first?.set.actionSetID == press)
        #expect(manual.first?.set.displayName == "Bathroom Switch Single Press 2")
        #expect(manual.first?.item.outcome == .manual(newCharacteristicID: tub2.powerID, value: .bool(false)))
        #expect(manual.first?.item.characteristicName == "Power State")
    }

    @Test func manualOnlyPlanIsRefusedByExecutor() async {
        let press = scene("", kind: .automation, triggers: ["Press"], [write(tub.powerID, .bool(false))])
        let h = home([tub, tub2], [press])
        let fake = FakeHome(h), store = MemoryStore()
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        guard case .refused = report.status else { Issue.record("\(report.status)"); return }
        #expect(fake.addCalls == 0)
        #expect(store.saved.isEmpty)
    }

    /// Stage 1, then the Home app removes the old accessory and its actions.
    func afterStageOne() async -> (SwapRecord, HomeSnapshot, UUID) {
        let (h, _, press) = fixture()
        let fake = FakeHome(h), store = MemoryStore()
        _ = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        var after = fake.home
        let oldIDs = Set(tub.services.flatMap { $0.characteristics.map(\.id) })
        after.accessories.removeAll { $0.id == tub.id }
        for i in after.actionSets.indices { after.actionSets[i].actions.removeAll { $0.characteristicID.map(oldIDs.contains) ?? false } }
        return (store.saved.last!, after, press)
    }

    @Test func checkReportsManualItemNotDone() async {
        let (record, after, press) = await afterStageOne()
        let report = PostRemovalCheck.check(record, against: after)
        let set = report.sets.first { $0.actionSetID == press }!
        #expect(set.manual)
        #expect(set.name == "Bathroom Switch Single Press 2")
        #expect(set.problems == ["Missing: Switch Power State"])
        #expect(!report.allActionsPresent)
        #expect(report.sets.first { $0.actionSetID != press }!.ok)
    }

    @Test func checkReportsManualItemDone() async {
        let (record, after, press) = await afterStageOne()
        var h = after
        let i = h.actionSets.firstIndex { $0.id == press }!
        h.actionSets[i].actions.append(write(tub2.powerID, .bool(false)))  // the user's edit in Home
        let report = PostRemovalCheck.check(record, against: h)
        #expect(report.sets.first { $0.actionSetID == press }!.ok)
        #expect(report.allActionsPresent)
    }

    @Test func checkReportsManualItemWithWrongValue() async {
        let (record, after, press) = await afterStageOne()
        var h = after
        let i = h.actionSets.firstIndex { $0.id == press }!
        h.actionSets[i].actions.append(write(tub2.powerID, .bool(true)))
        let report = PostRemovalCheck.check(record, against: h)
        #expect(report.sets.first { $0.actionSetID == press }!.problems == ["Switch Power State: On, expected Off"])
    }

    @Test func olderRecordsWithoutManualFieldStillLoad() throws {
        let (h, _, _) = fixture()
        let r = SwapRecord(home: h, plan: SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        var json = try JSONSerialization.jsonObject(with: FileRecordStore.encoder.encode(r)) as! [String: Any]
        json["expectedActions"] = (json["expectedActions"] as! [[String: Any]]).map { var e = $0; e.removeValue(forKey: "manual"); return e }
        let loaded = try FileRecordStore.decoder.decode(SwapRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(loaded.expectedActions.allSatisfy { $0.manual == nil })
    }
}

@MainActor @Suite struct SwapRecordTests {
    let tub = onOffSwitch("Tub", reachable: false)
    let tub2 = onOffSwitch("Tub 2")

    @Test func recordHoldsBackupExpectedActionsAndFlags() throws {
        let a = scene("Bath 🛁", [write(tub.powerID, .bool(true)), otherAction("Play Rain")])
        let b = scene("Night", [write(tub.powerID, .bool(false)), write(tub2.powerID, .bool(false))])
        let auto = scene("", kind: .automation, triggers: ["Sunset"], [write(tub.powerID, .bool(true))])
        let flagged = trigger("When Tub turns on", events: [tub.powerID])
        let h = home([tub, tub2], [a, b, auto], triggers: [flagged, trigger("Sunset", sets: [auto.id])])
        let plan = SwapPlanner.plan(h, old: tub.id, new: tub2.id)
        let r = SwapRecord(home: h, plan: plan)

        #expect(r.oldAccessory.name == "Tub" && r.newAccessory.name == "Tub 2")
        #expect(Set(r.actionSetsBefore.map(\.id)) == [a.id, b.id, auto.id])
        let bathBackup = r.actionSetsBefore.first { $0.id == a.id }!
        #expect(bathBackup.actions.count == 2)
        #expect(bathBackup.actions[0].accessoryName == "Tub" && bathBackup.actions[0].value == .bool(true))
        #expect(bathBackup.actions[1].summary == "Play Rain")
        #expect(r.expectedActions.count == 3)
        #expect(r.expectedActions.filter(\.addedByRun).count == 1, "Bath only: Night already has it, Sunset is manual")
        #expect(r.expectedActions.contains { $0.actionSetID == b.id && !$0.addedByRun && $0.value == .bool(false) })
        #expect(r.expectedActions.contains { $0.actionSetID == auto.id && $0.actionSetName == "Sunset" && $0.manual == true && !$0.addedByRun })
        #expect(r.expectedActions.filter { $0.manual == true }.count == 1)
        #expect(r.flaggedTriggers.map(\.triggerID) == [flagged.id])
    }

    @Test func fileStoreRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "swap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileRecordStore(directory: dir)
        let h = home([tub, tub2], [scene("Ba/th: 🛁", [write(tub.powerID, .bool(true))])])
        var r = SwapRecord(home: h, plan: SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        let url = try store.save(r)
        var loaded = try store.load(url)
        #expect(loaded.plan == r.plan)
        #expect(loaded.expectedActions == r.expectedActions)
        #expect(loaded.actionSetsBefore == r.actionSetsBefore)
        #expect(try store.list() == [url])

        r.outcome = .completed(verified: true)
        r.finishedAt = Date()
        let url2 = try store.save(r)
        #expect(url2 == url, "the update overwrites the same file")
        loaded = try store.load(url)
        #expect(loaded.outcome == .completed(verified: true))
    }
}

@MainActor @Suite struct PostRemovalCheckTests {
    let tub = onOffSwitch("Tub", reachable: false)
    let tub2 = onOffSwitch("Tub 2")

    /// Runs stage 1 on a fake home and returns the record and the home after it.
    func stageOne() async -> (SwapRecord, HomeSnapshot, [UUID]) {
        let a = scene("Bath", [write(tub.powerID, .bool(true))])
        let b = scene("Night", [write(tub.powerID, .bool(false))])
        let flagged = trigger("When Tub turns on", events: [tub.powerID])
        let h = home([tub, tub2], [a, b], triggers: [flagged])
        let fake = FakeHome(h), store = MemoryStore()
        let report = await SwapExecutor(writer: fake, store: store).run(SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(report.status == .completed)
        return (store.saved.last!, fake.home, [a.id, b.id, flagged.id])
    }

    /// What the Home app does when an accessory is removed: drops it and every action on it.
    func removeOld(_ h: HomeSnapshot) -> HomeSnapshot {
        var h = h
        let ids = Set(tub.services.flatMap { $0.characteristics.map(\.id) })
        h.accessories.removeAll { $0.id == tub.id }
        for i in h.actionSets.indices { h.actionSets[i].actions.removeAll { $0.characteristicID.map(ids.contains) ?? false } }
        return h
    }

    @Test func allGood() async {
        let (record, after, ids) = await stageOne()
        let report = PostRemovalCheck.check(record, against: removeOld(after))
        #expect(!report.oldAccessoryStillPresent)
        #expect(report.newAccessoryPresent)
        #expect(report.allActionsPresent)
        #expect(report.sets.map(\.actionSetID) == [ids[0], ids[1]])
        #expect(report.sets.allSatisfy { $0.ok && $0.checkedActions == 1 })
        #expect(report.triggers.count == 1 && report.triggers[0].exists)
    }

    @Test func beforeRemovalShowsOldStillPresent() async {
        let (record, after, _) = await stageOne()
        let report = PostRemovalCheck.check(record, against: after)
        #expect(report.oldAccessoryStillPresent)
        #expect(report.allActionsPresent)
    }

    @Test func deletedActionSet() async {
        let (record, after, ids) = await stageOne()
        var h = removeOld(after)
        h.actionSets.removeAll { $0.id == ids[1] }
        let report = PostRemovalCheck.check(record, against: h)
        #expect(!report.allActionsPresent)
        let night = report.sets.first { $0.actionSetID == ids[1] }!
        #expect(!night.exists && night.problems == ["Action set missing"] && night.name == "Night")
        #expect(report.sets.first { $0.actionSetID == ids[0] }!.ok)
    }

    @Test func missingAction() async {
        let (record, after, ids) = await stageOne()
        var h = removeOld(after)
        let i = h.actionSets.firstIndex { $0.id == ids[0] }!
        h.actionSets[i].actions.removeAll { $0.characteristicID == tub2.powerID }
        let report = PostRemovalCheck.check(record, against: h)
        #expect(!report.allActionsPresent)
        #expect(report.sets.first { $0.actionSetID == ids[0] }!.problems == ["Missing: Switch Power State"])
    }

    @Test func changedValue() async {
        let (record, after, ids) = await stageOne()
        var h = removeOld(after)
        let i = h.actionSets.firstIndex { $0.id == ids[1] }!
        let j = h.actionSets[i].actions.firstIndex { $0.characteristicID == tub2.powerID }!
        h.actionSets[i].actions[j].value = .bool(true)
        let report = PostRemovalCheck.check(record, against: h)
        #expect(report.sets.first { $0.actionSetID == ids[1] }!.problems == ["Switch Power State: On, expected Off"])
    }

    @Test func deletedFlaggedAutomation() async {
        let (record, after, ids) = await stageOne()
        var h = removeOld(after)
        h.triggers.removeAll { $0.id == ids[2] }
        let report = PostRemovalCheck.check(record, against: h)
        #expect(report.triggers.count == 1)
        #expect(!report.triggers[0].exists)
        #expect(report.triggers[0].recordedName == "When Tub turns on")
        #expect(report.allActionsPresent, "automations are reported separately")
    }

    @Test func newAccessoryGone() async {
        let (record, after, _) = await stageOne()
        var h = removeOld(after)
        h.accessories.removeAll { $0.id == tub2.id }
        let report = PostRemovalCheck.check(record, against: h)
        #expect(!report.newAccessoryPresent)
        #expect(!report.allActionsPresent)
    }

    @Test func checkDoesNotNeedTheRunToHaveAddedAnything() {
        // A record where every action was already present still checks those actions.
        let s = scene("Bath", [write(tub.powerID, .bool(true)), write(tub2.powerID, .bool(true))])
        let h = home([tub, tub2], [s])
        let r = SwapRecord(home: h, plan: SwapPlanner.plan(h, old: tub.id, new: tub2.id))
        #expect(r.expectedActions.count == 1 && !r.expectedActions[0].addedByRun)
        #expect(PostRemovalCheck.check(r, against: h).allActionsPresent)
    }
}
