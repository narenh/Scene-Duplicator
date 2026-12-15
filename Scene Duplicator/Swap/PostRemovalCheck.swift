//
//  PostRemovalCheck.swift
//  Scene Duplicator
//
//  Read-only check after the old accessory has been removed in the Home app:
//  are the new accessory's actions from a stage-1 record all still there?
//

import Foundation

nonisolated struct PostRemovalSet: Hashable, Sendable, Identifiable {
    var actionSetID: UUID
    var name: String
    var exists: Bool
    var problems: [String]
    var checkedActions: Int
    /// Actions here were left for the user to add in the Home app.
    var manual: Bool = false
    var ok: Bool { exists && problems.isEmpty }
    var id: UUID { actionSetID }
}

nonisolated struct PostRemovalTrigger: Hashable, Sendable, Identifiable {
    var triggerID: UUID
    var recordedName: String
    var currentName: String?
    var exists: Bool { currentName != nil }
    var id: UUID { triggerID }
}

nonisolated struct PostRemovalReport: Hashable, Sendable {
    var oldAccessoryStillPresent: Bool
    var newAccessoryPresent: Bool
    var sets: [PostRemovalSet]
    var triggers: [PostRemovalTrigger]

    var allActionsPresent: Bool { newAccessoryPresent && sets.allSatisfy(\.ok) }
}

nonisolated enum PostRemovalCheck {
    static func check(_ record: SwapRecord, against home: HomeSnapshot) -> PostRemovalReport {
        let byID = Dictionary(grouping: record.expectedActions, by: \.actionSetID)
        // Keep the plan's order.
        var order: [UUID] = []
        for e in record.expectedActions where !order.contains(e.actionSetID) { order.append(e.actionSetID) }

        let sets: [PostRemovalSet] = order.map { setID in
            let expected = byID[setID] ?? []
            let name = expected.first?.actionSetName ?? ""
            let manual = expected.contains { $0.manual == true }
            guard let set = home.actionSet(setID) else {
                return PostRemovalSet(actionSetID: setID, name: name, exists: false, problems: ["Action set missing"],
                                      checkedActions: expected.count, manual: manual)
            }
            var problems: [String] = []
            for e in expected {
                let label = "\(e.serviceName) \(e.characteristicName)"
                let actions = set.actions.filter { $0.characteristicID == e.characteristicID }
                if actions.isEmpty {
                    problems.append("Missing: \(label)")
                } else if actions.count > 1 {
                    problems.append("\(label): \(actions.count) actions")
                } else if let v = actions[0].value {
                    if !v.matches(e.value) { problems.append("\(label): \(v), expected \(e.value)") }
                } else {
                    problems.append("\(label): unreadable")
                }
            }
            return PostRemovalSet(actionSetID: setID, name: name, exists: true, problems: problems,
                                  checkedActions: expected.count, manual: manual)
        }

        let triggers = record.flaggedTriggers.map { ref in
            PostRemovalTrigger(triggerID: ref.triggerID, recordedName: ref.name,
                               currentName: home.triggers.first { $0.id == ref.triggerID }?.name)
        }

        return PostRemovalReport(
            oldAccessoryStillPresent: home.accessory(record.oldAccessory.id) != nil,
            newAccessoryPresent: home.accessory(record.newAccessory.id) != nil,
            sets: sets,
            triggers: triggers)
    }
}
