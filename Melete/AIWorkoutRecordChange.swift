import Foundation

// AIが提案する、既存の運動記録の変更（編集・削除）。
// 確認画面に表示する内容（変更前と変更後、削除の影響範囲）と、承認時に通常画面と同じV1の保存境界へ渡す値を持つ。
// 作るのは AIWorkoutProposalValidation（検証済みの内容だけ）で、承認は AIWorkoutProposalReview を通してだけ行う
enum AIWorkoutRecordChange: Equatable {
    // 1つの運動記録の中の、値の修正・セットの追加・日付の変更（まとめて1回で保存する）
    case edit(AIWorkoutEditPlan)
    // 削除は1回に1つだけ。空になる親（種目記録・運動記録）も通常画面と同じ規則で一緒に削除する
    case deleteSet(WorkoutSetDeletionTarget)
    case deleteRecord(WorkoutRecordDeletionTarget)
    case deleteWorkout(WorkoutDeletionTarget)

    var workoutID: UUID {
        switch self {
        case let .edit(plan): plan.workoutID
        case let .deleteSet(target): target.workoutID
        case let .deleteRecord(target): target.workoutID
        case let .deleteWorkout(target): target.workoutID
        }
    }

    var isDeletion: Bool {
        if case .edit = self { return false }
        return true
    }
}

struct AIWorkoutEditPlan: Equatable {
    // 値の修正。draftは保存済みの値のスナップショット（名前・単位・形式）に、修正後の文字列を入れたもの
    struct ValueChange: Identifiable, Equatable {
        let draft: WorkoutValueEditDraft
        // 修正前の値（未入力なら空文字）
        let previousText: String

        var id: UUID { draft.valueID }
    }

    // 追加するセット。setOrderは確認画面に出す番号（保存時にも同じ順で割り当てられる）
    struct AddedSet: Identifiable, Equatable {
        let draft: WorkoutSetAdditionDraft
        let setOrder: Int

        var id: UUID { draft.id }

        static func == (lhs: AddedSet, rhs: AddedSet) -> Bool {
            lhs.draft.id == rhs.draft.id && lhs.draft.recordID == rhs.draft.recordID && lhs.draft.values == rhs.draft.values
                && lhs.draft.metrics == rhs.draft.metrics && lhs.setOrder == rhs.setOrder
        }
    }

    let workoutID: UUID
    // 確認画面を作った時点の運動記録。承認時に、これと最新の記録が一致するときだけ保存する
    let baseline: WorkoutAdditionBaseline
    // 今の実施日と、変更後の実施日（変更しないならnil）
    let originalDay: Date
    let newDay: Date?
    let valueChanges: [ValueChange]
    let addedSets: [AddedSet]
}
