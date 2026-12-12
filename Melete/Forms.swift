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
                        validationError = ExerciseManagementErrorText.message(for: ExerciseNameEditError.emptyName, operation: .renameExercise)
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
                return .failure(WorkoutSetDraftValidationError(reason: .exerciseOrMetricsChanged(exerciseName: entry.exerciseName)))
            }
            guard !metrics.isEmpty else {
                return .failure(WorkoutSetDraftValidationError(reason: .noActiveMetrics(exerciseName: entry.exerciseName)))
            }
            for (index, set) in entry.sets.enumerated() {
                for metric in metrics {
                    let raw = set.values[metric.id] ?? ""
                    let value = raw.isEmpty ? nil : MetricInput.parse(raw, allowsDecimal: metric.allowsDecimal)
                    if !raw.isEmpty && value == nil {
                        return .failure(WorkoutSetDraftValidationError(reason: .invalidNumber(exerciseName: entry.exerciseName, setNumber: index + 1, metricName: metric.name)))
                    }
                    if metric.isRequired && value == nil {
                        return .failure(WorkoutSetDraftValidationError(reason: .requiredValueMissing(exerciseName: entry.exerciseName, setNumber: index + 1, metricName: metric.name)))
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

// 入力の検証で見つかった問題。種類と値（種目名・セット番号・項目名）だけを持ち、表示文は表示するときに表示言語で作る。
// 種目名・項目名は利用者が付けた名前なので翻訳しない
struct WorkoutSetDraftValidationError: Error, Equatable {
    enum Reason: Equatable {
        // 種目・記録項目が画面を開いた後に変わった（入力は画面を閉じると消える）
        case exerciseOrMetricsChanged(exerciseName: String)
        // 有効な記録項目が1つもない
        case noActiveMetrics(exerciseName: String)
        // 0以上の数値として読めない値（setNumberは1から数える）
        case invalidNumber(exerciseName: String, setNumber: Int, metricName: String)
        // 必須の項目が空
        case requiredValueMissing(exerciseName: String, setNumber: Int, metricName: String)
    }

    let reason: Reason

    // 画面に出す文。起動時に決めた表示言語を使う
    var message: String { message(localizer: L10n.current) }

    // テストで言語を固定できるよう、Localizerを受け取る版
    func message(localizer: Localizer) -> String {
        switch reason {
        case let .exerciseOrMetricsChanged(exerciseName):
            localizer.format("form.workout.validation.exerciseChanged", exerciseName)
        case let .noActiveMetrics(exerciseName):
            localizer.format("form.workout.validation.noActiveMetrics", exerciseName)
        case let .invalidNumber(exerciseName, setNumber, metricName):
            localizer.format("form.workout.validation.invalidNumber", exerciseName, setNumber, metricName)
        case let .requiredValueMissing(exerciseName, setNumber, metricName):
            localizer.format("form.workout.validation.required", exerciseName, setNumber, metricName)
        }
    }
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
        catch { validationError = WorkoutCreationErrorText.message(for: error, operation: .addEntry); return }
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

enum WorkoutCreationErrorText {
    enum Operation {
        case saveWorkout
        case addEntry
    }

    static func message(for error: Error, operation: Operation = .saveWorkout, localizer: Localizer = L10n.current) -> String {
        switch operation {
        case .saveWorkout:
            return saveWorkoutMessage(for: error, localizer: localizer)
        case .addEntry:
            // Draftの準備は保存を行わない。原因や未知の生エラーは表示せず、既存入力が維持されることを伝える。
            return localizer.string("form.workout.addEntryError")
        }
    }

    private static func saveWorkoutMessage(for error: Error, localizer: Localizer) -> String {
        let key: String
        switch error {
        case let error as WorkoutCreationV1Error:
            switch error {
            case .unsavedContext: key = "form.workout.createError.unsavedContext"
            case .invalidEntries: key = "form.workout.createError.invalidEntries"
            case .staleDefinition: key = "form.workout.createError.staleDefinition"
            case .duplicateExerciseName: key = "form.workout.createError.duplicateExerciseName"
            }
        case let error as WorkoutCreationV2Error:
            switch error {
            case .unsavedContext: key = "form.workout.createError.unsavedContext"
            case .invalidEntries: key = "form.workout.createError.invalidEntries"
            case .missingReference: key = "form.workout.createError.missingReference"
            case .ambiguousMetric: key = "form.workout.createError.ambiguousMetric"
            }
        case let error as StoreWriteLockError:
            switch error {
            case .busy: key = "form.workout.createError.lockBusy"
            case .unavailable: key = "form.workout.createError.lockUnavailable"
            }
        case let error as MetricValueRevisionLinkingError:
            switch error {
            case .missingEntity, .metricMismatch, .valueAlreadyLinked: key = "form.workout.createError.revisionLink"
            case .duplicateRevision: key = "form.workout.createError.duplicateRevision"
            case .snapshotMismatch: key = "form.workout.createError.snapshotMismatch"
            }
        default: key = "form.workout.createError.unexpected"
        }
        return localizer.string(key)
    }
}

// 運動記録の編集（日付・数値・追加セットの保存）、セットの追加、セット・種目記録・運動全体の削除に失敗したときに画面へ出す文。
// Models.swift の各エラーの errorDescription はAIの承認の流れなどでも使われ得るため変えず、この画面の表示だけを型ごとに翻訳する。
// 文は「理由」＋「何をしていないか（操作ごと）」＋「次にすること」で組み立てる。種目名・項目名は利用者の値なので翻訳しない
enum WorkoutRecordErrorText {
    enum Operation: Equatable {
        // 編集画面の保存（日付・数値・追加セット）
        case saveEdits
        // 「セットを追加」で入力欄を用意する（保存はしない）
        case addSet(hasUnsavedInput: Bool)
        // セット削除の確認を開く（まだ削除しない）
        case prepareSetDeletion(hasUnsavedInput: Bool)
        case deleteSet
        // 種目記録削除の確認を開く（まだ削除しない）
        case prepareRecordDeletion(hasUnsavedInput: Bool)
        case deleteRecord
        // 履歴の削除ボタンで運動全体の削除確認を開く（まだ削除しない）
        case prepareWorkoutDeletion
        case deleteWorkout

        // 編集画面に保存していない入力（日付・数値・追加セット）があるか
        var hasUnsavedInput: Bool {
            switch self {
            case .saveEdits: true
            case let .addSet(hasUnsavedInput), let .prepareSetDeletion(hasUnsavedInput), let .prepareRecordDeletion(hasUnsavedInput): hasUnsavedInput
            // セット・種目記録の削除は、編集画面に未保存の入力が無いことを確かめてから実行する。履歴の画面には入力欄が無い
            case .deleteSet, .deleteRecord, .prepareWorkoutDeletion, .deleteWorkout: false
            }
        }

        // 履歴の画面からの運動全体の削除か（編集画面からの操作と、次にすることの案内を分ける）
        var isFromHistory: Bool {
            switch self {
            case .prepareWorkoutDeletion, .deleteWorkout: true
            default: false
            }
        }
    }

    /// 既知のエラーは翻訳した文を返す。それ以外は、エラー自身の説明（日本語のまま・macOSの言語のもの）を出さず、表示言語の汎用の文にする
    static func message(for error: Error, operation: Operation, localizer: Localizer = L10n.current) -> String {
        let outcome = outcome(operation, localizer: localizer)
        switch error {
        case let error as WorkoutValueEditError:
            return message(for: error, outcome: outcome, operation: operation, localizer: localizer)
        case let error as WorkoutValueEditingV2Error:
            switch error {
            case .workoutContextMismatch: return reopenMessage("workoutRecord.error.wrongContext", outcome, operation, localizer: localizer)
            }
        // V2の保存・セットの追加は、未保存の変更を WorkoutCreationV2Error で拒否する。ほかのcaseは新規作成側なので汎用の文にする
        case WorkoutCreationV2Error.unsavedContext:
            return reopenMessage("main.exercises.error.unsavedContext", outcome, operation, localizer: localizer)
        // セット・種目記録・運動全体の削除はどれも WorkoutSetDeletionError を投げる（種目記録の削除専用のエラー型は無い）
        case let error as WorkoutSetDeletionError:
            switch error {
            case .unsavedContext: return reopenMessage("main.exercises.error.unsavedContext", outcome, operation, localizer: localizer)
            case .changed:
                let key = operation.isFromHistory ? "workoutRecord.error.deletion.changed.history" : "workoutRecord.error.deletion.changed"
                return reopenMessage(key, outcome, operation, localizer: localizer)
            }
        case let error as WorkoutDeletionError:
            switch error {
            case .notFound: return localizer.format("workoutRecord.error.deletion.notFound", outcome)
            }
        // V2で追加セットの値を項目の改定に結び付けるときのエラー
        case let error as MetricValueRevisionLinkingError:
            let key = switch error {
            case .missingEntity: "workoutRecord.error.revisionLink.missingEntity"
            case .metricMismatch: "workoutRecord.error.revisionLink.metricMismatch"
            case .valueAlreadyLinked: "workoutRecord.error.revisionLink.valueAlreadyLinked"
            case .duplicateRevision: "main.metrics.error.duplicateRevision"
            case .snapshotMismatch: "main.metrics.error.snapshotMismatch"
            }
            return reopenMessage(key, outcome, operation, localizer: localizer)
        // ロックを取れないときは照合・保存・削除の前に止まるため、何もしていないことと次にすることを伝える
        case let error as StoreWriteLockError:
            switch error {
            case .busy: return localizer.format("main.exercises.error.storeBusy", outcome)
            case .unavailable: return localizer.format("main.exercises.error.storeUnavailable", outcome)
            }
        default:
            return localizer.string("common.error.unexpected")
        }
    }

    /// 編集画面を開いた時点で保存済みの運動日が不正なときの案内（まだ何も操作していないので、保存の失敗とは書かない）
    static func invalidStoredDayNotice(localizer: Localizer = L10n.current) -> String {
        localizer.string("workoutRecord.notice.invalidStoredDay")
    }

    private static func message(for error: WorkoutValueEditError, outcome: String, operation: Operation, localizer: Localizer) -> String {
        switch error {
        // 入力の誤りは、新規記録の入力画面と同じ文に「何をしていないか」を続ける
        case let .invalid(exerciseName, setOrder, metricName):
            return localizer.format("workoutRecord.error.validationWithOutcome",
                                    localizer.format("form.workout.validation.invalidNumber", exerciseName, setOrder, metricName), outcome)
        case let .required(exerciseName, setOrder, metricName):
            return localizer.format("workoutRecord.error.validationWithOutcome",
                                    localizer.format("form.workout.validation.required", exerciseName, setOrder, metricName), outcome)
        case .futureDay:
            return localizer.format("workoutRecord.error.validationWithOutcome", localizer.string("form.workout.validation.dayNotFuture"), outcome)
        case .invalidDrafts: return localizer.format("workoutRecord.error.invalidDrafts", outcome)
        case .invalidStoredDay: return reopenMessage("workoutRecord.error.invalidStoredDay", outcome, operation, localizer: localizer)
        case .exerciseUnavailable: return reopenMessage("workoutRecord.error.exerciseUnavailable", outcome, operation, localizer: localizer)
        case .metricsChanged:
            // セットの入力欄を用意するとき（V2）と、保存するときで文を分ける
            if case .addSet = operation { return reopenMessage("workoutRecord.error.metricsChanged.addSet", outcome, operation, localizer: localizer) }
            return reopenMessage("workoutRecord.error.metricsChanged.save", outcome, operation, localizer: localizer)
        case .duplicateAdditionDraft: return reopenMessage("workoutRecord.error.duplicateAdditionDraft", outcome, operation, localizer: localizer)
        case .setOrderOverflow: return localizer.format("workoutRecord.error.setOrderOverflow", outcome)
        case .emptySetMetrics: return localizer.format("workoutRecord.error.emptySetMetrics", outcome)
        case .storedValueMismatch: return reopenMessage("workoutRecord.error.storedValueMismatch", outcome, operation, localizer: localizer)
        case .unsavedContext: return reopenMessage("main.exercises.error.unsavedContext", outcome, operation, localizer: localizer)
        // V1の保存では、開いた後の別の画面などでの変更（競合）も、保存先の取り違えもこのcaseになる
        case .workoutContextMismatch: return reopenMessage("workoutRecord.error.changedOrWrongContext", outcome, operation, localizer: localizer)
        }
    }

    // 操作ごとの「何をしていないか」。編集画面に入力がある操作では、入力が残っていることも続ける
    private static func outcome(_ operation: Operation, localizer: Localizer) -> String {
        let key = switch operation {
        case .saveEdits: "workoutRecord.outcome.saveEdits"
        case .addSet: "workoutRecord.outcome.addSet"
        case .prepareSetDeletion, .deleteSet: "workoutRecord.outcome.deleteSet"
        case .prepareRecordDeletion, .deleteRecord: "workoutRecord.outcome.deleteRecord"
        case .prepareWorkoutDeletion, .deleteWorkout: "workoutRecord.outcome.deleteWorkout"
        }
        let base = localizer.string(key)
        return operation.hasUnsavedInput ? localizer.format("workoutRecord.outcome.withInputRemaining", base) : base
    }

    // 画面を開き直す・閉じるよう案内する文。編集画面の入力は閉じると消える（Stateを持つのは画面だけ）ため、
    // 入力がある操作では、閉じる前に控えるよう続ける（種目の管理画面と同じ警告文を使う）
    private static func reopenMessage(_ key: String, _ outcome: String, _ operation: Operation, localizer: Localizer) -> String {
        let message = localizer.format(key, outcome)
        guard operation.hasUnsavedInput else { return message }
        return localizer.format("main.exercises.error.withInputLossWarning", message)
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

    init(workout: Workout, exercises: [Exercise], onSave: @escaping (Date, [WorkoutValueEditDraft], [WorkoutSetAdditionDraft], WorkoutAdditionBaseline) -> String?, makeAdditionDraft: @escaping (ExerciseRecord, Exercise) throws -> WorkoutSetAdditionDraft? = { record, exercise in WorkoutValueEditing.appendSetDraft(for: record, exercise: exercise) }, onDeleteSet: @escaping (WorkoutSetDeletionTarget) -> String? = { _ in L10n.string("form.workout.deletion.unavailable") }, captureSetDeletionTarget: @escaping (Workout, ExerciseRecord, SetRecord) throws -> WorkoutSetDeletionTarget = { workout, record, set in WorkoutSetDeletionTarget(workout: workout, record: record, set: set) }, onDeleteRecord: @escaping (WorkoutRecordDeletionTarget) -> String? = { _ in L10n.string("form.workout.deletion.unavailable") }, captureRecordDeletionTarget: @escaping (Workout, ExerciseRecord) throws -> WorkoutRecordDeletionTarget = { workout, record in WorkoutRecordDeletionTarget(workout: workout, record: record) }) {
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
        _validationError = State(initialValue: storedDay == nil ? WorkoutRecordErrorText.invalidStoredDayNotice() : nil)
    }

    // 日付・数値・追加セットに保存していない入力があるか（削除前の確認と同じ基準）。
    // 保存済みの運動日が不正で比べられないときは、入力が消える警告を落とさないよう「ある」として扱う
    private var hasUnsavedInput: Bool {
        guard let originalDay = WorkoutValueEditing.date(from: workout.day) else { return true }
        return !WorkoutValueEditing.deletionDraftsAreClean(drafts, originalDrafts: WorkoutValueEditing.drafts(for: workout), day: day, originalDay: originalDay, additions: additions.items)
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
                            catch { validationError = WorkoutRecordErrorText.message(for: error, operation: .prepareRecordDeletion(hasUnsavedInput: hasUnsavedInput)) }
                        }
                        ForEach(record.sets.sorted { $0.sortOrder < $1.sortOrder }) { set in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.format("form.workout.setNumber", set.sortOrder)).font(.headline)
                                Button(L10n.string("form.workout.deleteSet"), role: .destructive) {
                                    do { pendingSetDeletion = try captureSetDeletionTarget(workout, record, set) }
                                    catch { validationError = WorkoutRecordErrorText.message(for: error, operation: .prepareSetDeletion(hasUnsavedInput: hasUnsavedInput)) }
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
                                    catch { validationError = WorkoutRecordErrorText.message(for: error, operation: .addSet(hasUnsavedInput: hasUnsavedInput)) }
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
            validationError = WorkoutRecordErrorText.invalidStoredDayNotice()
            return
        }

        switch WorkoutValueEditing.validatedValues(from: drafts) {
        case .failure(let error):
            validationError = WorkoutRecordErrorText.message(for: error, operation: .saveEdits)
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
        // 履歴のセット行と同じ表示にする（未入力には単位を付けない）
        let summary = set.values.map { value in
            WorkoutHistoryText.value(name: value.name, scaledValue: value.scaledValue, unit: value.unit)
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
