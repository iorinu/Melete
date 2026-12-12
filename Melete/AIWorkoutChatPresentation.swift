import Foundation
import Observation
import SwiftData

@Observable @MainActor final class AIWorkoutChatPresentation {
    struct Message: Identifiable, Equatable {
        enum Role: Equatable {
            case user
            case assistant
        }

        let id: UUID
        let role: Role
        let text: String

        init(id: UUID = UUID(), role: Role, text: String) {
            self.id = id
            self.role = role
            self.text = text
        }
    }

    var inputText = ""
    // 次の送信に直近の運動記録を付けるか（入力欄のスイッチ）。初期値はオフで、送信に成功したらオフに戻す
    var includeRecentWorkouts = false
    // AIが直近の記録を求め、送るかどうかを利用者が選ぶのを待っているか
    private(set) var isAwaitingRecentWorkoutsPermission = false
    // 記録を求められた依頼の入力文。送り直しに成功したら会話の履歴に加え、断ったら入力欄に戻す
    private var recentWorkoutsRequestText: String?
    // AIが目標の一覧を求め、送るかどうかを利用者が選ぶのを待っているか
    private(set) var isAwaitingGoalsPermission = false
    // 目標の一覧を求められた依頼の入力文（直近の記録の要求と同じ扱い）
    private var goalsRequestText: String?
    private(set) var messages: [Message] = []
    private(set) var pendingQuestion: String?
    private(set) var reviewSession: AIWorkoutProposalCoordinator.ReviewSession?
    // 体重の確認カード。承認・キャンセルするまで表示する
    private(set) var bodyWeightReview: AIBodyWeightReview?
    // 目標の確認カード。承認・キャンセルするまで表示する
    private(set) var goalReview: AIGoalReview?
    // 体重を保存・削除したときの知らせ。次の送信で消す
    private(set) var noticeMessage: String?
    private(set) var errorMessage: String?
    private(set) var isSending = false

    var isCancelling: Bool { coordinator.isCancelling }

    // 運動記録の確認画面か体重の確認カードを出していて、まだ終わっていないか。この間は次の依頼を送れない
    var hasOpenReview: Bool { reviewSession != nil || bodyWeightReview != nil || goalReview != nil }

    // AIがデータ（直近の記録・目標の一覧）を求め、利用者の判断を待っているか。この間は次の依頼を送れない
    var isAwaitingPermission: Bool { isAwaitingRecentWorkoutsPermission || isAwaitingGoalsPermission }

    private let coordinator: AIWorkoutChatCoordinator
    private let context: ModelContext
    private let calendar: Calendar

    init(coordinator: AIWorkoutChatCoordinator, context: ModelContext, calendar: Calendar = .current) {
        self.coordinator = coordinator
        self.context = context
        self.calendar = calendar
    }

    func submit() async {
        // async処理を始める前に状態を立て、連続タップによる二重送信を防ぐ。
        guard !isSending, !coordinator.isBusy else { return }
        let text = inputText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = AIWorkoutChatError.emptyMessage.localizedDescription
            return
        }

        isSending = true
        errorMessage = nil
        noticeMessage = nil
        let answeringQuestion = coordinator.pendingQuestion
        let includeRecent = includeRecentWorkouts
        do {
            let outcome: AIWorkoutChatCoordinator.Outcome
            if answeringQuestion != nil {
                outcome = try await coordinator.answer(text, includeRecentWorkouts: includeRecent, in: context, calendar: calendar)
            } else {
                outcome = try await coordinator.send(text, includeRecentWorkouts: includeRecent, in: context, calendar: calendar)
            }
            // 記録を付けるのは1回の送信ごとに選ぶ。付けたまま次の依頼を送らないよう、送信できたらオフに戻す
            includeRecentWorkouts = false
            show(outcome, for: text)
            if inputText == text { inputText = "" }
        } catch let error as AIWorkoutChatError {
            errorMessage = error.localizedDescription
        } catch {
            // provider等の任意エラー内容には個人情報が含まれる可能性があるため表示しない。
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
        isSending = false
    }

    // AIが記録を求めたので、直近の記録を付けて同じ依頼を送り直す（利用者が「送る」を選んだとき）
    func sendRecentWorkouts() async {
        guard !isSending, isAwaitingRecentWorkoutsPermission else { return }
        isSending = true
        errorMessage = nil
        let text = recentWorkoutsRequestText ?? ""
        do {
            let outcome = try await coordinator.resendWithRecentWorkouts(in: context, calendar: calendar)
            recentWorkoutsRequestText = nil
            isAwaitingRecentWorkoutsPermission = false
            show(outcome, for: text)
        } catch let error as AIWorkoutChatError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
        // 送り直しが失敗・取り消しで終わったら許可待ちも終わる。入力文は入力欄に戻して、もう一度送れるようにする
        if !coordinator.isAwaitingRecentWorkoutsPermission && isAwaitingRecentWorkoutsPermission {
            isAwaitingRecentWorkoutsPermission = false
            restoreRecentWorkoutsRequestText()
        }
        isSending = false
    }

    // 直近の記録を送らない（利用者が「送らない」を選んだとき）。何も送らず、入力文を入力欄に戻す
    func declineRecentWorkouts() {
        guard isAwaitingRecentWorkoutsPermission, !isSending else { return }
        coordinator.declineRecentWorkouts()
        isAwaitingRecentWorkoutsPermission = false
        restoreRecentWorkoutsRequestText()
        errorMessage = L10n.string("chat.recentWorkouts.declined")
    }

    // AIが目標の一覧を求めたので、目標の一覧を付けて同じ依頼を送り直す（利用者が「送る」を選んだとき）
    func sendGoals() async {
        guard !isSending, isAwaitingGoalsPermission else { return }
        isSending = true
        errorMessage = nil
        let text = goalsRequestText ?? ""
        do {
            let outcome = try await coordinator.resendWithGoals(in: context, calendar: calendar)
            goalsRequestText = nil
            isAwaitingGoalsPermission = false
            show(outcome, for: text)
        } catch let error as AIWorkoutChatError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
        // 送り直しが失敗・取り消しで終わったら許可待ちも終わる。入力文は入力欄に戻して、もう一度送れるようにする
        if !coordinator.isAwaitingGoalsPermission && isAwaitingGoalsPermission {
            isAwaitingGoalsPermission = false
            restoreGoalsRequestText()
        }
        isSending = false
    }

    // 目標の一覧を送らない（利用者が「送らない」を選んだとき）。何も送らず、入力文を入力欄に戻す
    func declineGoals() {
        guard isAwaitingGoalsPermission, !isSending else { return }
        coordinator.declineGoals()
        isAwaitingGoalsPermission = false
        restoreGoalsRequestText()
        errorMessage = L10n.string("chat.goals.declined")
    }

    private func restoreGoalsRequestText() {
        if let text = goalsRequestText, inputText.isEmpty { inputText = text }
        goalsRequestText = nil
    }

    private func restoreRecentWorkoutsRequestText() {
        if let text = recentWorkoutsRequestText, inputText.isEmpty { inputText = text }
        recentWorkoutsRequestText = nil
    }

    // 送信の結果を画面の状態に反映する。履歴には成功した依頼だけを加える
    private func show(_ outcome: AIWorkoutChatCoordinator.Outcome, for text: String) {
        switch outcome {
        case let .question(question):
            messages.append(Message(role: .user, text: text))
            pendingQuestion = question
            messages.append(Message(role: .assistant, text: question))
        case let .review(session):
            messages.append(Message(role: .user, text: text))
            pendingQuestion = nil
            reviewSession = session
        case let .bodyWeightReview(review):
            messages.append(Message(role: .user, text: text))
            pendingQuestion = nil
            bodyWeightReview = review
        case let .goalReview(review):
            messages.append(Message(role: .user, text: text))
            pendingQuestion = nil
            goalReview = review
        case .goalsRequested:
            // まだ依頼は終わっていないので履歴には加えない。送るかどうかを選んでもらう
            goalsRequestText = text
            isAwaitingGoalsPermission = true
        case .recentWorkoutsRequested:
            // まだ依頼は終わっていないので履歴には加えない。送るかどうかを選んでもらう
            recentWorkoutsRequestText = text
            isAwaitingRecentWorkoutsPermission = true
        }
    }

    func approveReview() -> AIWorkoutProposalReviewFormAction.Outcome? {
        guard let session = reviewSession else { return nil }
        let outcome = AIWorkoutProposalReviewFormAction.approve(session, in: context)
        switch outcome {
        case .saved:
            reviewSession = nil
            errorMessage = nil
            // 保存完了後のreviewをcoordinatorから解放する。保存自体は上のapprove経由のみ。
            try? coordinator.cancelCurrent()
        case .closed:
            reviewSession = nil
            try? coordinator.cancelCurrent()
        case .failed:
            // review由来の任意文字列は画面へ流さず、安全な固定文言にする。
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
        return outcome
    }

    // 体重の確認カードを承認する。保存・削除はcoordinator（=AIBodyWeightReview.approve）だけが行う
    func approveBodyWeightReview() {
        guard let review = bodyWeightReview else { return }
        do {
            try coordinator.approveBodyWeight()
            bodyWeightReview = nil
            errorMessage = nil
            noticeMessage = Self.savedNotice(for: review.change)
        } catch let error as AIWorkoutChatError {
            showBodyWeightApprovalError(error, for: review)
        } catch let error as AIBodyWeightError {
            // coordinator の冒頭の確認（確認カードがもう無いなど）は AIBodyWeightError.notPending をそのまま投げる。
            // coordinator の投げる型は変えず、想定内の型だけをここで包んで同じ経路で表示する
            showBodyWeightApprovalError(.bodyWeight(error), for: review)
        } catch {
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
    }

    private func showBodyWeightApprovalError(_ error: AIWorkoutChatError, for review: AIBodyWeightReview) {
        let operation: AIWorkoutChatErrorText.Operation
        switch review.change {
        case let .record(_, _, previous): operation = previous == nil ? .bodyWeightSave : .bodyWeightOverwrite
        case .delete: operation = .bodyWeightDelete
        }
        errorMessage = AIWorkoutChatErrorText.message(for: error, operation: operation)
        // 確認した後に変わっていた（stale）など、確認カードが終わったときは閉じる。それ以外は承認し直せるよう残す
        if review.state == .cancelled { bodyWeightReview = nil }
    }

    // 目標の確認カードを承認する。保存・削除はcoordinator（=AIGoalReview.approve）だけが行う
    func approveGoalReview() {
        guard let review = goalReview else { return }
        do {
            try coordinator.approveGoal()
            goalReview = nil
            errorMessage = nil
            switch review.change {
            case .create: noticeMessage = L10n.string("chat.goal.notice.created")
            case .update: noticeMessage = L10n.string("chat.goal.notice.updated")
            case .delete: noticeMessage = L10n.string("chat.goal.notice.deleted")
            }
        } catch let error as AIWorkoutChatError {
            showGoalApprovalError(error, for: review)
        } catch let error as AIGoalError {
            // 体重と同じく、coordinator の冒頭の確認が投げる AIGoalError.notPending をここで包んで表示する
            showGoalApprovalError(.goal(error), for: review)
        } catch {
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
    }

    private func showGoalApprovalError(_ error: AIWorkoutChatError, for review: AIGoalReview) {
        let operation: AIWorkoutChatErrorText.Operation
        switch review.change {
        case .create, .update: operation = .goalSave
        case .delete: operation = .goalDelete
        }
        errorMessage = AIWorkoutChatErrorText.message(for: error, operation: operation)
        if review.state == .cancelled { goalReview = nil }
    }

    private static func savedNotice(for change: AIBodyWeightReview.Change) -> String {
        switch change {
        case let .record(day, scaledValue, previous):
            // 値と単位は翻訳せずそのまま差し込む。日付と値をどこに置くかは翻訳側（%1$@=日付、%2$@=値）で決める
            let value = "\(BodyWeightInput.formatted(scaledValue))\(BodyWeightInput.unit)"
            return previous == nil
                ? L10n.format("chat.bodyWeight.notice.recorded", MainView.displayDay(day), value)
                : L10n.format("chat.bodyWeight.notice.updated", MainView.displayDay(day), value)
        case let .delete(target):
            return L10n.format("chat.bodyWeight.notice.deleted", MainView.displayDay(target.day))
        }
    }

    func refreshReviewState() {
        guard let session = reviewSession else { return }
        switch session.status {
        case .saved, .cancelled:
            reviewSession = nil
        case .awaitingResponse, .reviewing, nil:
            // 応答待ち・確認中・状態不明は終了とみなさず、画面を維持する。
            break
        }
    }

    func cancel() {
        do {
            try coordinator.cancelCurrent()
            // 記録の許可待ちだけがある場合は、取り消しで許可待ちも終わる（何も送らない）
            if isAwaitingRecentWorkoutsPermission && !coordinator.isAwaitingRecentWorkoutsPermission {
                isAwaitingRecentWorkoutsPermission = false
                restoreRecentWorkoutsRequestText()
            }
            if isAwaitingGoalsPermission && !coordinator.isAwaitingGoalsPermission {
                isAwaitingGoalsPermission = false
                restoreGoalsRequestText()
            }
            // 送信中の取消ではproviderの停止確認までisSendingを維持する。
            // 確認画面の取消はsessionを閉じ、回答待ち会話の取消は質問履歴も破棄する。
            if !isSending {
                reviewSession = nil
                bodyWeightReview = nil
                goalReview = nil
                if pendingQuestion != nil { messages = [] }
                pendingQuestion = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
    }
}
