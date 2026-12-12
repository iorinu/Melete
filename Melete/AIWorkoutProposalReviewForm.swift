import SwiftData
import SwiftUI

private let aiReviewUnexpectedErrorMessage = "保存処理中にエラーが発生しました。記録を確認してください。"
// 既存の運動記録の変更を承認したときに、確認後に対象が変わっていて保存・削除できなかった場合の文言
private let aiReviewChangedAfterReviewMessage = "対象の運動記録が確認後に変更されたため、保存・削除しませんでした。キャンセルして、もう一度依頼してください。"

// AIの記録候補を確認・修正し、承認したときだけ保存する画面。
// AIへの接続は未実装で、現在この画面を開くのは通常画面のチャットのデモ（デモ用memory storeのみ）だけ。将来の接続画面が
// AIWorkoutProposalCoordinator.reviewSession(for:...) で得た組と、beginRequest に渡したのと同じstoreの context を渡して使う。
// 表示・修正する値は review が持つものだけを使い、この画面には値のコピーを持たない（表示と保存内容を食い違わせないため）

private enum AIReviewFormStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

// 承認・キャンセルのボタン操作の結果。画面から切り離して、単体テストで確かめられるようにしている
@MainActor enum AIWorkoutProposalReviewFormAction {
    enum Outcome: Equatable {
        // 保存済み。画面を閉じてよい
        case saved(workoutID: UUID)
        // キャンセル済み。何も保存せずに画面を閉じてよい
        case closed
        // 保存もキャンセルもしていない。画面を開いたまま、修正中の値を残してメッセージを表示する
        case failed(String)
    }

    // 保存は必ず coordinator の approve を通す（session.approve はそれを呼ぶだけ）。
    // 確認中でない候補には保存を試みない（連打や、閉じる途中の再タップで二重に保存しないため）
    static func approve(_ session: AIWorkoutProposalCoordinator.ReviewSession, in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) -> Outcome {
        switch session.review.state {
        case .pending: break
        case .saving: return .failed(AIWorkoutProposalReviewError.inProgress.localizedDescription)
        case let .saved(workoutID): return .saved(workoutID: workoutID)
        case .cancelled: return .closed
        }
        // 修正後の値に問題があれば保存を試みない（保存境界でも同じ検証をするが、ここで先に止めて理由を示す）
        if let message = session.review.validationMessage() { return .failed(message) }
        do {
            let workoutID = try session.commit(in: context, persist: persist)
            return .saved(workoutID: workoutID)
        } catch {
            // 既知のドメインエラーだけ説明し、それ以外の本文は表示しない。
            if let error = error as? AIWorkoutProposalReviewError {
                return .failed(error.localizedDescription)
            }
            // 既存の運動記録の変更で、通常画面と同じ保存境界が「確認後に変わった」と拒否した場合
            if session.review.change != nil, error is WorkoutValueEditError || error is WorkoutSetDeletionError {
                return .failed(aiReviewChangedAfterReviewMessage)
            }
            return .failed(aiReviewUnexpectedErrorMessage)
        }
    }

    static func cancel(_ session: AIWorkoutProposalCoordinator.ReviewSession) -> Outcome {
        do {
            try session.cancel()
            return .closed
        } catch {
            // 保存処理中・保存済みの候補はキャンセルできない。保存済みなのに「キャンセルした」とは扱わない
            if let error = error as? AIWorkoutProposalReviewError {
                return .failed(error.localizedDescription)
            }
            return .failed(aiReviewUnexpectedErrorMessage)
        }
    }
}

// review・coordinator はMainActor上でだけ扱うので、画面全体をMainActorに置く
@MainActor struct AIWorkoutProposalReviewForm: View {
    @Environment(\.dismiss) private var dismiss
    let session: AIWorkoutProposalCoordinator.ReviewSession
    // beginRequest に渡したのと同じstore（container）の context。別storeなら coordinator が storeMismatch で拒否する
    let context: ModelContext
    // 保存先などの補足（デモでは保存先がデモ用メモリだけであることを示す）。nilなら表示しない
    var notice: String? = nil
    // シートではなく画面の中（メニューバーのパネル）に置くときに渡す。保存・キャンセルが確定したら dismiss の代わりに呼ぶ。
    // パネルの中で dismiss を呼ぶと、パネル自体が閉じるおそれがあるため
    var onFinish: (() -> Void)? = nil
    @State private var actionError: String?
    // 保存またはキャンセルが確定した後は、閉じ終わるまで一切の操作を受け付けない
    @State private var isFinished = false

    private var review: AIWorkoutProposalReview { session.review }

    private var isEditable: Bool {
        !isFinished && review.state == .pending
    }

    var body: some View {
        let validationMessage = review.validationMessage()
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(titleText).font(.system(.title, design: .rounded).weight(.bold))
                Text(descriptionText)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let notice {
                    Label(notice, systemImage: "theatermasks")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("aiProposalReviewNotice")
                }
            }
            // 候補の内容だけをスクロールさせ、見出しと承認・キャンセルのボタンは常に見えるようにする
            // （セット数が多いと画面の高さに収まらず、ボタンを押せなくなるため）
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let change = review.change {
                        changeSummary(change)
                    } else {
                    // 新しく作る種目はFormの外に置く。macOSのFormの列配置に長い説明文を入れると、列が広がって画面からはみ出すため
                    if let newExercise = review.newExercise {
                        newExerciseSummary(newExercise)
                    }
                    Form {
                        LabeledContent("運動日") {
                            Text(dayText).accessibilityIdentifier("aiProposalReviewDay")
                        }
                        ForEach(review.entries) { entry in
                            Section(sectionTitle(for: entry)) {
                                ForEach(Array(entry.sets.enumerated()), id: \.element.id) { setIndex, set in
                                    setEditor(entry: entry, set: set, setIndex: setIndex)
                                }
                            }
                        }
                    }
                    .disabled(!isEditable)
                    }
                }
                // スクロールバーと入力欄が重ならないよう、右側に少し余白を取る
                .padding(.trailing, 12)
            }
            if let actionError {
                Text(actionError).foregroundStyle(.red).accessibilityIdentifier("aiProposalReviewActionError")
            }
            if let validationMessage, validationMessage != actionError {
                Text(validationMessage).foregroundStyle(.red).accessibilityIdentifier("aiProposalReviewValidationError")
            }
            HStack {
                Spacer()
                Button("キャンセル") { cancel() }
                    // Escでのキャンセルはシートのときだけ。パネルの中ではEscはパネルを閉じる操作なので、
                    // 候補を残したまま閉じたいときに候補をキャンセルしてしまわないよう割り当てない
                    .keyboardShortcut(onFinish == nil ? .cancelAction : nil)
                    .disabled(!isEditable)
                    .accessibilityIdentifier("cancelAIProposalButton")
                // 承認は明示的なクリックに限る（値の入力中にReturnキーで誤って承認しないよう、defaultActionは割り当てない）
                Button(review.change?.isDeletion == true ? "承認して削除" : "承認して保存") { approve() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isEditable || validationMessage != nil)
                    .accessibilityIdentifier("approveAIProposalButton")
            }
        }
        .padding(onFinish == nil ? 26 : 12)
        // 高さは画面に合わせて縮められるようにする（内容はスクロールで見る）。パネルの中に置くときは幅を狭くする
        .frame(minWidth: onFinish == nil ? 620 : 360, idealWidth: onFinish == nil ? 680 : 400,
               minHeight: onFinish == nil ? 360 : 300, idealHeight: onFinish == nil ? 640 : 420)
        .tint(AIReviewFormStyle.accent)
        // 承認・キャンセル以外の方法で閉じないようにする（閉じても保存はしないが、確認中のまま画面だけ消えるのを避ける）
        .interactiveDismissDisabled()
        // 保存済み・キャンセル済みの session が新しい画面として表示された場合、ボタンがすべて無効のまま閉じられなくなるので閉じる
        .onAppear { dismissIfAlreadyFinished() }
        // 同じ session を表示している別の画面で保存・キャンセルが確定した場合も、無効なボタンのまま残らないよう閉じる
        .onChange(of: review.state) { dismissIfAlreadyFinished() }
    }

    // 既に確定した候補なら、保存もキャンセルも呼ばずに閉じるだけにする。
    // 確認中(pending)・保存処理中(saving)は自動で保存・キャンセルせず、そのまま表示する
    private func dismissIfAlreadyFinished() {
        // この画面で確定させて閉じ始めた後に state の変化が届いても、もう一度 dismiss しない
        guard !isFinished else { return }
        switch review.state {
        case .saved, .cancelled:
            isFinished = true
            close()
        case .pending, .saving:
            break
        }
    }

    // 記録と一緒に作る新しい種目の定義。表示だけで編集はできない
    private func newExerciseSummary(_ newExercise: NewExerciseDefinition) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("新しく作る種目").font(.headline)
            Text(newExercise.name)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("aiProposalNewExerciseName")
            ForEach(newExercise.metrics, id: \.id) { metric in
                Text("・\(metric.name)（\(metric.unit)）　\(metric.allowsDecimal ? "小数第3位まで" : "整数")・\(metric.isRequired ? "必須" : "任意")")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("承認すると、この種目も記録と一緒に作成します。キャンセルすると種目も記録も作成しません。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("aiProposalNewExerciseNotice")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(AIReviewFormStyle.accent.opacity(0.08)))
    }

    private func sectionTitle(for entry: WorkoutEntryDraft) -> String {
        entry.exerciseID == review.newExercise?.id ? "\(entry.exerciseName)（新規）" : entry.exerciseName
    }

    @ViewBuilder private func setEditor(entry: WorkoutEntryDraft, set: WorkoutSetDraft, setIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("セット \(setIndex + 1)").font(.headline)
            ForEach(entry.metricSnapshots, id: \.id) { metric in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(metric.name)（\(metric.unit)）")
                        Text(metric.isRequired ? "必須" : "任意")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    TextField(metric.allowsDecimal ? "小数第3位まで" : "0以上の整数", text: valueBinding(exerciseID: entry.exerciseID, setID: set.id, metricID: metric.id))
                        .frame(minWidth: 100, maxWidth: 180)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("\(entry.exerciseName)・セット\(setIndex + 1)の\(metric.name)（\(metric.unit)）\(metric.isRequired ? "必須" : "任意")")
                        .accessibilityIdentifier("aiProposalValue_\(set.id.uuidString)_\(metric.id.uuidString)")
                }
            }
        }
        .padding(.vertical, 4)
    }

    // 値の読み書きはどちらも review に対して行う。位置(index)ではなくIDで探すので、表示の更新と食い違わない
    private func valueBinding(exerciseID: UUID, setID: UUID, metricID: UUID) -> Binding<String> {
        let review = review
        return Binding(get: {
            review.entries.first { $0.exerciseID == exerciseID }?.sets.first { $0.id == setID }?.values[metricID] ?? ""
        }, set: { text in
            do {
                try review.setValue(text, exerciseID: exerciseID, setID: setID, metricID: metricID)
                // 前回の保存失敗の表示は、値を直した時点で消す（検証メッセージは常に最新の値から表示する）
                actionError = nil
            } catch {
                if let error = error as? AIWorkoutProposalReviewError {
                    actionError = error.localizedDescription
                } else {
                    actionError = aiReviewUnexpectedErrorMessage
                }
            }
        })
    }

    private var titleText: String {
        switch review.change {
        case nil: "AIの記録候補を確認"
        case .edit?: "AIの変更の提案を確認"
        case .deleteSet?, .deleteRecord?, .deleteWorkout?: "AIの削除の提案を確認"
        }
    }

    private var descriptionText: String {
        switch review.change {
        case nil:
            "内容を確認し、必要なら数値を直してください。「承認して保存」を押したときだけ記録します。日付・種目・セット数と、新しく作る種目の定義はこの画面では変更できません。"
        case .edit?:
            "変更前と変更後を確認してください。「承認して保存」を押したときだけ変更します。この画面では内容を直せません。違っていればキャンセルして、もう一度依頼してください。"
        case .deleteSet?, .deleteRecord?, .deleteWorkout?:
            "削除する内容と影響を確認してください。「承認して削除」を押したときだけ削除します。削除した内容は元に戻せません。"
        }
    }

    // MARK: 既存の運動記録の変更（表示だけ）

    @ViewBuilder private func changeSummary(_ change: AIWorkoutRecordChange) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch change {
            case let .edit(plan):
                editSummary(plan)
            case let .deleteSet(target):
                let record = target.recordSnapshot
                let set = record.sets.first { $0.id == target.setID }
                changeSection("削除するセット") {
                    Text("運動日: \(MainView.displayDay(target.workoutDay))")
                    Text("\(record.exerciseName)・セット\(set?.sortOrder ?? 0): \(set.map(Self.valueSummary) ?? "値なし")")
                        .accessibilityIdentifier("aiChangeDeleteSetSummary")
                }
                consequenceText(record.sets.count == 1
                    ? (target.workoutRecords.count == 1
                       ? "最後のセットのため、種目記録と運動記録全体も削除されます。"
                       : "最後のセットのため、この種目記録も削除されます。運動記録と他の種目記録は残ります。")
                    : "他のセットは残ります。")
            case let .deleteRecord(target):
                changeSection("削除する種目記録") {
                    Text("運動日: \(MainView.displayDay(target.workoutDay))")
                    Text(target.record.exerciseName).font(.headline)
                    ForEach(target.record.sets.sorted { $0.sortOrder < $1.sortOrder }, id: \.id) { set in
                        Text("セット\(set.sortOrder): \(Self.valueSummary(set))")
                    }
                }
                consequenceText(target.workoutRecords.count == 1
                    ? "最後の種目記録のため、運動記録全体も削除されます。"
                    : "運動記録と他の種目記録は残ります。")
            case let .deleteWorkout(target):
                changeSection("削除する運動記録") {
                    Text("運動日: \(MainView.displayDay(target.workoutDay))")
                    ForEach(target.workoutRecords.sorted { $0.sortOrder < $1.sortOrder }, id: \.id) { record in
                        Text("\(record.exerciseName)（\(record.sets.count)セット）")
                    }
                }
                consequenceText("この運動記録の全種目・セットを削除します。")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("aiChangeSummary")
    }

    @ViewBuilder private func editSummary(_ plan: AIWorkoutEditPlan) -> some View {
        changeSection("対象の運動記録") {
            Text(formatted(plan.originalDay))
        }
        if let newDay = plan.newDay {
            changeSection("日付の変更") {
                Text("\(formatted(plan.originalDay)) → \(formatted(newDay))")
                    .accessibilityIdentifier("aiChangeNewDay")
            }
        }
        if !plan.valueChanges.isEmpty {
            changeSection("値の修正") {
                ForEach(plan.valueChanges) { change in
                    let draft = change.draft
                    Text("\(draft.exerciseName)・セット\(draft.setOrder) \(draft.name): \(Self.valueText(change.previousText, unit: draft.unit)) → \(Self.valueText(draft.text, unit: draft.unit))")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if !plan.addedSets.isEmpty {
            changeSection("セットの追加") {
                ForEach(plan.addedSets) { added in
                    let values = added.draft.metrics.map { metric in
                        "\(metric.name) \(Self.valueText(added.draft.values[metric.id] ?? "", unit: metric.unit))"
                    }
                    Text("\(added.draft.exerciseName)・セット\(added.setOrder): \(values.joined(separator: " / "))")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func changeSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(AIReviewFormStyle.accent.opacity(0.08)))
    }

    private func consequenceText(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("aiChangeConsequence")
    }

    private func formatted(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.calendar = review.calendar
        style.timeZone = review.calendar.timeZone
        return date.formatted(style)
    }

    private static func valueText(_ text: String, unit: String) -> String {
        text.isEmpty ? "未入力" : "\(text)\(unit)"
    }

    private static func valueSummary(_ set: WorkoutSetSnapshot) -> String {
        let values = set.values.sorted { $0.name < $1.name }.map { value in
            "\(value.name) \(value.scaledValue.map { "\(WorkoutAnalysis.formatted($0))\(value.unit)" } ?? "未入力")"
        }
        return values.isEmpty ? "値なし" : values.joined(separator: " / ")
    }

    private var dayText: String {
        // 検証に使ったカレンダーで表示する（端末のタイムゾーンと違っても、保存される日付と同じ日を示すため）
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.calendar = review.calendar
        style.timeZone = review.calendar.timeZone
        return review.day.formatted(style)
    }

    private func approve() {
        guard !isFinished else { return }
        finish(with: AIWorkoutProposalReviewFormAction.approve(session, in: context))
    }

    private func cancel() {
        guard !isFinished else { return }
        finish(with: AIWorkoutProposalReviewFormAction.cancel(session))
    }

    // 保存・キャンセルが確定したときだけ閉じる。失敗時は値を残したまま理由を表示する
    private func finish(with outcome: AIWorkoutProposalReviewFormAction.Outcome) {
        switch outcome {
        case .saved, .closed:
            isFinished = true
            close()
        case let .failed(message):
            actionError = message
        }
    }

    // シートなら閉じる。画面の中に置いているときは、置いた側に知らせる
    private func close() {
        if let onFinish {
            onFinish()
        } else {
            dismiss()
        }
    }
}

#if DEBUG
// プレビュー専用の合成データ。メモリ上だけのstoreを使い、通常ストア・ネットワークには触れない。
// AIの応答を模した固定の候補で、本物のAI応答として扱う入口ではない
@MainActor private enum AIWorkoutProposalReviewPreviewFixture {
    struct Loaded {
        let session: AIWorkoutProposalCoordinator.ReviewSession
        let context: ModelContext
    }

    static func make(invalidValue: Bool = false) throws -> Loaded {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutProposalReviewPreview-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        let assist = MetricDefinition(name: "補助", unit: "段階", allowsDecimal: false, isRequired: false, sortOrder: 2)
        let exercise = Exercise(name: "合成種目A", metrics: [weight, reps, assist])
        context.insert(exercise)
        try context.save()

        // 日付の文字列化と候補の検証で同じ暦を使う（既存画面と同じ組み立てのグレゴリオ暦。端末の暦設定に左右されないため）
        let calendar = WorkoutCalendarLogic.calendar(timeZone: .current)
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: context)
        let set: [String: Any] = ["values": [
            ["metricID": weight.id.uuidString, "value": "60", "unit": "kg"],
            ["metricID": reps.id.uuidString, "value": "10", "unit": "回"],
        ]]
        let json: [String: Any] = [
            "kind": AIWorkoutProposal.createWorkoutKind,
            "day": Workout.dayString(from: .now, calendar: calendar),
            "entries": [["exerciseID": exercise.id.uuidString, "sets": [set, set, set]]],
        ]
        let proposal = try AIWorkoutProposal.decode(from: JSONSerialization.data(withJSONObject: json))
        let session = try coordinator.reviewSession(for: request.id, proposal: proposal, in: context, calendar: calendar)
        if invalidValue, let firstSet = session.review.entries.first?.sets.first {
            try session.review.setValue("6.5", exerciseID: exercise.id, setID: firstSet.id, metricID: reps.id)
        }
        return Loaded(session: session, context: context)
    }
}

@MainActor private struct AIWorkoutProposalReviewPreview: View {
    // body で作ると再描画のたびに新しいstoreになり、修正中の値が消えるので @State に一度だけ持つ
    @State private var loaded: AIWorkoutProposalReviewPreviewFixture.Loaded?

    init(invalidValue: Bool) {
        _loaded = State(initialValue: try? AIWorkoutProposalReviewPreviewFixture.make(invalidValue: invalidValue))
    }

    var body: some View {
        if let loaded {
            AIWorkoutProposalReviewForm(session: loaded.session, context: loaded.context)
        } else {
            Text("プレビュー用の合成データを作れませんでした。")
        }
    }
}

#Preview("確認中") {
    AIWorkoutProposalReviewPreview(invalidValue: false)
}

#Preview("検証エラー") {
    AIWorkoutProposalReviewPreview(invalidValue: true)
}
#endif
