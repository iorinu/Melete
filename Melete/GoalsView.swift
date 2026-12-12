import SwiftData
import SwiftUI

private enum GoalStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

// 体重のストアの記録を読み、子の画面に渡す。目標の画面は目標のストアを環境に持つため、体重は別の環境で読んでから渡す
struct BodyWeightEntriesReader<Content: View>: View {
    @Query(sort: \BodyWeight.day, order: .reverse) private var entries: [BodyWeight]
    let content: ([BodyWeight]) -> Content

    var body: some View { content(entries) }
}

// 目標の表示用の文
enum GoalText {
    static func value(_ scaled: Int64, unit: String) -> String {
        "\(WorkoutAnalysis.formatted(scaled))\(unit)"
    }

    static func title(_ goal: GoalSnapshot) -> String {
        switch goal.kind {
        case .exercise:
            guard let exercise = goal.exercise else { return L10n.string("goals.title.exerciseFallback") }
            var text = L10n.format("goals.title.exercise", exercise.exerciseName, exercise.target.name, value(exercise.target.scaled, unit: exercise.target.unit))
            if let condition = exercise.condition {
                text += L10n.format("goals.title.exerciseCondition", condition.name, value(condition.scaled, unit: condition.unit))
            }
            return text
        case .bodyWeight:
            guard let weight = goal.bodyWeight else { return L10n.string("goals.title.bodyWeightFallback") }
            return L10n.format(weight.direction == .decrease ? "goals.title.bodyWeight.decrease" : "goals.title.bodyWeight.increase", value(weight.targetScaled, unit: BodyWeightInput.unit))
        case .frequency:
            return L10n.format("goals.title.frequency", L10n.format("goals.quantity.daysPerWeek", goal.daysPerWeek ?? 1))
        case .continuation:
            return L10n.format(
                "goals.title.continuation",
                L10n.format("goals.quantity.daysPerWeek", goal.daysPerWeek ?? 1),
                L10n.format("goals.quantity.months", goal.months ?? 1)
            )
        case nil:
            return L10n.string("goals.title.unknown")
        }
    }

    // 種類・方向の表示名。保存値（rawValue）は変えず、画面に出す名前だけを翻訳する
    static func kindTitle(_ kind: GoalKind, localizer: Localizer = L10n.current) -> String {
        switch kind {
        case .exercise: localizer.string("goals.kind.exercise")
        case .bodyWeight: localizer.string("goals.kind.bodyWeight")
        case .frequency: localizer.string("goals.kind.frequency")
        case .continuation: localizer.string("goals.kind.continuation")
        }
    }

    static func directionTitle(_ direction: BodyWeightGoalDirection, localizer: Localizer = L10n.current) -> String {
        switch direction {
        case .decrease: localizer.string("goals.direction.decrease")
        case .increase: localizer.string("goals.direction.increase")
        }
    }

    static func details(_ goal: GoalSnapshot, progress: GoalProgress) -> [String] {
        var lines: [String] = []
        switch goal.kind {
        case .exercise:
            if let best = progress.currentScaled, let exercise = goal.exercise {
                lines.append(L10n.format("goals.detail.exerciseBest", value(best, unit: exercise.target.unit)))
            } else {
                lines.append(L10n.string("goals.detail.exerciseNoRecord"))
            }
        case .bodyWeight:
            var parts: [String] = []
            if let start = goal.bodyWeight?.startScaled { parts.append(L10n.format("goals.detail.weightStarting", value(start, unit: BodyWeightInput.unit))) }
            parts.append(progress.currentScaled.map { L10n.format("goals.detail.weightLatest", value($0, unit: BodyWeightInput.unit)) } ?? L10n.string("goals.detail.weightNoRecord"))
            lines.append(parts.joined(separator: L10n.string("goals.detail.weightSeparator")))
        case .frequency:
            let thisWeek = progress.thisWeekDays ?? 0
            let target = goal.daysPerWeek ?? 1
            lines.append(L10n.format(
                "goals.detail.frequency",
                thisWeek, L10n.format("goals.quantity.dayUnit", target),
                progress.achievedWeeks ?? 0,
                L10n.format("goals.quantity.weeks", progress.streakWeeks ?? 0)
            ))
        case .continuation:
            if let start = goal.startDay, let deadline = goal.deadline {
                lines.append(L10n.format("goals.detail.period", MainView.displayDay(start), MainView.displayDay(deadline)))
            }
            let achieved = progress.achievedWeeks ?? 0
            let total = progress.totalWeeks ?? 0
            if let thisWeek = progress.thisWeekDays {
                lines.append(L10n.format(
                    "goals.detail.continuationProgress",
                    achieved, total,
                    thisWeek,
                    L10n.format("goals.quantity.dayUnit", goal.daysPerWeek ?? 1)
                ))
            } else {
                lines.append(L10n.format("goals.detail.continuationProgressWithoutWeek", achieved, total))
            }
        case nil:
            break
        }
        if goal.kind == .exercise || goal.kind == .bodyWeight, let deadline = goal.deadline {
            lines.append(L10n.format("goals.detail.deadline", MainView.displayDay(deadline)))
        }
        if let achieved = progress.achievedDay {
            lines.append(L10n.format("goals.detail.achieved", MainView.displayDay(achieved)))
        }
        return lines
    }

    static func status(_ status: GoalStatus) -> String {
        switch status {
        case .inProgress: L10n.string("goals.status.inProgress")
        case .achieved: L10n.string("goals.status.achieved")
        case .expired: L10n.string("goals.status.expired")
        }
    }
}

// 目標と、その判定結果の組
struct EvaluatedGoal: Identifiable {
    let goal: GoalSnapshot
    let progress: GoalProgress
    var id: UUID { goal.id }

    // 判定に使う「今日」と暦。週は月曜始まり
    @MainActor static func evaluate(_ goals: [Goal], workouts: [Workout], weights: [BodyWeight]?, now: Date = .now) -> [EvaluatedGoal] {
        let calendar = WorkoutCalendarLogic.calendar(timeZone: .current)
        let today = Workout.dayString(from: now, calendar: calendar)
        let sets = GoalWorkoutSet.make(from: workouts)
        let weightEntries = GoalWeightEntry.make(from: weights ?? [])
        return goals.map { goal in
            let snapshot = goal.snapshot
            return EvaluatedGoal(goal: snapshot, progress: GoalEvaluation.evaluate(snapshot, sets: sets, weights: weightEntries, today: today, calendar: calendar))
        }
    }
}

// 目標画面（FR-06）。進行中・達成済み・期限切れに分けて一覧にし、作成・編集・削除する。
// modelContainer環境には目標のストアを渡して使う。運動記録と体重は呼び出し元が読んで渡す
struct GoalsView: View {
    let exercises: [Exercise]
    let workouts: [Workout]
    /// 体重の記録。体重のストアを開けていないときはnil
    let weights: [BodyWeight]?
    @Environment(\.modelContext) private var context
    @Query(sort: \Goal.createdAt, order: .reverse) private var goals: [Goal]
    @State private var formRequest: GoalFormRequest?
    @State private var pendingDeletion: GoalSnapshot?
    @State private var errorMessage: String?

    private var latestWeight: Int64? { weights?.max { $0.day < $1.day }?.scaledValue }

    var body: some View {
        let evaluated = EvaluatedGoal.evaluate(goals, workouts: workouts, weights: weights)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.string("goals.title")).font(.system(size: 32, weight: .bold, design: .rounded))
                    Text(L10n.string("goals.description")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { formRequest = GoalFormRequest(original: nil) } label: {
                    Label(L10n.string("goals.create"), systemImage: "plus").fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(GoalStyle.accent)
                .accessibilityIdentifier("addGoalButton")
            }
            if evaluated.isEmpty {
                ContentUnavailableView {
                    Label(L10n.string("goals.empty"), systemImage: "target")
                } description: {
                    Text(L10n.string("goals.emptyHint"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach([GoalStatus.inProgress, .achieved, .expired], id: \.self) { status in
                        let items = evaluated.filter { $0.progress.status == status }
                        if !items.isEmpty {
                            Section(GoalText.status(status)) {
                                ForEach(items) { item in row(item) }
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
            if weights == nil {
                Text(L10n.string("goals.weightUnavailable"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $formRequest) { request in
            GoalForm(original: request.original, exercises: exercises, latestWeight: latestWeight) { draft in
                save(draft, original: request.original)
            }
        }
        .alert(L10n.string("goal.error.title"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(L10n.string("common.ok"), role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog(L10n.string("goal.delete.confirm.title"), isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible) {
            Button(L10n.string("common.delete"), role: .destructive) { confirmDeletion() }
                .accessibilityIdentifier("confirmDeleteGoal")
            Button(L10n.string("common.cancel"), role: .cancel) { pendingDeletion = nil }
        } message: {
            if let target = pendingDeletion {
                Text(L10n.format("goal.delete.confirm.message", GoalText.title(target)))
            }
        }
    }

    private func row(_ item: EvaluatedGoal) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.progress.status == .achieved ? "checkmark.seal.fill" : (item.progress.status == .expired ? "clock.badge.xmark" : "target"))
                .foregroundStyle(item.progress.status == .expired ? Color.secondary : GoalStyle.accent)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(GoalText.title(item.goal)).font(.headline)
                ForEach(GoalText.details(item.goal, progress: item.progress), id: \.self) { line in
                    Text(line).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if item.goal.kind != nil {
                Button(L10n.string("common.edit"), systemImage: "pencil") { formRequest = GoalFormRequest(original: item.goal) }
                    .accessibilityIdentifier("editGoal_\(item.id.uuidString)")
            }
            Button(role: .destructive) { pendingDeletion = item.goal } label: { Label(L10n.string("common.delete"), systemImage: "trash") }
                .labelStyle(.iconOnly)
                .help(L10n.string("goal.delete.help"))
                .accessibilityLabel(L10n.format("goal.delete.accessibility", GoalText.title(item.goal)))
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("goalRow_\(item.id.uuidString)")
    }

    private func save(_ draft: GoalDraft, original: GoalSnapshot?) -> String? {
        do {
            if let original {
                try GoalWriting.update(original, with: draft, in: context)
            } else {
                try GoalWriting.create(draft, latestWeight: latestWeight, in: context)
            }
            return nil
        } catch {
            return GoalWritingErrorText.message(for: error, operation: .save)
        }
    }

    private func confirmDeletion() {
        guard let target = pendingDeletion else { return }
        pendingDeletion = nil
        do {
            try GoalWriting.delete(target, in: context)
        } catch {
            errorMessage = GoalWritingErrorText.message(for: error, operation: .delete)
        }
    }
}

// ホームに出す進行中の目標。modelContainer環境には目標のストアを渡して使う
struct GoalsHomeSummary: View {
    let workouts: [Workout]
    let weights: [BodyWeight]?
    @Query(sort: \Goal.createdAt, order: .reverse) private var goals: [Goal]

    var body: some View {
        let inProgress = EvaluatedGoal.evaluate(goals, workouts: workouts, weights: weights).filter { $0.progress.status == .inProgress }
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.string("goals.inProgress"), systemImage: "target").font(.headline)
            if inProgress.isEmpty {
                Text(L10n.string(goals.isEmpty ? "goals.home.empty" : "goals.home.noneInProgress"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(inProgress.prefix(3)) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(GoalText.title(item.goal)).fontWeight(.semibold)
                        if let first = GoalText.details(item.goal, progress: item.progress).first {
                            Text(first).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if inProgress.count > 3 {
                    Text(L10n.format("goals.home.more", inProgress.count - 3)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GoalStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("homeGoalsSummary")
    }
}

struct GoalFormRequest: Identifiable {
    let id = UUID()
    /// 編集する目標。新しく作るときはnil
    let original: GoalSnapshot?
}

// 目標のフォームの表示用の文。数量はString Catalogのpluralで、語順は言語ごとの翻訳文で決める。
// localizerを引数にして、単体テストで英語・日本語の両方を確かめられるようにする
enum GoalFormText {
    // 入力検証で出す理由。検証の条件そのものはGoalForm.makeDraftが決め、ここは文言だけを持つ
    enum ValidationError: CaseIterable {
        case selectExerciseAndMetric
        case targetDecimal
        case targetInteger
        case condition
        case invalidWeight
        case invalidGoal

        func message(localizer: Localizer = L10n.current) -> String {
            switch self {
            case .selectExerciseAndMetric: localizer.string("goalForm.error.selectExerciseAndMetric")
            case .targetDecimal: localizer.string("goalForm.error.targetDecimal")
            case .targetInteger: localizer.string("goalForm.error.targetInteger")
            case .condition: localizer.string("goalForm.error.condition")
            case .invalidWeight: localizer.string("goalForm.error.invalidWeight")
            case .invalidGoal: localizer.string("goalForm.error.invalidGoal")
            }
        }
    }

    static func daysPerWeek(_ days: Int, localizer: Localizer = L10n.current) -> String {
        localizer.format("goals.quantity.daysPerWeek", days)
    }

    static func months(_ months: Int, localizer: Localizer = L10n.current) -> String {
        localizer.format("goals.quantity.months", months)
    }

    /// 項目の選択肢。項目名と単位は利用者が入力した値なので、翻訳せずにそのまま差し込む
    static func metricOption(name: String, unit: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("goalForm.metricOption", name, unit)
    }

    /// 開始時の体重の欄。記録が無いときは「記録なし」
    static func startingWeight(_ scaled: Int64?, localizer: Localizer = L10n.current) -> String {
        guard let scaled else { return localizer.string("goalForm.noRecord") }
        return localizer.format("goalForm.startingWeight.value",
                                "\(BodyWeightInput.formatted(scaled))\(BodyWeightInput.unit)",
                                localizer.string("goalForm.latestRecord"))
    }

    /// 期間の欄。日付は呼び出し側で表示用の文字列にしてから渡す
    static func periodRange(start: String, deadline: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("goalForm.periodRange", start, deadline)
    }
}

// 目標の保存・削除に失敗したときに画面へ出す文。
// GoalWritingError.errorDescription（AIへの説明などでも使う）は変えず、目標画面の表示だけを翻訳する
enum GoalWritingErrorText {
    // 競合などのときに「保存していない」「削除していない」のどちらを伝えるかを分ける
    enum Operation {
        case save
        case delete
    }

    /// 既知のGoalWritingError・StoreWriteLockErrorは翻訳した文を返す。それ以外は、エラー自身の説明を出さず、表示言語の汎用の文にする
    static func message(for error: Error, operation: Operation, localizer: Localizer = L10n.current) -> String {
        if let error = error as? GoalWritingError {
            return message(for: error, operation: operation, localizer: localizer)
        }
        if let error = error as? StoreWriteLockError {
            return message(for: error, operation: operation, localizer: localizer)
        }
        return localizer.string("common.error.unexpected")
    }

    // ロックを取れないときは保存・削除の前に止まるため、操作ごとに「していない」ことと次にすることを伝える
    static func message(for error: StoreWriteLockError, operation: Operation, localizer: Localizer = L10n.current) -> String {
        switch (error, operation) {
        case (.busy, .save): localizer.string("goal.writeError.save.storeBusy")
        case (.busy, .delete): localizer.string("goal.writeError.delete.storeBusy")
        case (.unavailable, .save): localizer.string("goal.writeError.save.storeUnavailable")
        case (.unavailable, .delete): localizer.string("goal.writeError.delete.storeUnavailable")
        }
    }

    static func message(for error: GoalWritingError, operation: Operation, localizer: Localizer = L10n.current) -> String {
        // invalidGoal・pastDeadlineは保存前の検証で出る（削除では出ない）ため、操作で文を分けない
        switch (error, operation) {
        case (.invalidGoal, _): localizer.string("goalForm.error.invalidGoal")
        case (.pastDeadline, _): localizer.string("goal.writeError.pastDeadline")
        case (.changed, .save): localizer.string("goal.writeError.save.changed")
        case (.changed, .delete): localizer.string("goal.writeError.delete.changed")
        case (.unsavedContext, .save): localizer.string("goal.writeError.save.unsavedContext")
        case (.unsavedContext, .delete): localizer.string("goal.writeError.delete.unsavedContext")
        }
    }
}

// 目標の作成・編集のフォーム。種類は作成時だけ選べる
struct GoalForm: View {
    // 選べる項目。編集時に今は使っていない項目を目標にしていた場合も、目標に保存した名前・単位で選べるようにする
    private struct MetricOption: Identifiable, Hashable {
        let id: UUID
        let name: String
        let unit: String
        let allowsDecimal: Bool
    }

    private struct ExerciseOption: Identifiable, Hashable {
        let id: UUID
        let name: String
        let metrics: [MetricOption]
    }

    @Environment(\.dismiss) private var dismiss
    let original: GoalSnapshot?
    let latestWeight: Int64?
    var onSave: (GoalDraft) -> String?
    private let exerciseOptions: [ExerciseOption]

    @State private var kind: GoalKind
    @State private var exerciseID: UUID?
    @State private var metricID: UUID?
    @State private var targetText: String
    @State private var usesCondition: Bool
    @State private var conditionMetricID: UUID?
    @State private var conditionText: String
    @State private var weightDirection: BodyWeightGoalDirection
    @State private var weightText: String
    @State private var daysPerWeek: Int
    @State private var months: Int
    @State private var deadline: Date
    @State private var validationError: String?

    init(original: GoalSnapshot?, exercises: [Exercise], latestWeight: Int64?, onSave: @escaping (GoalDraft) -> String?) {
        self.original = original
        self.latestWeight = latestWeight
        self.onSave = onSave
        // 使っている種目（有効な項目がある）を名前順に。編集中の目標の種目がアーカイブ済みでも選べるよう、保存した名前で加える
        var options: [ExerciseOption] = exercises
            .filter { !$0.isArchived }
            .sorted { $0.name < $1.name }
            .map { exercise in
                ExerciseOption(id: exercise.id, name: exercise.name, metrics: exercise.metrics
                    .filter(\.isActive)
                    .sorted { $0.sortOrder < $1.sortOrder }
                    .map { MetricOption(id: $0.id, name: $0.name, unit: $0.unit, allowsDecimal: $0.allowsDecimal) })
            }
            .filter { !$0.metrics.isEmpty }
        if let target = original?.exercise {
            var metrics = options.first { $0.id == target.exerciseID }?.metrics ?? []
            for saved in [target.target] + (target.condition.map { [$0] } ?? []) where !metrics.contains(where: { $0.id == saved.metricID }) {
                metrics.append(MetricOption(id: saved.metricID, name: saved.name, unit: saved.unit, allowsDecimal: true))
            }
            options.removeAll { $0.id == target.exerciseID }
            options.insert(ExerciseOption(id: target.exerciseID, name: target.exerciseName, metrics: metrics), at: 0)
        }
        exerciseOptions = options

        let calendar = Calendar.current
        _kind = State(initialValue: original?.kind ?? .exercise)
        _exerciseID = State(initialValue: original?.exercise?.exerciseID ?? options.first?.id)
        _metricID = State(initialValue: original?.exercise?.target.metricID ?? options.first?.metrics.first?.id)
        _targetText = State(initialValue: original?.exercise.map { WorkoutAnalysis.formatted($0.target.scaled) } ?? "")
        _usesCondition = State(initialValue: original?.exercise?.condition != nil)
        _conditionMetricID = State(initialValue: original?.exercise?.condition?.metricID)
        _conditionText = State(initialValue: original?.exercise?.condition.map { WorkoutAnalysis.formatted($0.scaled) } ?? "")
        _weightDirection = State(initialValue: original?.bodyWeight?.direction ?? .decrease)
        _weightText = State(initialValue: original?.bodyWeight.map { BodyWeightInput.formatted($0.targetScaled) } ?? "")
        _daysPerWeek = State(initialValue: original?.daysPerWeek ?? 3)
        _months = State(initialValue: original?.months ?? 3)
        let initialDeadline = original?.deadline.flatMap { WorkoutValueEditing.date(from: $0, calendar: calendar) }
            ?? calendar.date(byAdding: .month, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        _deadline = State(initialValue: initialDeadline)
    }

    private var selectedExercise: ExerciseOption? { exerciseOptions.first { $0.id == exerciseID } }
    private var selectedMetric: MetricOption? { selectedExercise?.metrics.first { $0.id == metricID } }
    private var conditionOptions: [MetricOption] { selectedExercise?.metrics.filter { $0.id != metricID } ?? [] }
    private var selectedCondition: MetricOption? { conditionOptions.first { $0.id == conditionMetricID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string(original == nil ? "goalForm.create.title" : "goalForm.edit.title")).font(.system(.title, design: .rounded).weight(.bold))
                Text(L10n.string("goalForm.description")).font(.subheadline).foregroundStyle(.secondary)
            }
            Form {
                Picker(L10n.string("goalForm.kind"), selection: $kind) {
                    ForEach(GoalKind.allCases) { Text(GoalText.kindTitle($0)).tag($0) }
                }
                .disabled(original != nil)
                .accessibilityIdentifier("goalKindPicker")
                switch kind {
                case .exercise: exerciseFields
                case .bodyWeight: bodyWeightFields
                case .frequency: frequencyFields
                case .continuation: continuationFields
                }
            }
            .formStyle(.grouped)
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.string("common.cancel")) { dismiss() }
                Button(L10n.string("common.save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("saveGoalButton")
            }
        }
        .padding(26)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 460)
        .tint(GoalStyle.accent)
        .onChange(of: exerciseID) {
            // 種目を変えたら、その種目の項目から選び直す
            if selectedExercise?.metrics.contains(where: { $0.id == metricID }) != true { metricID = selectedExercise?.metrics.first?.id }
            if !conditionOptions.contains(where: { $0.id == conditionMetricID }) { conditionMetricID = conditionOptions.first?.id }
        }
        .onChange(of: metricID) {
            if !conditionOptions.contains(where: { $0.id == conditionMetricID }) { conditionMetricID = conditionOptions.first?.id }
        }
    }

    @ViewBuilder private var exerciseFields: some View {
        if exerciseOptions.isEmpty {
            Text(L10n.string("goalForm.noExercises")).foregroundStyle(.secondary)
        } else {
            Picker(L10n.string("goalForm.exercise"), selection: $exerciseID) {
                ForEach(exerciseOptions) { Text($0.name).tag(Optional($0.id)) }
            }
            .disabled(original != nil)
            .accessibilityIdentifier("goalExercisePicker")
            Picker(L10n.string("goalForm.metric"), selection: $metricID) {
                ForEach(selectedExercise?.metrics ?? []) { Text(GoalFormText.metricOption(name: $0.name, unit: $0.unit)).tag(Optional($0.id)) }
            }
            .accessibilityIdentifier("goalMetricPicker")
            HStack {
                TextField(L10n.string("goalForm.targetValue"), text: $targetText).accessibilityIdentifier("goalTargetField")
                Text(selectedMetric?.unit ?? "").foregroundStyle(.secondary)
            }
            Toggle(L10n.string("goalForm.conditionToggle"), isOn: $usesCondition)
                .disabled(conditionOptions.isEmpty)
                .onChange(of: usesCondition) { if usesCondition && conditionMetricID == nil { conditionMetricID = conditionOptions.first?.id } }
                .accessibilityIdentifier("goalConditionToggle")
            if usesCondition {
                Picker(L10n.string("goalForm.conditionMetric"), selection: $conditionMetricID) {
                    ForEach(conditionOptions) { Text(GoalFormText.metricOption(name: $0.name, unit: $0.unit)).tag(Optional($0.id)) }
                }
                HStack {
                    TextField(L10n.string("goalForm.conditionValue"), text: $conditionText).accessibilityIdentifier("goalConditionField")
                    Text(selectedCondition?.unit ?? "").foregroundStyle(.secondary)
                }
                Text(L10n.string("goalForm.conditionExample")).font(.caption).foregroundStyle(.secondary)
            }
            deadlinePicker
            Text(L10n.string("goalForm.unitNote"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var bodyWeightFields: some View {
        Picker(L10n.string("goalForm.direction"), selection: $weightDirection) {
            ForEach(BodyWeightGoalDirection.allCases) { Text(GoalText.directionTitle($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("goalWeightDirectionPicker")
        HStack {
            TextField(L10n.string("goalForm.targetWeight"), text: $weightText).accessibilityIdentifier("goalWeightField")
            Text(BodyWeightInput.unit).foregroundStyle(.secondary)
        }
        if original == nil {
            LabeledContent(L10n.string("goalForm.startingWeight"), value: GoalFormText.startingWeight(latestWeight))
        }
        deadlinePicker
        Text(L10n.string(weightDirection == .decrease ? "goalForm.weightDecreaseHint" : "goalForm.weightIncreaseHint"))
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var frequencyFields: some View {
        Stepper(GoalFormText.daysPerWeek(daysPerWeek), value: $daysPerWeek, in: GoalWriting.allowedDaysPerWeek)
            .accessibilityIdentifier("goalDaysPerWeekStepper")
        Text(L10n.string("goalForm.frequencyHint"))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var continuationFields: some View {
        Stepper(GoalFormText.daysPerWeek(daysPerWeek), value: $daysPerWeek, in: GoalWriting.allowedDaysPerWeek)
            .accessibilityIdentifier("goalDaysPerWeekStepper")
        Stepper(GoalFormText.months(months), value: $months, in: GoalWriting.allowedMonths)
            .accessibilityIdentifier("goalMonthsStepper")
        if let period = continuationPeriod {
            LabeledContent(L10n.string("goalForm.period"), value: GoalFormText.periodRange(start: MainView.displayDay(period.start), deadline: MainView.displayDay(period.deadline)))
        }
        Text(L10n.string("goalForm.continuationHint"))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var continuationPeriod: (start: String, deadline: String)? {
        let calendar = WorkoutCalendarLogic.calendar(timeZone: .current)
        let createdDay = original?.createdDay ?? Workout.dayString(from: .now, calendar: calendar)
        return GoalEvaluation.continuationPeriod(createdDay: createdDay, months: months, calendar: calendar)
    }

    private var deadlinePicker: some View {
        DatePicker(L10n.string("goalForm.deadline"), selection: $deadline, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
            .accessibilityIdentifier("goalDeadlinePicker")
    }

    private func save() {
        guard let draft = makeDraft() else {
            validationError = validationError ?? GoalFormText.ValidationError.invalidGoal.message()
            return
        }
        if let message = onSave(draft) {
            validationError = message
        } else {
            dismiss()
        }
    }

    // 入力から保存する内容を作る。読めない値があればnil（理由は validationError に入れる）
    private func makeDraft() -> GoalDraft? {
        validationError = nil
        let deadlineDay = Workout.dayString(from: deadline, calendar: .current)
        switch kind {
        case .exercise:
            guard let exercise = selectedExercise, let metric = selectedMetric else {
                validationError = GoalFormText.ValidationError.selectExerciseAndMetric.message()
                return nil
            }
            guard let target = MetricInput.parse(targetText, allowsDecimal: metric.allowsDecimal), target > 0 else {
                validationError = (metric.allowsDecimal ? GoalFormText.ValidationError.targetDecimal : .targetInteger).message()
                return nil
            }
            var condition: GoalSnapshot.MetricTarget?
            if usesCondition {
                guard let conditionMetric = selectedCondition,
                      let value = MetricInput.parse(conditionText, allowsDecimal: conditionMetric.allowsDecimal) else {
                    validationError = GoalFormText.ValidationError.condition.message()
                    return nil
                }
                condition = snapshot(of: conditionMetric, scaled: value)
            }
            return GoalDraft(kind: .exercise, deadline: deadlineDay,
                             exercise: GoalSnapshot.ExerciseTarget(exerciseID: exercise.id, exerciseName: original?.exercise?.exerciseName ?? exercise.name,
                                                                   target: snapshot(of: metric, scaled: target), condition: condition))
        case .bodyWeight:
            guard let target = BodyWeightInput.parse(weightText) else {
                validationError = GoalFormText.ValidationError.invalidWeight.message()
                return nil
            }
            return GoalDraft(kind: .bodyWeight, deadline: deadlineDay, bodyWeightTarget: target, bodyWeightDirection: weightDirection)
        case .frequency:
            return GoalDraft(kind: .frequency, daysPerWeek: daysPerWeek)
        case .continuation:
            return GoalDraft(kind: .continuation, daysPerWeek: daysPerWeek, months: months)
        }
    }

    // 編集で同じ項目のままなら、目標に保存した名前・単位を引き継ぐ（項目の単位を後から変えても、目標の単位を黙って変えない）
    private func snapshot(of metric: MetricOption, scaled: Int64) -> GoalSnapshot.MetricTarget {
        let saved = [original?.exercise?.target, original?.exercise?.condition].compactMap { $0 }.first { $0.metricID == metric.id }
        return GoalSnapshot.MetricTarget(metricID: metric.id, name: saved?.name ?? metric.name, unit: saved?.unit ?? metric.unit, scaled: scaled)
    }
}
