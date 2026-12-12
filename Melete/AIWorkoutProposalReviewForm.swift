import SwiftData
import SwiftUI

// AIの提案の確認画面（運動記録の作成・変更・削除）の表示文言。
// 文言だけを持ち、保存・削除・承認の処理は変えない。種目名・項目名・単位・入力値・日付は
// 利用者の値（または表示用に整えた値）なので翻訳せず、そのまま差し込む
enum AIWorkoutProposalReviewText {
    // 画面の種類。見出し・説明・承認ボタンの文言を選ぶのに使う
    enum Kind: Equatable {
        case create
        case edit
        case delete

        init(_ change: AIWorkoutRecordChange?) {
            switch change {
            case nil: self = .create
            case .edit?: self = .edit
            case .deleteSet?, .deleteRecord?, .deleteWorkout?: self = .delete
            }
        }
    }

    // 削除の影響。どこまで消えるかを、対象の数から決める（表示する範囲を取り違えないよう、呼び出し側の数をそのまま渡す）
    enum DeletionScope: Equatable {
        // isLastSet: 種目記録のセットが1つだけ。isOnlyRecord: 運動記録の種目記録が1つだけ
        case set(isLastSet: Bool, isOnlyRecord: Bool)
        case record(isOnlyRecord: Bool)
        case workout
    }

    // 変更・削除の内容を示す枠の見出し
    enum Section: Equatable {
        case deleteSet
        case deleteRecord
        case deleteWorkout
        case editTarget
        case dayChange
        case valueChanges
        case addedSets
    }

    static func title(_ kind: Kind, localizer: Localizer = L10n.current) -> String {
        switch kind {
        case .create: localizer.string("aiReview.workout.title.create")
        case .edit: localizer.string("aiReview.workout.title.edit")
        case .delete: localizer.string("aiReview.workout.title.delete")
        }
    }

    // 説明文には承認ボタンの名前が入る。ボタンの文言と食い違わないよう、テストで照合する
    static func description(_ kind: Kind, localizer: Localizer = L10n.current) -> String {
        switch kind {
        case .create: localizer.string("aiReview.workout.description.create")
        case .edit: localizer.string("aiReview.workout.description.edit")
        case .delete: localizer.string("aiReview.workout.description.delete")
        }
    }

    // 承認ボタン。運動記録・体重・目標の確認で共通に使う
    static func approveButton(isDeletion: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isDeletion ? "aiReview.approveAndDelete" : "aiReview.approveAndSave")
    }

    static func cancelButton(localizer: Localizer = L10n.current) -> String {
        localizer.string("common.cancel")
    }

    static func dayLabel(localizer: Localizer = L10n.current) -> String {
        localizer.string("form.workout.day")
    }

    static func newExerciseTitle(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.workout.newExercise.title")
    }

    static func newExerciseNotice(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.workout.newExercise.notice")
    }

    // 新しく作る種目の項目1行（名前・単位・入力の形式・必須か）
    static func newExerciseMetricLine(name: String, unit: String, allowsDecimal: Bool, isRequired: Bool,
                                      localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.newExercise.metric", name, unit,
                         localizer.string(allowsDecimal ? "form.workout.value.decimal" : "form.metric.format.integer"),
                         requirement(isRequired: isRequired, localizer: localizer))
    }

    // 候補の種目の見出し。新しく作る種目には印を付ける
    static func entryTitle(exerciseName: String, isNewExercise: Bool, localizer: Localizer = L10n.current) -> String {
        isNewExercise ? localizer.format("aiReview.workout.entry.new", exerciseName) : exerciseName
    }

    static func setHeader(_ number: Int, localizer: Localizer = L10n.current) -> String {
        localizer.format("form.workout.setNumber", number)
    }

    static func metricLabel(name: String, unit: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.metric.label", name, unit)
    }

    static func requirement(isRequired: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isRequired ? "form.metric.required" : "form.metric.optional")
    }

    static func valuePlaceholder(allowsDecimal: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(allowsDecimal ? "form.workout.value.decimal" : "form.workout.value.integer")
    }

    // 入力欄の読み上げ。種目・セット番号・項目・単位・必須かを、翻訳側で並べ替えられるよう位置指定で差し込む
    static func valueAccessibilityLabel(exerciseName: String, setNumber: Int, metricName: String, unit: String,
                                        isRequired: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.value.accessibility", exerciseName, setNumber, metricName, unit,
                         requirement(isRequired: isRequired, localizer: localizer))
    }

    static func sectionTitle(_ section: Section, localizer: Localizer = L10n.current) -> String {
        switch section {
        case .deleteSet: localizer.string("aiReview.workout.section.deleteSet")
        case .deleteRecord: localizer.string("aiReview.workout.section.deleteRecord")
        case .deleteWorkout: localizer.string("aiReview.workout.section.deleteWorkout")
        case .editTarget: localizer.string("aiReview.workout.section.editTarget")
        case .dayChange: localizer.string("aiReview.workout.section.dayChange")
        case .valueChanges: localizer.string("aiReview.workout.section.valueChanges")
        case .addedSets: localizer.string("aiReview.workout.section.addedSets")
        }
    }

    static func deletionConsequence(_ scope: DeletionScope, localizer: Localizer = L10n.current) -> String {
        switch scope {
        case let .set(isLastSet, isOnlyRecord):
            // 最後のセットでなければ、種目記録・運動記録の数にかかわらず他のセットが残る
            guard isLastSet else { return localizer.string("form.workout.deleteSet.otherSetsRemain") }
            return localizer.string(isOnlyRecord
                ? "aiReview.workout.consequence.lastSetDeletesWorkout"
                : "aiReview.workout.consequence.lastSetDeletesRecord")
        case let .record(isOnlyRecord):
            return localizer.string(isOnlyRecord
                ? "aiReview.workout.consequence.lastRecordDeletesWorkout"
                : "aiReview.workout.consequence.otherRecordsRemain")
        case .workout:
            return localizer.string("aiReview.workout.consequence.deleteWorkout")
        }
    }

    // displayDay は表示用に整えた日付
    static func dayLine(_ displayDay: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.dayLine", displayDay)
    }

    // 種目・セット番号と値の1行（削除するセット、追加するセット）
    static func setLine(exerciseName: String, setOrder: Int, values: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.setLine", exerciseName, setOrder, values)
    }

    // 種目記録の中のセット1行（種目名は見出しに出す）
    static func setValues(setOrder: Int, values: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("form.workout.setValueSummary", setOrder, values)
    }

    // 削除する運動記録の中の種目記録1行。セット数は複数形を翻訳側で選ぶ
    static func recordSummary(exerciseName: String, setCount: Int, localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.recordSummary", exerciseName, localizer.format("aiReview.workout.setCount", setCount))
    }

    static func dayChange(from original: String, to new: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.dayChange", original, new)
    }

    static func valueChangeLine(exerciseName: String, setOrder: Int, metricName: String, previous: String, new: String,
                                localizer: Localizer = L10n.current) -> String {
        localizer.format("aiReview.workout.valueChange", exerciseName, setOrder, metricName, previous, new)
    }

    // 値と単位。空なら「未入力」。値・単位は利用者の値なので変換しない
    static func valueText(_ text: String, unit: String, localizer: Localizer = L10n.current) -> String {
        text.isEmpty ? localizer.string("form.workout.value.unentered") : "\(text)\(unit)"
    }

    static func valueSummary(_ set: WorkoutSetSnapshot, localizer: Localizer = L10n.current) -> String {
        let values = set.values.sorted { $0.name < $1.name }.map { value in
            "\(value.name) \(value.scaledValue.map { "\(WorkoutAnalysis.formatted($0))\(value.unit)" } ?? localizer.string("form.workout.value.unentered"))"
        }
        return values.isEmpty ? noValues(localizer: localizer) : values.joined(separator: " / ")
    }

    static func noValues(localizer: Localizer = L10n.current) -> String {
        localizer.string("form.workout.noValues")
    }

    static func unexpectedError(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.workout.error.unexpected")
    }

    // 既存の運動記録の変更を承認したときに、確認後に対象が変わっていて保存・削除できなかった場合の文言
    static func changedAfterReview(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.workout.error.changedAfterReview")
    }
}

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
    // localizer は失敗時の文言の言語だけに使う（テストで言語を固定するため）。保存の処理には影響しない
    static func approve(_ session: AIWorkoutProposalCoordinator.ReviewSession, in context: ModelContext, localizer: Localizer = L10n.current, persist: (ModelContext) throws -> Void = { try $0.save() }) -> Outcome {
        switch session.review.state {
        case .pending: break
        case .saving: return .failed(AIWorkoutProposalReviewError.inProgress.errorDescription(localizer: localizer))
        case let .saved(workoutID): return .saved(workoutID: workoutID)
        case .cancelled: return .closed
        }
        // 修正後の値に問題があれば保存を試みない（保存境界でも同じ検証をするが、ここで先に止めて理由を示す）
        if let message = session.review.validationMessage(localizer: localizer) { return .failed(message) }
        do {
            let workoutID = try session.commit(in: context, persist: persist)
            return .saved(workoutID: workoutID)
        } catch {
            // 既知のドメインエラーだけ説明し、それ以外の本文は表示しない。
            if let error = error as? AIWorkoutProposalReviewError {
                return .failed(error.errorDescription(localizer: localizer))
            }
            // 既存の運動記録の変更で、通常画面と同じ保存境界が「確認後に変わった」と拒否した場合
            if session.review.change != nil, error is WorkoutValueEditError || error is WorkoutSetDeletionError {
                return .failed(AIWorkoutProposalReviewText.changedAfterReview(localizer: localizer))
            }
            return .failed(AIWorkoutProposalReviewText.unexpectedError(localizer: localizer))
        }
    }

    static func cancel(_ session: AIWorkoutProposalCoordinator.ReviewSession, localizer: Localizer = L10n.current) -> Outcome {
        do {
            try session.cancel()
            return .closed
        } catch {
            // 保存処理中・保存済みの候補はキャンセルできない。保存済みなのに「キャンセルした」とは扱わない
            if let error = error as? AIWorkoutProposalReviewError {
                return .failed(error.errorDescription(localizer: localizer))
            }
            return .failed(AIWorkoutProposalReviewText.unexpectedError(localizer: localizer))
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
                        LabeledContent(AIWorkoutProposalReviewText.dayLabel()) {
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
                Button(AIWorkoutProposalReviewText.cancelButton()) { cancel() }
                    // Escでのキャンセルはシートのときだけ。パネルの中ではEscはパネルを閉じる操作なので、
                    // 候補を残したまま閉じたいときに候補をキャンセルしてしまわないよう割り当てない
                    .keyboardShortcut(onFinish == nil ? .cancelAction : nil)
                    .disabled(!isEditable)
                    .accessibilityIdentifier("cancelAIProposalButton")
                // 承認は明示的なクリックに限る（値の入力中にReturnキーで誤って承認しないよう、defaultActionは割り当てない）
                Button(AIWorkoutProposalReviewText.approveButton(isDeletion: review.change?.isDeletion == true)) { approve() }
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
            Text(AIWorkoutProposalReviewText.newExerciseTitle()).font(.headline)
            Text(newExercise.name)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("aiProposalNewExerciseName")
            ForEach(newExercise.metrics, id: \.id) { metric in
                Text(AIWorkoutProposalReviewText.newExerciseMetricLine(name: metric.name, unit: metric.unit,
                                                                        allowsDecimal: metric.allowsDecimal, isRequired: metric.isRequired))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AIWorkoutProposalReviewText.newExerciseNotice())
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
        AIWorkoutProposalReviewText.entryTitle(exerciseName: entry.exerciseName, isNewExercise: entry.exerciseID == review.newExercise?.id)
    }

    @ViewBuilder private func setEditor(entry: WorkoutEntryDraft, set: WorkoutSetDraft, setIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AIWorkoutProposalReviewText.setHeader(setIndex + 1)).font(.headline)
            ForEach(entry.metricSnapshots, id: \.id) { metric in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(AIWorkoutProposalReviewText.metricLabel(name: metric.name, unit: metric.unit))
                        Text(AIWorkoutProposalReviewText.requirement(isRequired: metric.isRequired))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    TextField(AIWorkoutProposalReviewText.valuePlaceholder(allowsDecimal: metric.allowsDecimal), text: valueBinding(exerciseID: entry.exerciseID, setID: set.id, metricID: metric.id))
                        .frame(minWidth: 100, maxWidth: 180)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(AIWorkoutProposalReviewText.valueAccessibilityLabel(
                            exerciseName: entry.exerciseName, setNumber: setIndex + 1, metricName: metric.name,
                            unit: metric.unit, isRequired: metric.isRequired))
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
                    actionError = error.errorDescription(localizer: L10n.current)
                } else {
                    actionError = AIWorkoutProposalReviewText.unexpectedError()
                }
            }
        })
    }

    private var titleText: String {
        AIWorkoutProposalReviewText.title(AIWorkoutProposalReviewText.Kind(review.change))
    }

    private var descriptionText: String {
        AIWorkoutProposalReviewText.description(AIWorkoutProposalReviewText.Kind(review.change))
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
                changeSection(AIWorkoutProposalReviewText.sectionTitle(.deleteSet)) {
                    Text(AIWorkoutProposalReviewText.dayLine(MainView.displayDay(target.workoutDay)))
                    Text(AIWorkoutProposalReviewText.setLine(
                        exerciseName: record.exerciseName, setOrder: set?.sortOrder ?? 0,
                        values: set.map { AIWorkoutProposalReviewText.valueSummary($0) } ?? AIWorkoutProposalReviewText.noValues()))
                        .accessibilityIdentifier("aiChangeDeleteSetSummary")
                }
                consequenceText(AIWorkoutProposalReviewText.deletionConsequence(
                    .set(isLastSet: record.sets.count == 1, isOnlyRecord: target.workoutRecords.count == 1)))
            case let .deleteRecord(target):
                changeSection(AIWorkoutProposalReviewText.sectionTitle(.deleteRecord)) {
                    Text(AIWorkoutProposalReviewText.dayLine(MainView.displayDay(target.workoutDay)))
                    Text(target.record.exerciseName).font(.headline)
                    ForEach(target.record.sets.sorted { $0.sortOrder < $1.sortOrder }, id: \.id) { set in
                        Text(AIWorkoutProposalReviewText.setValues(setOrder: set.sortOrder, values: AIWorkoutProposalReviewText.valueSummary(set)))
                    }
                }
                consequenceText(AIWorkoutProposalReviewText.deletionConsequence(.record(isOnlyRecord: target.workoutRecords.count == 1)))
            case let .deleteWorkout(target):
                changeSection(AIWorkoutProposalReviewText.sectionTitle(.deleteWorkout)) {
                    Text(AIWorkoutProposalReviewText.dayLine(MainView.displayDay(target.workoutDay)))
                    ForEach(target.workoutRecords.sorted { $0.sortOrder < $1.sortOrder }, id: \.id) { record in
                        Text(AIWorkoutProposalReviewText.recordSummary(exerciseName: record.exerciseName, setCount: record.sets.count))
                    }
                }
                consequenceText(AIWorkoutProposalReviewText.deletionConsequence(.workout))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("aiChangeSummary")
    }

    @ViewBuilder private func editSummary(_ plan: AIWorkoutEditPlan) -> some View {
        changeSection(AIWorkoutProposalReviewText.sectionTitle(.editTarget)) {
            Text(formatted(plan.originalDay))
        }
        if let newDay = plan.newDay {
            changeSection(AIWorkoutProposalReviewText.sectionTitle(.dayChange)) {
                Text(AIWorkoutProposalReviewText.dayChange(from: formatted(plan.originalDay), to: formatted(newDay)))
                    .accessibilityIdentifier("aiChangeNewDay")
            }
        }
        if !plan.valueChanges.isEmpty {
            changeSection(AIWorkoutProposalReviewText.sectionTitle(.valueChanges)) {
                ForEach(plan.valueChanges) { change in
                    let draft = change.draft
                    Text(AIWorkoutProposalReviewText.valueChangeLine(
                        exerciseName: draft.exerciseName, setOrder: draft.setOrder, metricName: draft.name,
                        previous: AIWorkoutProposalReviewText.valueText(change.previousText, unit: draft.unit),
                        new: AIWorkoutProposalReviewText.valueText(draft.text, unit: draft.unit)))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if !plan.addedSets.isEmpty {
            changeSection(AIWorkoutProposalReviewText.sectionTitle(.addedSets)) {
                ForEach(plan.addedSets) { added in
                    let values = added.draft.metrics.map { metric in
                        "\(metric.name) \(AIWorkoutProposalReviewText.valueText(added.draft.values[metric.id] ?? "", unit: metric.unit))"
                    }
                    Text(AIWorkoutProposalReviewText.setLine(exerciseName: added.draft.exerciseName, setOrder: added.setOrder,
                                                             values: values.joined(separator: " / ")))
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

    // 検証に使ったカレンダーで表示する（端末のタイムゾーンと違っても、保存される日付と同じ日を示すため）。
    // 語は表示言語にする（ロケールを指定しないとmacOSの言語になり、英語表示でも「2026年12月12日」と出る）
    private func formatted(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted, locale: L10n.dateLocale)
        style.calendar = review.calendar
        style.timeZone = review.calendar.timeZone
        return date.formatted(style)
    }

    private var dayText: String { formatted(review.day) }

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
