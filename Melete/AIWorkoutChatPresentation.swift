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
    private(set) var messages: [Message] = []
    private(set) var pendingQuestion: String?
    private(set) var reviewSession: AIWorkoutProposalCoordinator.ReviewSession?
    private(set) var errorMessage: String?
    private(set) var isSending = false

    var isCancelling: Bool { coordinator.isCancelling }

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
        errorMessage = "直近の記録を送らずに取り消しました。何も保存していません。"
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
            // 送信中の取消ではproviderの停止確認までisSendingを維持する。
            // 確認画面の取消はsessionを閉じ、回答待ち会話の取消は質問履歴も破棄する。
            if !isSending {
                reviewSession = nil
                if pendingQuestion != nil { messages = [] }
                pendingQuestion = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
    }
}
