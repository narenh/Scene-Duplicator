//
//  SwapView.swift
//  Scene Duplicator
//

import SwiftUI
import HomeKit

struct SwapView: View {
    let home: HMHome

    @State private var snapshot: HomeSnapshot?
    @State private var oldID: UUID?
    @State private var newID: UUID?
    @State private var plan: SwapPlan?
    @State private var confirming = false
    @State private var running = false
    @State private var report: SwapRunReport?

    private var accessories: [SnapAccessory] {
        (snapshot?.accessories ?? []).sorted {
            ($0.room ?? "", $0.name) < ($1.room ?? "", $1.name)
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Old", selection: $oldID) {
                    Text("–").tag(UUID?.none)
                    ForEach(accessories, id: \.id) { a in
                        AccessoryLabel(accessory: a).tag(Optional(a.id))
                    }
                }
                Picker("New", selection: $newID) {
                    Text("–").tag(UUID?.none)
                    ForEach(accessories.filter { $0.id != oldID }, id: \.id) { a in
                        AccessoryLabel(accessory: a).tag(Optional(a.id))
                    }
                }
            }
            .disabled(running)

            if let report {
                RunReportSections(report: report, plan: report.plan ?? plan,
                                  newAccessoryName: snapshot?.accessory((report.plan ?? plan)?.newAccessoryID ?? UUID())?.name ?? "")
            } else if let plan {
                PlanSections(plan: plan, newAccessoryName: snapshot?.accessory(plan.newAccessoryID)?.name ?? "")
                Section {
                    Button {
                        confirming = true
                    } label: {
                        if running {
                            ProgressView()
                        } else {
                            Text("Add \(plan.adds.count) Action\(plan.adds.count == 1 ? "" : "s")")
                        }
                    }
                    .disabled(!plan.isExecutable || running)
                }
            }
        }
        .navigationTitle("Swap Accessory")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    RecordsView(home: home)
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    report = nil
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(running)
            }
        }
        .confirmationDialog("Add \(plan?.adds.count ?? 0) actions to \(Set(plan?.adds.map(\.actionSetID) ?? []).count) scenes?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Add") { execute() }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear(perform: reload)
        .onChange(of: oldID) { _, new in
            if new == newID { newID = nil }
            report = nil
            replan()
        }
        .onChange(of: newID) { _, _ in
            report = nil
            replan()
        }
        .interactiveDismissDisabled(running)
        .navigationBarBackButtonHidden(running)
    }

    private func reload() {
        snapshot = HomeKitHome.snapshot(of: home)
        if let o = oldID, snapshot?.accessory(o) == nil { oldID = nil }
        if let n = newID, snapshot?.accessory(n) == nil { newID = nil }
        replan()
    }

    private func replan() {
        guard let snapshot, let oldID, let newID else { plan = nil; return }
        plan = SwapPlanner.plan(snapshot, old: oldID, new: newID)
    }

    private func execute() {
        guard let plan, plan.isExecutable, !running else { return }
        running = true
        Task {
            let executor = SwapExecutor(writer: HomeKitHome(home), store: FileRecordStore())
            let result = await executor.run(plan)
            report = result
            running = false
            snapshot = HomeKitHome.snapshot(of: home)
        }
    }
}

struct AccessoryLabel: View {
    let accessory: SnapAccessory
    var body: some View {
        if let room = accessory.room {
            Text("\(accessory.name) · \(room)\(accessory.reachable ? "" : " ⚠︎")")
        } else {
            Text("\(accessory.name)\(accessory.reachable ? "" : " ⚠︎")")
        }
    }
}

struct PlanSections: View {
    let plan: SwapPlan
    let newAccessoryName: String

    /// Sets with something other than manual items, shown as adds.
    private var writtenSets: [ActionSetPlan] {
        plan.actionSets.compactMap { set in
            var set = set
            set.items.removeAll { if case .manual = $0.outcome { true } else { false } }
            return set.items.isEmpty ? nil : set
        }
    }

    var body: some View {
        if !plan.errors.isEmpty {
            Section {
                ForEach(plan.errors, id: \.self) { e in
                    Label(e.description, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
            }
        }
        if plan.errors.isEmpty && plan.actionSets.isEmpty {
            Section { Text("No scenes or automations").foregroundStyle(.secondary) }
        }
        ForEach(writtenSets, id: \.actionSetID) { set in
            Section {
                ForEach(set.items, id: \.oldActionID) { item in
                    PlanItemRow(item: item)
                }
            } header: {
                HStack {
                    Image(systemName: set.kind.symbol)
                    Text(set.displayName)
                }
            }
        }
        EditInHomeSection(plan: plan, newAccessoryName: newAccessoryName)
    }
}

/// Automation actions to add by hand and automations that reference the old accessory.
struct EditInHomeSection: View {
    let plan: SwapPlan
    let newAccessoryName: String

    var body: some View {
        if !plan.triggerReferences.isEmpty || !plan.manualItems.isEmpty {
            Section {
                ForEach(plan.manualItems, id: \.item.oldActionID) { entry in
                    if case .manual(_, let value) = entry.item.outcome {
                        Label {
                            VStack(alignment: .leading) {
                                Text(entry.set.displayName)
                                Text("\(newAccessoryName) · \(entry.item.characteristicName) → \(value.description)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "hand.point.right.fill").foregroundStyle(.orange)
                        }
                    }
                }
                ForEach(plan.triggerReferences, id: \.triggerID) { ref in
                    Label {
                        VStack(alignment: .leading) {
                            Text(ref.name)
                            Text([ref.inEvents ? "Trigger" : nil, ref.inConditions ? "Condition" : nil]
                                .compactMap { $0 }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Edit in Home")
            }
        }
    }
}

struct PlanItemRow: View {
    let item: PlanItem

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(item.characteristicName)
                Text(item.serviceName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch item.outcome {
            case .add(_, let value):
                Text(value.description).monospacedDigit()
                Image(systemName: "plus.circle.fill").foregroundStyle(.green)
            case .alreadyPresent(_, let value):
                Text(value.description).monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
            case .manual(_, let value):
                Text(value.description).monospacedDigit()
                Image(systemName: "hand.point.right.fill").foregroundStyle(.orange)
            case .conflict(_, let existing):
                Text("\(item.oldValue?.description ?? "?") ≠ \(existing?.description ?? "?")")
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .blocked(let reason):
                Text(reason.description).font(.caption).multilineTextAlignment(.trailing)
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
    }
}

struct RunReportSections: View {
    let report: SwapRunReport
    let plan: SwapPlan?
    let newAccessoryName: String

    var body: some View {
        Section {
            Label(title, systemImage: symbol).foregroundStyle(color)
            if let failure = report.failure {
                Text(failure).font(.caption)
            }
            if let url = report.recordURL {
                Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
            }
            if let e = report.recordUpdateError {
                Label("Record not updated: \(e)", systemImage: "exclamationmark.triangle").font(.caption)
            }
        }
        if !report.rollback.isEmpty {
            Section("Rollback") {
                ForEach(Array(report.rollback.enumerated()), id: \.offset) { _, entry in
                    HStack {
                        Text(name(of: entry.add.actionSetID))
                        Spacer()
                        if let e = entry.error {
                            Text(e).font(.caption)
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        } else {
                            Image(systemName: entry.removed ? "arrow.uturn.backward.circle.fill" : "minus.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        if !report.verification.isEmpty {
            Section("Verified") {
                ForEach(report.verification) { v in
                    VerificationRow(name: v.name, problems: v.problems)
                }
            }
        }
        if !report.otherChanges.isEmpty {
            Section("Other changes") {
                ForEach(report.otherChanges, id: \.self) { Text($0) }
            }
        }
        if let plan {
            EditInHomeSection(plan: plan, newAccessoryName: newAccessoryName)
        }
    }

    private func name(of setID: UUID) -> String {
        plan?.actionSets.first { $0.actionSetID == setID }?.displayName ?? setID.uuidString
    }

    private var title: String {
        switch report.status {
        case .refused(let why): return why
        case .completed: return "Added \(report.added.count)"
        case .completedWithProblems: return "Added \(report.added.count), verification failed"
        case .failedRolledBack: return "Failed, rolled back"
        case .failedRollbackIncomplete: return "Failed, rollback incomplete"
        }
    }

    private var symbol: String {
        switch report.status {
        case .completed: return "checkmark.seal.fill"
        case .refused, .failedRolledBack: return "xmark.circle.fill"
        case .completedWithProblems, .failedRollbackIncomplete: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch report.status {
        case .completed: return .green
        case .refused, .failedRolledBack: return .secondary
        case .completedWithProblems, .failedRollbackIncomplete: return .red
        }
    }
}

struct VerificationRow: View {
    let name: String
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading) {
            Label(name, systemImage: problems.isEmpty ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(problems.isEmpty ? Color.green : Color.red)
            ForEach(problems, id: \.self) { p in
                Text(p).font(.caption)
            }
        }
    }
}

extension ActionSetKind {
    var symbol: String {
        switch self {
        case .scene: return "house.fill"
        case .builtIn: return "sun.horizon.fill"
        case .automation: return "clock.fill"
        case .other: return "questionmark.circle"
        }
    }
}

// MARK: - Records and post-removal check

struct RecordsView: View {
    let home: HMHome
    @State private var records: [(URL, SwapRecord)] = []
    @State private var loadError: String?

    var body: some View {
        List {
            if let loadError { Text(loadError).foregroundStyle(.red) }
            ForEach(records, id: \.0) { url, record in
                NavigationLink {
                    PostRemovalView(home: home, record: record)
                } label: {
                    VStack(alignment: .leading) {
                        Text("\(record.oldAccessory.name) → \(record.newAccessory.name)")
                        Text(record.createdAt.formatted(date: .abbreviated, time: .shortened) + " · " + record.outcome.label)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Records")
        .onAppear(perform: load)
        .refreshable { load() }
    }

    private func load() {
        let store = FileRecordStore()
        do {
            records = try store.list().compactMap { url in (try? store.load(url)).map { (url, $0) } }
                .filter { $0.1.homeName == home.name }
            loadError = nil
        } catch {
            loadError = String(describing: error)
        }
    }
}

struct PostRemovalView: View {
    let home: HMHome
    let record: SwapRecord
    @State private var report: PostRemovalReport?

    var body: some View {
        Form {
            if let report {
                Section {
                    LabeledContent(record.oldAccessory.name, value: report.oldAccessoryStillPresent ? "Present" : "Removed")
                    LabeledContent(record.newAccessory.name, value: report.newAccessoryPresent ? "Present" : "Missing")
                    Label(report.allActionsPresent ? "All actions present" : "Problems found",
                          systemImage: report.allActionsPresent ? "checkmark.seal.fill" : "xmark.octagon.fill")
                        .foregroundStyle(report.allActionsPresent ? Color.green : Color.red)
                }
                Section("Scenes and automations") {
                    ForEach(report.sets) { s in
                        VerificationRow(name: "\(s.manual ? "✋ " : "")\(s.name) (\(s.checkedActions))", problems: s.problems)
                    }
                }
                if !report.triggers.isEmpty {
                    Section("Edit in Home") {
                        ForEach(report.triggers) { t in
                            Label(t.currentName ?? t.recordedName,
                                  systemImage: t.exists ? "exclamationmark.triangle.fill" : "trash")
                                .foregroundStyle(t.exists ? Color.orange : Color.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Check")
        .toolbar {
            Button {
                check()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
        }
        .onAppear(perform: check)
    }

    private func check() {
        report = PostRemovalCheck.check(record, against: HomeKitHome.snapshot(of: home))
    }
}

extension RecordOutcome {
    var label: String {
        switch self {
        case .pending: return "Incomplete"
        case .completed(let verified): return verified ? "Done" : "Done, unverified"
        case .failedRolledBack: return "Rolled back"
        case .failedRollbackIncomplete: return "Rollback incomplete"
        }
    }
}
