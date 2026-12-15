//
//  SwapExecutor.swift
//  Scene Duplicator
//
//  Runs a reviewed plan: re-checks it against the live home, saves the record,
//  adds the new accessory's actions one by one, rolls back on any failure,
//  then re-reads the home and verifies. Never removes the old accessory's
//  actions and never deletes anything it didn't add in the same run.
//

import Foundation

/// The HomeKit operations the executor needs. The real one wraps HMHome.
protocol HomeWriting: AnyObject {
    func snapshot() async throws -> HomeSnapshot
    /// Adds a characteristic write action and returns the new action's ID.
    func addAction(actionSetID: UUID, characteristicID: UUID, value: ActionValue) async throws -> UUID
    /// Removes the action with `actionID`, or failing that the action on `characteristicID`.
    /// Returns false when there was nothing to remove.
    func removeAction(actionSetID: UUID, actionID: UUID?, characteristicID: UUID) async throws -> Bool
}

nonisolated enum SwapError: Error, CustomStringConvertible {
    case timedOut(seconds: Double)
    var description: String {
        switch self {
        case .timedOut(let s): return "No answer from HomeKit after \(Int(s)) s"
        }
    }
}

nonisolated struct SetVerification: Hashable, Sendable, Identifiable {
    var actionSetID: UUID
    var name: String
    var problems: [String]
    var ok: Bool { problems.isEmpty }
    var id: UUID { actionSetID }
}

nonisolated struct RollbackEntry: Hashable, Sendable {
    var add: PlannedAdd
    var removed: Bool
    var error: String?
}

nonisolated struct SwapRunReport: Sendable {
    enum Status: Hashable, Sendable {
        /// Nothing was written.
        case refused(String)
        case completed
        /// Everything was added, but the read-back found differences.
        case completedWithProblems
        case failedRolledBack
        case failedRollbackIncomplete
    }

    var status: Status
    var recordURL: URL?
    var recordUpdateError: String?
    var added: [PlannedAdd] = []
    var failedAdd: PlannedAdd?
    var failure: String?
    var rollback: [RollbackEntry] = []
    var verification: [SetVerification] = []
    /// Unaffected action sets that changed or vanished during the run.
    var otherChanges: [String] = []
    /// The plan the run used (re-made from the live home), when it got that far.
    var plan: SwapPlan?
}

final class SwapExecutor {
    let writer: HomeWriting
    let store: RecordStoring
    let timeout: Double

    init(writer: HomeWriting, store: RecordStoring, timeout: Double = 30) {
        self.writer = writer
        self.store = store
        self.timeout = timeout
    }

    func run(_ shown: SwapPlan) async -> SwapRunReport {
        guard shown.isExecutable else { return SwapRunReport(status: .refused("Plan has unresolved items")) }

        let before: HomeSnapshot
        do {
            before = try await withTimeout { try await self.writer.snapshot() }
        } catch {
            return SwapRunReport(status: .refused("Couldn't read home: \(error)"))
        }
        let fresh = SwapPlanner.plan(before, old: shown.oldAccessoryID, new: shown.newAccessoryID)
        guard fresh == shown else { return SwapRunReport(status: .refused("Home changed since preview")) }

        var record = SwapRecord(home: before, plan: fresh)
        let recordURL: URL
        do {
            recordURL = try store.save(record)
        } catch {
            return SwapRunReport(status: .refused("Backup failed: \(error)"))
        }

        var report = SwapRunReport(status: .completed, recordURL: recordURL, plan: fresh)
        var done: [(PlannedAdd, UUID)] = []
        for add in fresh.adds {
            do {
                let id = try await withTimeout {
                    try await self.writer.addAction(actionSetID: add.actionSetID, characteristicID: add.characteristicID, value: add.value)
                }
                done.append((add, id))
                report.added.append(add)
            } catch {
                report.failedAdd = add
                report.failure = String(describing: error)
                break
            }
        }

        if let failed = report.failedAdd {
            // Undo in reverse. The failed add goes first: it may have landed anyway
            // (a timeout), and nothing was on that characteristic before the run.
            var undo: [(PlannedAdd, UUID?)] = [(failed, nil)]
            undo += done.reversed().map { ($0.0, Optional($0.1)) }
            for (add, actionID) in undo {
                do {
                    let removed = try await withTimeout {
                        try await self.writer.removeAction(actionSetID: add.actionSetID, actionID: actionID, characteristicID: add.characteristicID)
                    }
                    // Not finding the failed add is the expected case, not an error.
                    if removed || actionID == nil {
                        report.rollback.append(RollbackEntry(add: add, removed: removed, error: nil))
                    } else {
                        report.rollback.append(RollbackEntry(add: add, removed: false, error: "Action not found"))
                    }
                } catch {
                    report.rollback.append(RollbackEntry(add: add, removed: false, error: String(describing: error)))
                }
            }
            let after = try? await withTimeout { try await self.writer.snapshot() }
            if let after {
                (report.verification, report.otherChanges) = Self.verify(before: before, after: after, plan: fresh, adds: [])
            } else {
                report.verification = fresh.actionSets.map {
                    SetVerification(actionSetID: $0.actionSetID, name: $0.displayName, problems: ["Couldn't re-read home"])
                }
            }
            let clean = report.rollback.allSatisfy { $0.error == nil } && report.verification.allSatisfy(\.ok)
            report.status = clean ? .failedRolledBack : .failedRollbackIncomplete
            record.outcome = clean ? .failedRolledBack : .failedRollbackIncomplete
        } else {
            if let after = try? await withTimeout({ try await self.writer.snapshot() }) {
                (report.verification, report.otherChanges) = Self.verify(before: before, after: after, plan: fresh, adds: fresh.adds)
            } else {
                report.verification = fresh.actionSets.map {
                    SetVerification(actionSetID: $0.actionSetID, name: $0.displayName, problems: ["Couldn't re-read home"])
                }
            }
            let verified = report.verification.allSatisfy(\.ok) && report.otherChanges.isEmpty
            report.status = verified ? .completed : .completedWithProblems
            record.outcome = .completed(verified: verified)
        }

        record.finishedAt = Date()
        do {
            _ = try store.save(record)
        } catch {
            report.recordUpdateError = String(describing: error)
        }
        return report
    }

    /// Compares each affected action set after the run with what it should be:
    /// exactly its earlier actions plus `adds`. Also reports any other set that changed.
    nonisolated static func verify(before: HomeSnapshot, after: HomeSnapshot, plan: SwapPlan, adds: [PlannedAdd]) -> ([SetVerification], [String]) {
        let names = before.characteristicIndex.merging(after.characteristicIndex) { a, _ in a }
        func label(_ cid: UUID) -> String {
            guard let l = names[cid] else { return cid.uuidString }
            return "\(l.accessory.name) \(l.characteristic.name)"
        }

        var results: [SetVerification] = []
        for setPlan in plan.actionSets {
            var problems: [String] = []
            guard let old = before.actionSet(setPlan.actionSetID) else { continue }
            guard let new = after.actionSet(setPlan.actionSetID) else {
                results.append(SetVerification(actionSetID: setPlan.actionSetID, name: setPlan.displayName, problems: ["Action set missing"]))
                continue
            }
            var expected: [UUID: [ActionValue?]] = [:]
            for a in old.actions { if let c = a.characteristicID { expected[c, default: []].append(a.value) } }
            for add in adds where add.actionSetID == setPlan.actionSetID { expected[add.characteristicID, default: []].append(add.value) }
            var actual: [UUID: [ActionValue?]] = [:]
            for a in new.actions { if let c = a.characteristicID { actual[c, default: []].append(a.value) } }

            for cid in Set(expected.keys).union(actual.keys).sorted(by: { label($0) < label($1) }) {
                let e = expected[cid] ?? [], a = actual[cid] ?? []
                if a.isEmpty {
                    problems.append("Missing: \(label(cid))")
                } else if e.isEmpty {
                    problems.append("Unexpected: \(label(cid))")
                } else if !sameValues(e, a) {
                    let shown = a.map { $0.map(String.init(describing:)) ?? "?" }.joined(separator: ", ")
                    let want = e.map { $0.map(String.init(describing:)) ?? "?" }.joined(separator: ", ")
                    problems.append("\(label(cid)): \(shown), expected \(want)")
                }
            }
            let otherBefore = Set(old.actions.filter { $0.characteristicID == nil }.map(\.id))
            let otherAfter = Set(new.actions.filter { $0.characteristicID == nil }.map(\.id))
            if otherBefore != otherAfter { problems.append("Other actions changed") }
            results.append(SetVerification(actionSetID: setPlan.actionSetID, name: setPlan.displayName, problems: problems))
        }

        let affected = Set(plan.actionSets.map(\.actionSetID))
        var other: [String] = []
        for set in before.actionSets where !affected.contains(set.id) {
            guard let now = after.actionSet(set.id) else { other.append("\(set.name.isEmpty ? "Automation" : set.name): missing"); continue }
            if Set(now.actions) != Set(set.actions) { other.append("\(set.name.isEmpty ? "Automation" : set.name): changed") }
        }
        return (results, other)
    }

    nonisolated private static func sameValues(_ e: [ActionValue?], _ a: [ActionValue?]) -> Bool {
        guard e.count == a.count else { return false }
        var remaining = a
        for v in e {
            guard let i = remaining.firstIndex(where: { r in
                switch (v, r) {
                case (nil, nil): return true
                case (let x?, let y?): return x.matches(y)
                default: return false
                }
            }) else { return false }
            remaining.remove(at: i)
        }
        return true
    }

    /// Runs `operation`, or throws `SwapError.timedOut` if it hasn't finished in `timeout` seconds.
    private func withTimeout<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let seconds = timeout
        let gate = Gate()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            Task { @MainActor in
                do {
                    let value = try await operation()
                    if gate.open() { continuation.resume(returning: value) }
                } catch {
                    if gate.open() { continuation.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if gate.open() { continuation.resume(throwing: SwapError.timedOut(seconds: seconds)) }
            }
        }
    }

    /// Lets exactly one caller through.
    private final class Gate {
        private var passed = false
        func open() -> Bool {
            if passed { return false }
            passed = true
            return true
        }
    }
}
