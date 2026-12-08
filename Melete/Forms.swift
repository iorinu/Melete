import SwiftUI

private enum FormStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

struct MetricDraft: Identifiable {
    let id = UUID()
    var name = ""
    var unit = ""
    var allowsDecimal = false
    var isRequired = true
}

struct ExerciseForm: View {
    @Environment(\.dismiss) private var dismiss
    // 保存失敗時はエラーメッセージを返す。親のalertはsheetの裏に隠れることがあるため、フォーム内に表示する。
    var onSave: (String, [MetricDraft]) -> String?
    @State private var name = ""
    @State private var metrics = [MetricDraft()]
    @State private var validationError: String?

    @ViewBuilder
    private func formHeading(eyebrow: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(eyebrow).font(.caption.weight(.bold)).tracking(2).foregroundStyle(FormStyle.accent)
            Text(title).font(.system(.title, design: .rounded).weight(.bold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.bottom, 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            formHeading(eyebrow: "", title: L10n.string("form.exercise.create.title"), subtitle: L10n.string("form.exercise.create.subtitle"))
            Form {
                Section(L10n.string("form.section.basicInfo")) {
                    TextField(L10n.string("form.exercise.name"), text: $name).accessibilityIdentifier("exerciseNameField")
                }
                Section(L10n.string("form.section.metrics")) {
                    ForEach($metrics) { $metric in
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(L10n.string("form.metric.name.placeholder"), text: $metric.name).accessibilityIdentifier("metricNameField\(metrics.firstIndex(where: { $0.id == metric.id }) ?? 0)")
                            HStack {
                                TextField(L10n.string("form.metric.unit.placeholder"), text: $metric.unit).accessibilityIdentifier("metricUnitField\(metrics.firstIndex(where: { $0.id == metric.id }) ?? 0)").frame(maxWidth: 150)
                                Picker(L10n.string("form.metric.format"), selection: $metric.allowsDecimal) {
                                    Text(L10n.string("form.metric.format.integer")).tag(false)
                                    Text(L10n.string("form.metric.format.decimal")).tag(true)
                                }.accessibilityIdentifier("metricFormatPicker\(metrics.firstIndex(where: { $0.id == metric.id }) ?? 0)").frame(maxWidth: 210)
                                Toggle(L10n.string("form.metric.required"), isOn: $metric.isRequired).toggleStyle(.checkbox)
                            }
                        }.padding(.vertical, 4)
                    }
                    Button(L10n.string("form.metric.add"), systemImage: "plus") { metrics.append(MetricDraft()) }
                    if metrics.count > 1 {
                        Button(L10n.string("form.metric.removeLast"), role: .destructive) { metrics.removeLast() }
                    }
                }
            }
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.string("common.cancel")) { dismiss() }
                Button(L10n.string("form.exercise.create.action")) {
                    let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanedMetrics = metrics.map { draft -> MetricDraft in
                        var result = draft
                        result.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.unit = draft.unit.trimmingCharacters(in: .whitespacesAndNewlines)
                        return result
                    }
                    guard !cleanedName.isEmpty, !cleanedMetrics.isEmpty,
                          cleanedMetrics.allSatisfy({ !$0.name.isEmpty && !$0.unit.isEmpty }),
                          Set(cleanedMetrics.map { $0.name.lowercased() }).count == cleanedMetrics.count else {
                        validationError = L10n.string("form.exercise.validation.requiredUnique")
                        return
                    }
                    // 成功時だけ閉じ、失敗時は入力を残したままエラーを表示して再試行できるようにする。
                    if let error = onSave(cleanedName, cleanedMetrics) { validationError = error } else { dismiss() }
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("saveExerciseButton")
            }
        }.padding(26).frame(minWidth: 570, idealWidth: 610, minHeight: 520, idealHeight: 590)
            .tint(FormStyle.accent)
    }
}

struct ExerciseNameEditForm: View {
    @Environment(\.dismiss) private var dismiss
    let exercise: Exercise
    var onSave: (String) -> String?
    @State private var name: String
    @State private var validationError: String?

    init(exercise: Exercise, onSave: @escaping (String) -> String?) {
        self.exercise = exercise
        self.onSave = onSave
        _name = State(initialValue: exercise.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string("form.exercise.edit.title")).font(.system(.title, design: .rounded).weight(.bold))
                Text(L10n.string("form.exercise.edit.subtitle"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Form {
                Section(L10n.string("form.section.basicInfo")) {
                    TextField(L10n.string("form.exercise.name"), text: $name).accessibilityIdentifier("editExerciseNameField")
                }
            }
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.string("common.cancel")) { dismiss() }
                Button(L10n.string("common.save")) {
                    guard let cleaned = ExerciseNameEditing.validatedName(name) else {
                        validationError = ExerciseNameEditError.emptyName.localizedDescription
                        return
                    }
                    guard let error = onSave(cleaned) else { dismiss(); return }
                    validationError = error
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("saveExerciseNameButton")
            }
        }
        .padding(26)
        .frame(minWidth: 500, idealWidth: 570, minHeight: 250, idealHeight: 300)
        .tint(FormStyle.accent)
    }
}

struct MetricDefinitionEditForm: View {
    @Environment(\.dismiss) private var dismiss
    let exercise: Exercise
    let allowsExistingDefinitionEditing: Bool
    var onSave: ([MetricDefinitionDraft]) -> String?
    @State private var metrics: [MetricDefinitionDraft]
    @State private var validationError: String?

    init(exercise: Exercise, allowsExistingDefinitionEditing: Bool = false, initialDrafts: [MetricDefinitionDraft]? = nil, onSave: @escaping ([MetricDefinitionDraft]) -> String?) {
        self.exercise = exercise
        self.allowsExistingDefinitionEditing = allowsExistingDefinitionEditing
        self.onSave = onSave
        _metrics = State(initialValue: initialDrafts ?? MetricDefinitionEditing.draft(for: exercise))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string("form.metric.manage.title")).font(.system(.title, design: .rounded).weight(.bold))
                Text(allowsExistingDefinitionEditing
                     ? L10n.format("form.metric.manage.edit.subtitle", exercise.name)
                     : L10n.format("form.metric.manage.add.subtitle", exercise.name))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Form {
                Section(L10n.string("form.metric.list")) {
                    ForEach($metrics) { $metric in
                        VStack(alignment: .leading, spacing: 8) {
                            if metric.original == nil || allowsExistingDefinitionEditing {
                                TextField(L10n.string("form.metric.name.placeholder"), text: $metric.name)
                                    .accessibilityIdentifier("metricDefinitionName_\(metric.id.uuidString)")
                                HStack {
                                    TextField(L10n.string("form.metric.unit.placeholder"), text: $metric.unit)
                                        .accessibilityIdentifier("metricDefinitionUnit_\(metric.id.uuidString)")
                                        .frame(maxWidth: 130)
                                    Picker(L10n.string("form.metric.format"), selection: $metric.allowsDecimal) {
                                        Text(L10n.string("form.metric.format.integer")).tag(false)
                                        Text(L10n.string("form.metric.format.decimal")).tag(true)
                                    }
                                    .accessibilityIdentifier("metricDefinitionFormat_\(metric.id.uuidString)")
                                    .frame(maxWidth: 200)
                                    Toggle(L10n.string("form.metric.required"), isOn: $metric.isRequired)
                                        .accessibilityIdentifier("metricDefinitionRequired_\(metric.id.uuidString)")
                                        .toggleStyle(.checkbox)
                                }
                            } else {
                                Text(L10n.format("form.metric.summary", metric.name, metric.unit, L10n.string(metric.allowsDecimal ? "form.metric.format.decimalShort" : "form.metric.format.integer"), L10n.string(metric.isRequired ? "form.metric.required" : "form.metric.optional")))
                                    .font(.subheadline.weight(.medium))
                                    .accessibilityIdentifier("metricDefinitionSummary_\(metric.id.uuidString)")
                            }
                            Toggle(L10n.string(metric.isActive ? "form.metric.active" : "form.metric.inactive"), isOn: $metric.isActive)
                                .accessibilityIdentifier("metricDefinitionActive_\(metric.id.uuidString)")
                                .toggleStyle(.switch)
                            // 未保存の追加行だけに取消ボタンを出す。保存済み項目は削除できない。
                            if metric.original == nil {
                                let draftID = metric.id
                                Button(L10n.string("form.metric.cancelAdd"), systemImage: "minus.circle") {
                                    metrics = MetricDefinitionEditing.removeUnsavedDraft(id: draftID, from: metrics)
                                }
                                .accessibilityIdentifier("cancelMetricDefinitionDraft_\(draftID.uuidString)")
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    Button(L10n.string("form.metric.add"), systemImage: "plus") {
                        metrics.append(MetricDefinitionDraft(name: "", unit: "", allowsDecimal: false, isRequired: true))
                    }
                    .accessibilityIdentifier("addMetricDefinitionButton")
                }
            }
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.string("common.cancel")) { dismiss() }
                Button(L10n.string("common.save")) {
                    if let error = onSave(metrics) { validationError = error } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("saveMetricDefinitionsButton")
            }
        }
        .padding(26)
        .frame(minWidth: 600, idealWidth: 670, minHeight: 450, idealHeight: 620)
        .tint(FormStyle.accent)
    }
}

struct WorkoutEntryDraft: Identifiable {
    let id = UUID()
    let exercise: Exercise
    let exerciseID: UUID
    let exerciseName: String
    let exerciseWasArchived: Bool
    let metricSnapshots: [MetricDefinitionSnapshot]
    var sets: [WorkoutSetDraft] = [WorkoutSetDraft()]
    // nilはV1またはV2 baseline未取得を表す。
    var historyBaseline: WorkoutEntryHistoryBaseline? = nil

    init(exercise: Exercise) {
        self.exercise = exercise
        exerciseID = exercise.id
        exerciseName = exercise.name
        exerciseWasArchived = exercise.isArchived
        metricSnapshots = Self.sortedSnapshots(exercise.metrics.filter(\.isActive).map(MetricDefinitionSnapshot.init))
    }

    private static func sortedSnapshots(_ snapshots: [MetricDefinitionSnapshot]) -> [MetricDefinitionSnapshot] {
        snapshots.sorted(by: metricSnapshotOrder)
    }

    fileprivate static func metricSnapshotOrder(_ lhs: MetricDefinitionSnapshot, _ rhs: MetricDefinitionSnapshot) -> Bool {
        if lhs.sortOrder == rhs.sortOrder { return lhs.id.uuidString < rhs.id.uuidString }
        return lhs.sortOrder < rhs.sortOrder
    }
}

struct WorkoutEntryHistoryBaseline: Equatable {
    let metrics: [MetricDefinitionSnapshot]
    let history: [UUID: MetricDefinitionHistoryBaseline]
}

struct WorkoutSetDraft: Identifiable {
    let id: UUID
    var values: [UUID: String] = [:]
    var parsedValues: [UUID: Int64?] = [:]

    init(values: [UUID: String] = [:]) {
        id = UUID()
        self.values = values
    }

    init(copying draft: WorkoutSetDraft) {
        id = UUID()
        values = draft.values
    }
}

enum WorkoutSetDraftEditing {
    static func duplicate(entryID: UUID, setID: UUID, in entries: inout [WorkoutEntryDraft]) {
        guard let entryIndex = entries.firstIndex(where: { $0.id == entryID }),
              let setIndex = entries[entryIndex].sets.firstIndex(where: { $0.id == setID }) else { return }
        entries[entryIndex].sets.insert(WorkoutSetDraft(copying: entries[entryIndex].sets[setIndex]), at: setIndex + 1)
    }

    static func remove(entryID: UUID, setID: UUID, from entries: inout [WorkoutEntryDraft]) {
        guard let entryIndex = entries.firstIndex(where: { $0.id == entryID }),
              let setIndex = entries[entryIndex].sets.firstIndex(where: { $0.id == setID }),
              entries[entryIndex].sets.count > 1 else { return }
        entries[entryIndex].sets.remove(at: setIndex)
    }

    static func validatedEntries(_ entries: [WorkoutEntryDraft]) -> Result<[WorkoutEntryDraft], WorkoutSetDraftValidationError> {
        for entry in entries {
            let metrics = entry.metricSnapshots
            let activeDefinitions: [MetricDefinition] = entry.exercise.metrics.filter { $0.isActive }
            let currentSnapshots: [MetricDefinitionSnapshot] = activeDefinitions.map { MetricDefinitionSnapshot($0) }
            let currentMetrics = currentSnapshots.sorted(by: WorkoutEntryDraft.metricSnapshotOrder)
            guard entry.exercise.id == entry.exerciseID, entry.exercise.name == entry.exerciseName,
                  !entry.exerciseWasArchived, !entry.exercise.isArchived, currentMetrics == metrics else {
                return .failure(WorkoutSetDraftValidationError(message: "\(entry.exerciseName)または記録項目が変更されています。入力内容はこの画面を開いている間は保持されますが、画面を閉じると消去されます。画面を開き直す前に数値を記録してください。"))
            }
            guard !metrics.isEmpty else {
                return .failure(WorkoutSetDraftValidationError(message: "\(entry.exerciseName)は有効な記録項目がないため、セットを保存できません。項目を復帰してから再度お試しください。"))
            }
            for (index, set) in entry.sets.enumerated() {
                for metric in metrics {
                    let raw = set.values[metric.id] ?? ""
                    let value = raw.isEmpty ? nil : MetricInput.parse(raw, allowsDecimal: metric.allowsDecimal)
                    if !raw.isEmpty && value == nil {
                        return .failure(WorkoutSetDraftValidationError(message: "\(entry.exerciseName)・セット\(index + 1)の「\(metric.name)」は0以上の有効な数値を入力してください。"))
                    }
                    if metric.isRequired && value == nil {
                        return .failure(WorkoutSetDraftValidationError(message: "\(entry.exerciseName)・セット\(index + 1)の「\(metric.name)」は必須です。"))
                    }
                }
            }
        }
        var validatedEntries = entries
        for entryIndex in validatedEntries.indices {
            for setIndex in validatedEntries[entryIndex].sets.indices {
                var parsed: [UUID: Int64?] = [:]
                for metric in validatedEntries[entryIndex].metricSnapshots {
                    let raw = validatedEntries[entryIndex].sets[setIndex].values[metric.id] ?? ""
                    parsed[metric.id] = raw.isEmpty ? nil : MetricInput.parse(raw, allowsDecimal: metric.allowsDecimal)
                }
                validatedEntries[entryIndex].sets[setIndex].parsedValues = parsed
            }
        }
        return .success(validatedEntries)
    }
}

struct WorkoutSetDraftValidationError: Error {
    let message: String
}

struct WorkoutForm: View {
    @Environment(\.dismiss) private var dismiss
    let exercises: [Exercise]
    var onSave: (Date, [WorkoutEntryDraft]) -> String?
    var makeEntryDraft: (Exercise) throws -> WorkoutEntryDraft
    @State private var day: Date
    @State private var entries: [WorkoutEntryDraft] = []
    @State private var selectedExerciseID: UUID?
    @State private var validationError: String?

    init(exercises: [Exercise], initialDay: Date? = nil, makeEntryDraft: @escaping (Exercise) throws -> WorkoutEntryDraft = { WorkoutEntryDraft(exercise: $0) }, onSave: @escaping (Date, [WorkoutEntryDraft]) -> String?) {
        self.exercises = exercises
        self.makeEntryDraft = makeEntryDraft
        self.onSave = onSave
        _day = State(initialValue: Calendar.current.startOfDay(for: initialDay ?? .now))
    }

    @ViewBuilder
    private func formHeading(eyebrow: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !eyebrow.isEmpty {
                Text(eyebrow).font(.caption.weight(.bold)).tracking(2).foregroundStyle(FormStyle.accent)
            }
            Text(title).font(.system(.title, design: .rounded).weight(.bold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.bottom, 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            formHeading(eyebrow: "", title: L10n.string("form.workout.create.title"), subtitle: L10n.string("form.workout.create.subtitle"))
            Form {
                DatePicker(L10n.string("form.workout.day"), selection: $day, in: ...Date.now, displayedComponents: .date)
                Section(L10n.string("form.workout.exercises")) {
                    if entries.isEmpty {
                        Text(L10n.string("form.workout.noExercises")).foregroundStyle(.secondary)
                    }
                    ForEach($entries) { $entry in
                        entryEditor(entry: $entry)
                    }
                    if !exercises.isEmpty {
                        HStack {
                            Picker(L10n.string("form.workout.selectExercise"), selection: $selectedExerciseID) {
                                Text(L10n.string("common.selectPrompt")).tag(UUID?.none)
                                ForEach(exercises) { exercise in Text(exercise.name).tag(Optional(exercise.id)) }
                            }.accessibilityIdentifier("exercisePicker")
                            Button(L10n.string("common.add")) { addSelectedExercise() }.disabled(selectedExerciseID == nil).accessibilityIdentifier("addExerciseToWorkoutButton")
                        }
                    }
                }
            }
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.string("common.cancel")) { dismiss() }
                Button(L10n.string("common.save")) { save() }.keyboardShortcut(.defaultAction).disabled(entries.isEmpty)
                    .accessibilityIdentifier("saveWorkoutButton")
            }
        }.padding(26).frame(minWidth: 620, idealWidth: 680, minHeight: 600, idealHeight: 700)
            .tint(FormStyle.accent)
            .onAppear { selectedExerciseID = exercises.first?.id }
    }

    @ViewBuilder private func entryEditor(entry: Binding<WorkoutEntryDraft>) -> some View {
        let metrics = entry.wrappedValue.metricSnapshots
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(entry.wrappedValue.exerciseName).font(.headline)
                Spacer()
                Button(L10n.string("form.workout.removeExercise"), role: .destructive) {
                    entries.removeAll { $0.id == entry.wrappedValue.id }
                }
            }
            ForEach(entry.wrappedValue.sets) { set in
                let setIndex = entry.wrappedValue.sets.firstIndex(where: { $0.id == set.id }) ?? 0
                VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.format("form.workout.setNumber", setIndex + 1)).font(.headline)
                        Spacer()
                        Button(L10n.string("common.duplicate")) { WorkoutSetDraftEditing.duplicate(entryID: entry.wrappedValue.id, setID: set.id, in: &entries) }
                            .accessibilityLabel(L10n.format("form.workout.duplicateSet.accessibility", entry.wrappedValue.exercise.name, setIndex + 1))
                            .accessibilityIdentifier("duplicateSet_\(set.id.uuidString)")
                        if entry.wrappedValue.sets.count > 1 {
                            Button(L10n.string("common.delete"), role: .destructive) { WorkoutSetDraftEditing.remove(entryID: entry.wrappedValue.id, setID: set.id, from: &entries) }
                        }
                    }
                    ForEach(metrics, id: \.id) { metric in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(L10n.format("form.workout.metric.label", metric.name, metric.unit, metric.isRequired ? "*" : ""))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            TextField(L10n.string(metric.allowsDecimal ? "form.workout.value.decimal" : "form.workout.value.integer"), text: valueBinding(entry: entry, setID: set.id, metric: metric.id))
                                .frame(minWidth: 100, maxWidth: 180)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("set\(setIndex + 1)_metric_\(metric.name)")
                        }
                    }
                }
                .padding(14)
                .overlay(alignment: .top) {
                    Rectangle().fill(.primary.opacity(0.12)).frame(height: 1)
                }
            }
            Button(L10n.string("form.workout.addSet"), systemImage: "plus") { entry.wrappedValue.sets.append(WorkoutSetDraft()) }.accessibilityIdentifier("addSetButton")
        }.padding(.vertical, 8)
    }

    private func valueBinding(entry: Binding<WorkoutEntryDraft>, setID: UUID, metric: UUID) -> Binding<String> {
        Binding(get: {
            entry.wrappedValue.sets.first(where: { $0.id == setID })?.values[metric] ?? ""
        }, set: { text in
            guard let index = entry.wrappedValue.sets.firstIndex(where: { $0.id == setID }) else { return }
            entry.wrappedValue.sets[index].values[metric] = text
        })
    }

    private func addSelectedExercise() {
        guard let selectedExerciseID,
              let exercise = exercises.first(where: { $0.id == selectedExerciseID }),
              !entries.contains(where: { $0.exercise.id == exercise.id }) else { return }
        do { entries.append(try makeEntryDraft(exercise)); validationError = nil }
        catch { validationError = error.localizedDescription; return }
        self.selectedExerciseID = exercises.first(where: { candidate in !entries.contains(where: { $0.exercise.id == candidate.id }) })?.id
    }

    private func save() {
        let calendar = Calendar.current
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: .now) else { validationError = L10n.string("form.workout.validation.dayNotFuture"); return }
        let validatedEntries: [WorkoutEntryDraft]
        switch WorkoutSetDraftEditing.validatedEntries(entries) {
        case .failure(let error): validationError = error.message; return
        case .success(let result): validatedEntries = result
        }
        if let error = onSave(day, validatedEntries) {
            validationError = error
        } else {
            dismiss()
        }
    }

    private static func parseValue(_ text: String, allowsDecimal: Bool) -> Int64? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              normalized.range(of: allowsDecimal ? #"^[0-9]+(?:\.[0-9]{1,3})?$"# : #"^[0-9]+$"#, options: .regularExpression) != nil,
              let decimal = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), decimal >= 0 else { return nil }
        var scaled = decimal * Decimal(1000)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded == scaled, let number = Int64(NSDecimalNumber(decimal: rounded).stringValue),
              allowsDecimal || number % 1000 == 0 else { return nil }
        return number
    }

}

struct WorkoutValueEditForm: View {
    @Environment(\.dismiss) private var dismiss
    let workout: Workout
    let exercises: [Exercise]
    var onSave: (Date, [WorkoutValueEditDraft], [WorkoutSetAdditionDraft], WorkoutAdditionBaseline) -> String?
    var makeAdditionDraft: (ExerciseRecord, Exercise) throws -> WorkoutSetAdditionDraft?
    var onDeleteSet: (WorkoutSetDeletionTarget) -> String?
    var captureSetDeletionTarget: (Workout, ExerciseRecord, SetRecord) throws -> WorkoutSetDeletionTarget
    var onDeleteRecord: (WorkoutRecordDeletionTarget) -> String?
    var captureRecordDeletionTarget: (Workout, ExerciseRecord) throws -> WorkoutRecordDeletionTarget
    @State private var drafts: [WorkoutValueEditDraft]
    @State private var baseline: WorkoutAdditionBaseline
    @State private var day: Date
    @State private var validationError: String?
    @State private var additions = WorkoutSetAdditionDrafts()
    @State private var pendingSetDeletion: WorkoutSetDeletionTarget?
    @State private var pendingRecordDeletion: WorkoutRecordDeletionTarget?

    init(workout: Workout, exercises: [Exercise], onSave: @escaping (Date, [WorkoutValueEditDraft], [WorkoutSetAdditionDraft], WorkoutAdditionBaseline) -> String?, makeAdditionDraft: @escaping (ExerciseRecord, Exercise) throws -> WorkoutSetAdditionDraft? = { record, exercise in WorkoutValueEditing.appendSetDraft(for: record, exercise: exercise) }, onDeleteSet: @escaping (WorkoutSetDeletionTarget) -> String? = { _ in "削除を利用できません。" }, captureSetDeletionTarget: @escaping (Workout, ExerciseRecord, SetRecord) throws -> WorkoutSetDeletionTarget = { workout, record, set in WorkoutSetDeletionTarget(workout: workout, record: record, set: set) }, onDeleteRecord: @escaping (WorkoutRecordDeletionTarget) -> String? = { _ in "削除を利用できません。" }, captureRecordDeletionTarget: @escaping (Workout, ExerciseRecord) throws -> WorkoutRecordDeletionTarget = { workout, record in WorkoutRecordDeletionTarget(workout: workout, record: record) }) {
        self.workout = workout
        self.exercises = exercises
        self.onSave = onSave
        self.makeAdditionDraft = makeAdditionDraft
        self.onDeleteSet = onDeleteSet
        self.captureSetDeletionTarget = captureSetDeletionTarget
        self.onDeleteRecord = onDeleteRecord
        self.captureRecordDeletionTarget = captureRecordDeletionTarget
        _drafts = State(initialValue: WorkoutValueEditing.drafts(for: workout))
        _baseline = State(initialValue: WorkoutAdditionBaseline(workout))
        let storedDay = WorkoutValueEditing.date(from: workout.day)
        _day = State(initialValue: storedDay ?? Calendar.current.startOfDay(for: .now))
        _validationError = State(initialValue: storedDay == nil ? WorkoutValueEditError.invalidStoredDay.localizedDescription : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string("form.workout.edit.title")).font(.system(.title, design: .rounded).weight(.bold))
                Text(L10n.string("form.workout.edit.subtitle"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Form {
                DatePicker(L10n.string("form.workout.day"), selection: $day, in: ...Date.now, displayedComponents: .date)
                    .disabled(WorkoutValueEditing.date(from: workout.day) == nil)
                ForEach(workout.records.sorted { $0.sortOrder < $1.sortOrder }) { record in
                    Section(record.exerciseName) {
                        Button(L10n.string("form.workout.deleteRecord"), role: .destructive) {
                            do { pendingRecordDeletion = try captureRecordDeletionTarget(workout, record) }
                            catch { validationError = error.localizedDescription }
                        }
                        ForEach(record.sets.sorted { $0.sortOrder < $1.sortOrder }) { set in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.format("form.workout.setNumber", set.sortOrder)).font(.headline)
                                Button(L10n.string("form.workout.deleteSet"), role: .destructive) {
                                    do { pendingSetDeletion = try captureSetDeletionTarget(workout, record, set) }
                                    catch { validationError = error.localizedDescription }
                                }
                                .accessibilityIdentifier("deleteWorkoutSet_\(set.id.uuidString)")
                                ForEach(drafts.indices.filter { index in
                                    set.values.contains { $0.id == drafts[index].valueID }
                                }, id: \.self) { index in
                                    HStack {
                                        Text(L10n.format("form.workout.metric.label", drafts[index].name, drafts[index].unit, drafts[index].isRequired ? "*" : ""))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        TextField(L10n.string(drafts[index].allowsDecimal ? "form.workout.value.decimal" : "form.workout.value.integer"), text: $drafts[index].text)
                                            .frame(minWidth: 100, maxWidth: 180)
                                            .textFieldStyle(.roundedBorder)
                                            .accessibilityLabel(L10n.format("form.workout.metric.accessibility", drafts[index].name, drafts[index].unit, L10n.string(drafts[index].isRequired ? "form.metric.required" : "form.metric.optional")))
                                            .accessibilityIdentifier("edit_set\(set.sortOrder)_metric_\(drafts[index].name)")
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        ForEach(additions.items.filter { $0.recordID == record.id }) { addition in
                            VStack(alignment: .leading, spacing: 8) {
                                let additionIndex = additions.items.filter { $0.recordID == record.id }.firstIndex(where: { $0.id == addition.id }) ?? 0
                                Text(L10n.format("form.workout.addedSet.unsaved", additionIndex + 1)).font(.headline)
                                if addition.metrics.isEmpty {
                                    Text(L10n.string("form.workout.noActiveMetrics.short"))
                                        .foregroundStyle(.red)
                                }
                                ForEach(addition.metrics, id: \.id) { metric in
                                    HStack {
                                        Text(L10n.format("form.workout.metric.label", metric.name, metric.unit, metric.isRequired ? "*" : ""))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        TextField(L10n.string(metric.allowsDecimal ? "form.workout.value.decimal" : "form.workout.value.integer"), text: additionBinding(draftID: addition.id, metric: metric))
                                            .frame(minWidth: 100, maxWidth: 180).textFieldStyle(.roundedBorder)
                                            .accessibilityIdentifier("addedSetMetric_\(addition.id.uuidString)_\(metric.id.uuidString)")
                                    }
                                }
                                Button(L10n.string("form.workout.cancelAddition"), role: .destructive) {
                                    additions.cancel(id: addition.id)
                                }
                                if exercises.contains(where: { $0.id == record.exerciseID && !$0.isArchived }) {
                                    Button(L10n.string("common.duplicate")) { additions.duplicate(id: addition.id) }
                                        .accessibilityLabel(L10n.format("form.workout.duplicateAddedSet.accessibility", additionIndex + 1))
                                        .accessibilityIdentifier("duplicateAdditionSet_\(addition.id.uuidString)")
                                }
                            }.padding(.vertical, 4)
                        }
                        if let exercise = exercises.first(where: { $0.id == record.exerciseID && !$0.isArchived }) {
                            if exercise.metrics.contains(where: \.isActive) {
                                Button(L10n.string("form.workout.addSet"), systemImage: "plus") {
                                    do { if let draft = try makeAdditionDraft(record, exercise) { additions.append(draft) } }
                                    catch { validationError = error.localizedDescription }
                                }
                                .accessibilityIdentifier("addWorkoutSet_\(record.id.uuidString)")
                            } else {
                                Text(L10n.string("form.workout.noActiveMetrics.restore"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.string("common.cancel")) { dismiss() }
                Button(L10n.string("common.save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveWorkoutEditsButton")
                    .disabled(WorkoutValueEditing.date(from: workout.day) == nil)
            }
        }
        .padding(26)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 500, idealHeight: 620)
        .tint(FormStyle.accent)
        .confirmationDialog(L10n.string("form.workout.confirmDeleteSet.title"), isPresented: Binding(get: { pendingSetDeletion != nil }, set: { if !$0 { pendingSetDeletion = nil } }), titleVisibility: .visible) {
            Button(L10n.string("form.workout.deleteSet"), role: .destructive) { confirmSetDeletion() }
                .accessibilityIdentifier("confirmDeleteWorkoutSet_\(pendingSetDeletion?.setID.uuidString ?? "none")")
            Button(L10n.string("common.cancel"), role: .cancel) { pendingSetDeletion = nil }
        } message: {
            if let target = pendingSetDeletion {
                let record = target.recordSnapshot
                let set = record.sets.first { $0.id == target.setID }
                Text(L10n.format("form.workout.confirmDeleteSet.message", target.workoutDay, record.exerciseName, set?.sortOrder ?? 0, set.map(Self.valueSummary) ?? L10n.string("form.workout.noValues"), L10n.string(record.sets.count == 1 ? "form.workout.deleteSet.lastSetEffect" : "form.workout.deleteSet.otherSetsRemain"), L10n.string(target.workoutRecords.count == 1 && record.sets.count == 1 ? "form.workout.deleteSet.lastRecordEffect" : "form.workout.deleteSet.workoutRemains"), L10n.string("form.workout.deletion.irreversible")))
            }
        }
        .confirmationDialog(L10n.string("form.workout.confirmDeleteRecord.title"), isPresented: Binding(get: { pendingRecordDeletion != nil }, set: { if !$0 { pendingRecordDeletion = nil } }), titleVisibility: .visible) {
            Button(L10n.string("form.workout.deleteRecord"), role: .destructive) { confirmRecordDeletion() }
                .accessibilityIdentifier("confirmDeleteWorkoutRecord_\(pendingRecordDeletion?.record.id.uuidString ?? "none")")
            Button(L10n.string("common.cancel"), role: .cancel) { pendingRecordDeletion = nil }
        } message: {
            if let target = pendingRecordDeletion {
                let record = target.record
                Text(L10n.format("form.workout.confirmDeleteRecord.message", target.workoutDay, record.exerciseName, record.sets.count, record.sets.sorted { $0.sortOrder < $1.sortOrder }.map { L10n.format("form.workout.setValueSummary", $0.sortOrder, Self.valueSummary($0)) }.joined(separator: "\n"), L10n.string(target.workoutRecords.count == 1 ? "form.workout.deleteRecord.lastEffect" : "form.workout.deleteRecord.otherRecordsRemain"), L10n.string("form.workout.deletion.irreversible")))
            }
        }
    }

    private func save() {
        guard WorkoutValueEditing.date(from: workout.day) != nil else {
            validationError = WorkoutValueEditError.invalidStoredDay.localizedDescription
            return
        }

        switch WorkoutValueEditing.validatedValues(from: drafts) {
        case .failure(let error):
            validationError = error.localizedDescription
        case .success:
            if let error = onSave(day, drafts, additions.items, baseline) {
                validationError = error
            } else {
                dismiss()
            }
        }
    }

    private func confirmSetDeletion() {
        guard let target = pendingSetDeletion else { return }
        pendingSetDeletion = nil
        let originalDrafts = WorkoutValueEditing.drafts(for: workout)
        guard let originalDay = WorkoutValueEditing.date(from: workout.day),
              WorkoutValueEditing.deletionDraftsAreClean(drafts, originalDrafts: originalDrafts, day: day, originalDay: originalDay, additions: additions.items) else {
            validationError = L10n.string("form.workout.validation.unsavedBeforeDelete")
            return
        }
        if let error = onDeleteSet(target) { validationError = error }
        else { dismiss() }
    }

    private func confirmRecordDeletion() {
        guard let target = pendingRecordDeletion else { return }
        pendingRecordDeletion = nil
        let originalDrafts = WorkoutValueEditing.drafts(for: workout)
        guard let originalDay = WorkoutValueEditing.date(from: workout.day),
              WorkoutValueEditing.deletionDraftsAreClean(drafts, originalDrafts: originalDrafts, day: day, originalDay: originalDay, additions: additions.items) else {
            validationError = L10n.string("form.workout.validation.unsavedBeforeDelete")
            return
        }
        if let error = onDeleteRecord(target) { validationError = error } else { dismiss() }
    }

    private static func valueSummary(_ set: WorkoutSetSnapshot) -> String {
        let summary = set.values.map { value in
            let amount = value.scaledValue.map { NSDecimalNumber(decimal: Decimal($0) / Decimal(1000)).stringValue } ?? L10n.string("form.workout.value.unentered")
            return L10n.format("form.workout.valueSummary", value.name, amount, value.unit)
        }.joined(separator: L10n.string("form.workout.valueSummary.separator"))
        return summary.isEmpty ? L10n.string("form.workout.noValues") : summary
    }

    private func additionBinding(draftID: UUID, metric: WorkoutSetMetricDraft) -> Binding<String> {
        Binding(get: {
            additions.value(draftID: draftID, metricID: metric.id)
        }, set: { value in
            additions.setValue(value, draftID: draftID, metricID: metric.id)
        })
    }

}
