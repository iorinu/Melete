import AppKit
import Combine
import Foundation
import Observation
import SwiftData
import SwiftUI

// 1つの画面の入力欄の文章。入力途中の文章は画面ごとに持ち、会話（AIWorkoutChatPresentation）とは分ける。
// メインウィンドウはウィンドウごと、メニューバーのパネルはパネル用に1つ持つ。メモリにだけ持ち、保存しない
@Observable @MainActor final class AIWorkoutChatDraft {
    var text = ""

    init(text: String = "") {
        self.text = text
    }
}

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

    // 次の送信に直近の運動記録を付けるか（入力欄のスイッチ）。初期値はオフで、送信に成功したらオフに戻す。
    // 入力欄の文章と違い、会話と一緒に共有する（メインウィンドウでオンにすると、パネルからの送信にも付く）
    var includeRecentWorkouts = false
    // AIが直近の記録を求め、送るかどうかを利用者が選ぶのを待っているか
    private(set) var isAwaitingRecentWorkoutsPermission = false
    // 記録を求められた依頼の入力文。送り直しに成功したら会話の履歴に加え、断ったら操作した画面の入力欄に戻す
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

    // 送信を押した画面の入力欄（draft）の文章を送る。成功したら、その画面の入力欄だけを空にする
    func submit(from draft: AIWorkoutChatDraft) async {
        // async処理を始める前に状態を立て、連続タップによる二重送信を防ぐ。
        guard !isSending, !coordinator.isBusy else { return }
        let text = draft.text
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
            // 送っている間に書き直した文章は消さない
            if draft.text == text { draft.text = "" }
        } catch let error as AIWorkoutChatError {
            errorMessage = error.localizedDescription
        } catch {
            // provider等の任意エラー内容には個人情報が含まれる可能性があるため表示しない。
            errorMessage = AIWorkoutChatError.unexpected.localizedDescription
        }
        isSending = false
    }

    // AIが記録を求めたので、直近の記録を付けて同じ依頼を送り直す（利用者が「送る」を選んだとき）。
    // 失敗したときは、操作した画面の入力欄（draft）に依頼の文章を戻す
    func sendRecentWorkouts(from draft: AIWorkoutChatDraft) async {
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
            restoreRecentWorkoutsRequestText(into: draft)
        }
        isSending = false
    }

    // 直近の記録を送らない（利用者が「送らない」を選んだとき）。何も送らず、入力文を操作した画面の入力欄に戻す
    func declineRecentWorkouts(into draft: AIWorkoutChatDraft) {
        guard isAwaitingRecentWorkoutsPermission, !isSending else { return }
        coordinator.declineRecentWorkouts()
        isAwaitingRecentWorkoutsPermission = false
        restoreRecentWorkoutsRequestText(into: draft)
        errorMessage = L10n.string("chat.recentWorkouts.declined")
    }

    // AIが目標の一覧を求めたので、目標の一覧を付けて同じ依頼を送り直す（利用者が「送る」を選んだとき）。
    // 失敗したときは、操作した画面の入力欄（draft）に依頼の文章を戻す
    func sendGoals(from draft: AIWorkoutChatDraft) async {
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
            restoreGoalsRequestText(into: draft)
        }
        isSending = false
    }

    // 目標の一覧を送らない（利用者が「送らない」を選んだとき）。何も送らず、入力文を操作した画面の入力欄に戻す
    func declineGoals(into draft: AIWorkoutChatDraft) {
        guard isAwaitingGoalsPermission, !isSending else { return }
        coordinator.declineGoals()
        isAwaitingGoalsPermission = false
        restoreGoalsRequestText(into: draft)
        errorMessage = L10n.string("chat.goals.declined")
    }

    // 依頼の文章は、戻す先の入力欄が空のときだけ戻す（書きかけの文章を上書きしないため）。
    // 戻す先がない（nil）ときは戻さずに捨てる
    private func restoreGoalsRequestText(into draft: AIWorkoutChatDraft?) {
        if let text = goalsRequestText, let draft, draft.text.isEmpty { draft.text = text }
        goalsRequestText = nil
    }

    private func restoreRecentWorkoutsRequestText(into draft: AIWorkoutChatDraft?) {
        if let text = recentWorkoutsRequestText, let draft, draft.text.isEmpty { draft.text = text }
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
            noticeMessage = Self.savedNotice(for: session.review.change)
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

    // 運動記録の候補を保存したときの知らせ。会話と一緒に共有するので、どの画面で承認しても、
    // パネルとすべてのメインウィンドウに同じ知らせが出て、次の送信で消える
    private static func savedNotice(for change: AIWorkoutRecordChange?) -> String {
        guard let change else { return L10n.string("chat.workout.notice.saved") }
        return L10n.string(change.isDeletion ? "chat.workout.notice.deleted" : "chat.workout.notice.updated")
    }

    // 確認画面（シート・パネル内）で保存・キャンセルが確定した後に呼ぶ。どの画面から呼んでも、最初の1回だけが反映される
    func refreshReviewState() {
        guard let session = reviewSession else { return }
        switch session.status {
        case .saved:
            reviewSession = nil
            errorMessage = nil
            noticeMessage = Self.savedNotice(for: session.review.change)
        case .cancelled:
            reviewSession = nil
        case .awaitingResponse, .reviewing, nil:
            // 応答待ち・確認中・状態不明は終了とみなさず、画面を維持する。
            break
        }
    }

    // 取り消す。許可待ちの依頼の文章は、操作した画面の入力欄（draft）に戻す。
    // 同意の取り消しのように、操作した画面がないときはnilを渡す（文章は戻さない）
    func cancel(restoringInto draft: AIWorkoutChatDraft? = nil) {
        do {
            try coordinator.cancelCurrent()
            // 記録の許可待ちだけがある場合は、取り消しで許可待ちも終わる（何も送らない）
            if isAwaitingRecentWorkoutsPermission && !coordinator.isAwaitingRecentWorkoutsPermission {
                isAwaitingRecentWorkoutsPermission = false
                restoreRecentWorkoutsRequestText(into: draft)
            }
            if isAwaitingGoalsPermission && !coordinator.isAwaitingGoalsPermission {
                isAwaitingGoalsPermission = false
                restoreGoalsRequestText(into: draft)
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

// 実際のAI（ChatGPT）を使う「チャットで記録」の会話。アプリ全体で1つだけ持ち、
// すべてのメインウィンドウとメニューバーのパネルが同じ会話を表示する。
// - 入力欄の文章は会話に含めず、画面ごとに持つ（AIWorkoutChatDraft）
// - ウィンドウやパネルを閉じても残り、アプリを終了すると消える（保存しない）
// - 同意を取り消したら、送信中の依頼や確認中の候補を取り消して会話を捨てる。どの画面も開いていなくても効くよう、
//   画面の onChange ではなく、同意の状態の変化をここで受け取る
// デモ（外部通信なし）はここでは持たない。デモはメインウィンドウごと・パネル用に別々に持つ
@Observable @MainActor final class SharedLiveWorkoutChat {
    struct Live {
        let model: String
        let presentation: AIWorkoutChatPresentation
        // 直近の通信の失敗の種類の表示に使う。単体テストではnil
        let transport: ChatGPTCredentialedResponsesTransport?
    }

    private(set) var live: Live?
    @ObservationIgnored private var consentObservation: AnyCancellable?

    /// - Parameter consentChanges: 送る内容への同意があるか。falseが届いたら会話を取り消して捨てる。
    ///   本番は ChatGPTConnectionSettingsModel の $hasDataSharingConsent、テストでは任意のpublisherを渡す
    init(consentChanges: AnyPublisher<Bool, Never>) {
        consentObservation = consentChanges.sink { [weak self] consented in
            guard !consented else { return }
            // 同意の状態はメインスレッド（設定画面の操作）で変わる
            MainActor.assumeIsolated { self?.discard() }
        }
    }

    /// 選んでいるモデルの会話。まだ作っていない、または別のモデルの会話しかないときはnil
    func presentation(forModel model: String) -> AIWorkoutChatPresentation? {
        guard let live, live.model == model else { return nil }
        return live.presentation
    }

    /// モデルが同じなら会話を保ち、変わったときだけ新しい会話にする（MainViewで持っていたときと同じ規則）。
    /// 古い会話は、送信中の依頼や確認中の候補を取り消してから捨てる。取り消さないと、どこかの画面に残った
    /// 古い確認画面から、もう表示していない会話の候補を承認できてしまうため（取り消しで確認画面も閉じる）
    func prepare(model: String, make: () -> Live) {
        guard live?.model != model else { return }
        live?.presentation.cancel()
        live = make()
    }

    /// 本番の会話を用意する。運動記録は起動時に決めたストアのmainContextを使い、承認したときだけそこへ保存する
    func prepare(service: ChatGPTSignInService, model: String, context: ModelContext,
                 bodyWeightStore: BodyWeightStoreStatus, goalStore: GoalStoreStatus) {
        prepare(model: model) {
            var weightContainer: ModelContainer?
            if case .available(let container) = bodyWeightStore { weightContainer = container }
            var goalContainer: ModelContainer?
            if case .available(let container) = goalStore { goalContainer = container }
            let made = ChatGPTWorkoutChatSession.make(service: service, model: model, context: context,
                                                      bodyWeightContainer: weightContainer, goalContainer: goalContainer)
            return Live(model: model, presentation: made.presentation, transport: made.transport)
        }
    }

    /// 送信中の依頼や確認中の候補を取り消して、会話を捨てる（何も保存しない）。
    /// 入力欄の文章は画面ごとの持ち物なので、ここでは消さない
    func discard() {
        live?.presentation.cancel()
        live = nil
    }
}

// メニューバーのパネルから、メインウィンドウの画面（「記録」のその日・「チャットで記録」）を開く仕組み。
// MainViewの選択中の画面と選んだ日はウィンドウごとの@Stateなので、依頼をここに置き、対象のウィンドウのMainViewが受け取る
@Observable @MainActor final class MainWindowNavigator {
    static let mainWindowID = "main"

    enum Destination: Equatable {
        // 「記録」画面で、その実施日（yyyy-MM-dd）を選ぶ
        case workoutDay(String)
        // 「チャットで記録」（同意の確認もここで行う）
        case chat
    }

    struct Request: Equatable {
        let id: UUID
        let destination: Destination
        // 前面に出したウィンドウの番号。nilなら、開いているメインウィンドウが無かったので、次に現れたウィンドウが受け取る
        let targetWindowNumber: Int?
    }

    private(set) var request: Request?
    @ObservationIgnored private var windows: [WeakWindow] = []

    private struct WeakWindow {
        weak var window: NSWindow?
    }

    /// メインウィンドウを覚える。閉じた・解放されたウィンドウは使うときに除く
    func register(_ window: NSWindow) {
        windows.removeAll { $0.window == nil || $0.window === window }
        windows.append(WeakWindow(window: window))
    }

    /// 依頼を作る。既に依頼があれば新しい依頼で置き換える（最後に押したものを開く）
    func makeRequest(_ destination: Destination, targetWindowNumber: Int?) -> Request {
        let request = Request(id: UUID(), destination: destination, targetWindowNumber: targetWindowNumber)
        self.request = request
        return request
    }

    /// 依頼を受け取る。対象のウィンドウ（対象が無いときはどのウィンドウでも）が最初に1回だけ受け取れる
    func consume(windowNumber: Int?) -> Destination? {
        guard let request else { return nil }
        if let target = request.targetWindowNumber, target != windowNumber { return nil }
        self.request = nil
        return request.destination
    }

    /// メインウィンドウを前面に出し（無ければ開き）、その画面を開く。新しいウィンドウは、開いているものが無いときだけ作る
    func open(_ destination: Destination, openWindow: OpenWindowAction) {
        unhideIfNeeded()
        NSApp.activate()
        if let window = frontmostMainWindow() {
            _ = makeRequest(destination, targetWindowNumber: window.windowNumber)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            _ = makeRequest(destination, targetWindowNumber: nil)
            openWindow(id: Self.mainWindowID)
        }
    }

    /// メインウィンドウを前面に出す（無ければ開く）。画面は切り替えない
    func bringToFront(openWindow: OpenWindowAction) {
        unhideIfNeeded()
        NSApp.activate()
        if let window = frontmostMainWindow() {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: Self.mainWindowID)
        }
    }

    // Meleteを隠している（Cmd+H）ときは、先に表示に戻す。隠しているウィンドウは isVisible が false になり、
    // 開いていないものとして新しいウィンドウを重ねて作ってしまうため
    private func unhideIfNeeded() {
        if NSApp.isHidden { NSApp.unhide(nil) }
    }

    // 開いている（しまっているもの・隠しているものを含む）メインウィンドウのうち、一番手前のもの。
    // 隠したウィンドウは表示に戻してもすぐには isVisible にならないことがあるので、隠しているかで判定する
    private func frontmostMainWindow() -> NSWindow? {
        windows.removeAll { $0.window == nil }
        let candidates = windows.compactMap(\.window).filter { Self.isOpen($0) }
        let ordered = NSApp.orderedWindows
        return candidates.min { lhs, rhs in
            (ordered.firstIndex(of: lhs) ?? .max) < (ordered.firstIndex(of: rhs) ?? .max)
        }
    }

    // 閉じていないウィンドウか。表示中・しまっている・アプリごと隠している、のどれかなら開いているとみなす
    private static func isOpen(_ window: NSWindow) -> Bool {
        window.isVisible || window.isMiniaturized || (NSApp.isHidden && window.windowNumber > 0)
    }
}

// このビューを置いたウィンドウ（NSWindow）を知らせる。メインウィンドウを覚えるために使う。
// ウィンドウに入った・別のウィンドウへ移ったときだけ知らせ、画面の更新のたびには知らせない
struct HostWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    final class WindowReportingView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // SwiftUIが画面を組み立てている途中に呼ばれることがあるので、状態を変える知らせは1回あとの処理に回す
            DispatchQueue.main.async { [weak self] in
                if let self, let window = self.window { self.onWindow?(window) }
            }
        }
    }

    func makeNSView(context: Context) -> WindowReportingView {
        let view = WindowReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {
        // 知らせる先（MainViewの状態を参照するクロージャ）だけを新しくする。ウィンドウは変わっていないので知らせない
        view.onWindow = onWindow
    }
}
