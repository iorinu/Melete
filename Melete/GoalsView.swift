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
            guard let exercise = goal.exercise else { return "種目の目標" }
            var text = "\(exercise.exerciseName)：\(exercise.target.name) \(value(exercise.target.scaled, unit: exercise.target.unit))以上"
            if let condition = exercise.condition {
                text += "（\(condition.name) \(value(condition.scaled, unit: condition.unit))以上）"
            }
            return text
        case .bodyWeight:
            guard let weight = goal.bodyWeight else { return "体重の目標" }
            return "体重を\(value(weight.targetScaled, unit: BodyWeightInput.unit))まで\(weight.direction.title)"
        case .frequency:
            return "週\(goal.daysPerWeek ?? 1)日運動する"
        case .continuation:
            return "週\(goal.daysPerWeek ?? 1)日を\(goal.months ?? 1)か月続ける"
        case nil:
            return "この版では表示できない目標"
        }
    }

    static func details(_ goal: GoalSnapshot, progress: GoalProgress) -> [String] {
        var lines: [String] = []
        switch goal.kind {
        case .exercise:
            if let best = progress.currentScaled, let exercise = goal.exercise {
                lines.append("作成後の最高：\(value(best, unit: exercise.target.unit))")
            } else {
                lines.append("作成後の記録はまだありません")
            }
        case .bodyWeight:
            var parts: [String] = []
            if let start = goal.bodyWeight?.startScaled { parts.append("開始時：\(value(start, unit: BodyWeightInput.unit))") }
            parts.append(progress.currentScaled.map { "作成後の最新：\(value($0, unit: BodyWeightInput.unit))" } ?? "作成後の体重の記録はまだありません")
            lines.append(parts.joined(separator: "　"))
        case .frequency:
            lines.append("今週 \(progress.thisWeekDays ?? 0)/\(goal.daysPerWeek ?? 1)日　達成した週 \(progress.achievedWeeks ?? 0)　連続 \(progress.streakWeeks ?? 0)週")
        case .continuation:
            if let start = goal.startDay, let deadline = goal.deadline {
                lines.append("期間：\(MainView.displayDay(start))〜\(MainView.displayDay(deadline))")
            }
            var parts = ["達成した週 \(progress.achievedWeeks ?? 0)/\(progress.totalWeeks ?? 0)"]
            if let thisWeek = progress.thisWeekDays { parts.append("今週 \(thisWeek)/\(goal.daysPerWeek ?? 1)日") }
            lines.append(parts.joined(separator: "　"))
        case nil:
            break
        }
        if goal.kind == .exercise || goal.kind == .bodyWeight, let deadline = goal.deadline {
            lines.append("期限：\(MainView.displayDay(deadline))")
        }
        if let achieved = progress.achievedDay {
            lines.append("達成：\(MainView.displayDay(achieved))")
        }
        return lines
    }

    static func status(_ status: GoalStatus) -> String {
        switch status {
        case .inProgress: "進行中"
        case .achieved: "達成済み"
        case .expired: "期限切れ"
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
                    Text("目標").font(.system(size: 32, weight: .bold, design: .rounded))
                    Text("目標を作った後に入力した記録で、達成したかを判定します。").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { formRequest = GoalFormRequest(original: nil) } label: {
                    Label("目標を作成", systemImage: "plus").fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(GoalStyle.accent)
                .accessibilityIdentifier("addGoalButton")
            }
            if evaluated.isEmpty {
                ContentUnavailableView {
                    Label("目標はまだありません", systemImage: "target")
                } description: {
                    Text("「目標を作成」から、種目・体重・運動の頻度・継続の目標を作れます。")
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
                Text("体重のデータを開けていないため、体重の目標は判定できません。")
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
        .alert("操作できませんでした", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog("目標を削除しますか？", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible) {
            Button("削除", role: .destructive) { confirmDeletion() }
                .accessibilityIdentifier("confirmDeleteGoal")
            Button("キャンセル", role: .cancel) { pendingDeletion = nil }
        } message: {
            if let target = pendingDeletion {
                Text("「\(GoalText.title(target))」を削除します。運動や体重の記録は削除されません。削除した目標は元に戻せません。")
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
                Button("編集", systemImage: "pencil") { formRequest = GoalFormRequest(original: item.goal) }
                    .accessibilityIdentifier("editGoal_\(item.id.uuidString)")
            }
            Button(role: .destructive) { pendingDeletion = item.goal } label: { Label("削除", systemImage: "trash") }
                .labelStyle(.iconOnly)
                .help("この目標を削除")
                .accessibilityLabel("「\(GoalText.title(item.goal))」を削除")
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
            return error.localizedDescription
        }
    }

    private func confirmDeletion() {
        guard let target = pendingDeletion else { return }
        pendingDeletion = nil
        do {
            try GoalWriting.delete(target, in: context)
        } catch {
            errorMessage = error.localizedDescription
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
            Label("進行中の目標", systemImage: "target").font(.headline)
            if inProgress.isEmpty {
                Text(goals.isEmpty ? "目標はまだありません。サイドバーの「目標」から作れます。" : "進行中の目標はありません。")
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
                    Text("ほか\(inProgress.count - 3)件").font(.subheadline).foregroundStyle(.secondary)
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
                Text(original == nil ? "目標を作成" : "目標を編集").font(.system(.title, design: .rounded).weight(.bold))
                Text("目標を作った後に入力した記録で、達成したかを判定します。").font(.subheadline).foregroundStyle(.secondary)
            }
            Form {
                Picker("種類", selection: $kind) {
                    ForEach(GoalKind.allCases) { Text($0.title).tag($0) }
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
                Button("キャンセル") { dismiss() }
                Button("保存") { save() }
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
            Text("記録項目がある種目がありません。先に種目を作成してください。").foregroundStyle(.secondary)
        } else {
            Picker("種目", selection: $exerciseID) {
                ForEach(exerciseOptions) { Text($0.name).tag(Optional($0.id)) }
            }
            .disabled(original != nil)
            .accessibilityIdentifier("goalExercisePicker")
            Picker("項目", selection: $metricID) {
                ForEach(selectedExercise?.metrics ?? []) { Text("\($0.name)（\($0.unit)）").tag(Optional($0.id)) }
            }
            .accessibilityIdentifier("goalMetricPicker")
            HStack {
                TextField("目標の値（以上）", text: $targetText).accessibilityIdentifier("goalTargetField")
                Text(selectedMetric?.unit ?? "").foregroundStyle(.secondary)
            }
            Toggle("同じセットの別の項目にも条件を付ける", isOn: $usesCondition)
                .disabled(conditionOptions.isEmpty)
                .onChange(of: usesCondition) { if usesCondition && conditionMetricID == nil { conditionMetricID = conditionOptions.first?.id } }
                .accessibilityIdentifier("goalConditionToggle")
            if usesCondition {
                Picker("条件の項目", selection: $conditionMetricID) {
                    ForEach(conditionOptions) { Text("\($0.name)（\($0.unit)）").tag(Optional($0.id)) }
                }
                HStack {
                    TextField("条件の値（以上）", text: $conditionText).accessibilityIdentifier("goalConditionField")
                    Text(selectedCondition?.unit ?? "").foregroundStyle(.secondary)
                }
                Text("例：重量100kg以上で、同じセットの回数が1回以上").font(.caption).foregroundStyle(.secondary)
            }
            deadlinePicker
            Text("目標を作った時の単位の記録だけを使います（単位を変えた後の値は使わず、換算もしません）。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var bodyWeightFields: some View {
        Picker("方向", selection: $weightDirection) {
            ForEach(BodyWeightGoalDirection.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("goalWeightDirectionPicker")
        HStack {
            TextField("目標の体重", text: $weightText).accessibilityIdentifier("goalWeightField")
            Text(BodyWeightInput.unit).foregroundStyle(.secondary)
        }
        if original == nil {
            LabeledContent("開始時の体重", value: latestWeight.map { "\(BodyWeightInput.formatted($0))\(BodyWeightInput.unit)（最新の記録）" } ?? "記録なし")
        }
        deadlinePicker
        Text(weightDirection == .decrease ? "目標以下の体重を記録したら達成です。" : "目標以上の体重を記録したら達成です。")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var frequencyFields: some View {
        Stepper("週\(daysPerWeek)日", value: $daysPerWeek, in: GoalWriting.allowedDaysPerWeek)
            .accessibilityIdentifier("goalDaysPerWeekStepper")
        Text("期限はありません。月曜から日曜の1週間に、運動した日（同じ日に何回運動しても1日）を数えます。体重だけの日は数えません。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var continuationFields: some View {
        Stepper("週\(daysPerWeek)日", value: $daysPerWeek, in: GoalWriting.allowedDaysPerWeek)
            .accessibilityIdentifier("goalDaysPerWeekStepper")
        Stepper("\(months)か月", value: $months, in: GoalWriting.allowedMonths)
            .accessibilityIdentifier("goalMonthsStepper")
        if let period = continuationPeriod {
            LabeledContent("期間", value: "\(MainView.displayDay(period.start))〜\(MainView.displayDay(period.deadline))")
        }
        Text("作成した日が月曜ならその日から、それ以外は次の月曜から数えます。期間のすべての週で運動した日が目標以上なら達成です。最後の週が途中で終わる場合は、期限日までに達成する必要があります。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var continuationPeriod: (start: String, deadline: String)? {
        let calendar = WorkoutCalendarLogic.calendar(timeZone: .current)
        let createdDay = original?.createdDay ?? Workout.dayString(from: .now, calendar: calendar)
        return GoalEvaluation.continuationPeriod(createdDay: createdDay, months: months, calendar: calendar)
    }

    private var deadlinePicker: some View {
        DatePicker("期限", selection: $deadline, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
            .accessibilityIdentifier("goalDeadlinePicker")
    }

    private func save() {
        guard let draft = makeDraft() else {
            validationError = validationError ?? GoalWritingError.invalidGoal.errorDescription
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
                validationError = "種目と項目を選んでください。"
                return nil
            }
            guard let target = MetricInput.parse(targetText, allowsDecimal: metric.allowsDecimal), target > 0 else {
                validationError = metric.allowsDecimal ? "目標の値は0より大きい数値（小数第3位まで）で入力してください。" : "目標の値は0より大きい整数で入力してください。"
                return nil
            }
            var condition: GoalSnapshot.MetricTarget?
            if usesCondition {
                guard let conditionMetric = selectedCondition,
                      let value = MetricInput.parse(conditionText, allowsDecimal: conditionMetric.allowsDecimal) else {
                    validationError = "条件の項目と値（0以上の数値）を入力してください。"
                    return nil
                }
                condition = snapshot(of: conditionMetric, scaled: value)
            }
            return GoalDraft(kind: .exercise, deadline: deadlineDay,
                             exercise: GoalSnapshot.ExerciseTarget(exerciseID: exercise.id, exerciseName: original?.exercise?.exerciseName ?? exercise.name,
                                                                   target: snapshot(of: metric, scaled: target), condition: condition))
        case .bodyWeight:
            guard let target = BodyWeightInput.parse(weightText) else {
                validationError = BodyWeightWritingError.invalidValue.errorDescription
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
