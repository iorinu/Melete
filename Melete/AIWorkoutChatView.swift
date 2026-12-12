import AppKit
import Observation
import SwiftData
import SwiftUI

enum AIWorkoutChatStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

// チャット画面（入力欄・デモの案内・外部送信の許可）の表示文言。
// 文言だけを持ち、送る内容・許可・保存の処理は変えない。利用者やAIの会話の文は翻訳せずにそのまま差し込む
enum AIWorkoutChatText {
    // 送信中・取消中の表示
    static func status(isCancelling: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isCancelling ? "chat.status.cancelling" : "chat.status.sending")
    }

    static func emptyDescription(isDemo: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isDemo ? "chat.empty.description.demo" : "chat.empty.description")
    }

    static func inputPlaceholder(isDemo: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isDemo ? "chat.input.placeholder.demo" : "chat.input.placeholder")
    }

    // 入力欄の下の注意。デモは外部へ送らないことを、通常は送信先と承認までは保存しないことを示す
    static func footer(isDemo: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isDemo ? "chat.footer.demo" : "chat.footer")
    }

    // 日数は複数形（英語の day / days）を翻訳側で選ぶ
    static func recentWorkoutsToggle(days: Int = AIWorkoutProposalLimits.recentWorkoutDays, localizer: Localizer = L10n.current) -> String {
        localizer.format("chat.recentWorkouts.toggle", days)
    }

    static func recentWorkoutsToggleHelp(days: Int = AIWorkoutProposalLimits.recentWorkoutDays, localizer: Localizer = L10n.current) -> String {
        localizer.format("chat.recentWorkouts.toggle.help", days)
    }

    static func recentWorkoutsPermissionTitle(days: Int = AIWorkoutProposalLimits.recentWorkoutDays, localizer: Localizer = L10n.current) -> String {
        localizer.format("chat.recentWorkouts.permission.title", days)
    }

    static func recentWorkoutsPermissionBody(days: Int = AIWorkoutProposalLimits.recentWorkoutDays, localizer: Localizer = L10n.current) -> String {
        localizer.format("chat.recentWorkouts.permission.body", days)
    }

    static func demoSavedCount(_ count: Int, localizer: Localizer = L10n.current) -> String {
        localizer.format("chat.demo.savedCount", count)
    }

    enum Speaker {
        case user
        case assistant
        case demo
    }

    // 吹き出しの読み上げ。話し手と本文の順番は翻訳側で入れ替えられるよう、位置指定（%1$@ / %2$@）で差し込む
    static func messageAccessibilityLabel(speaker: Speaker, text: String, localizer: Localizer = L10n.current) -> String {
        let speakerName = switch speaker {
        case .user: localizer.string("chat.message.speaker.user")
        case .assistant: localizer.string("chat.message.speaker.ai")
        case .demo: localizer.string("chat.message.speaker.demo")
        }
        return localizer.format("chat.message.accessibility", speakerName, text)
    }
}

@MainActor struct AIWorkoutChatView: View {
    // 表示文言の切り替え。demo は外部通信なしの固定台本（AIWorkoutChatDemoSession）で使う
    enum Mode: Equatable {
        case standard
        // isV2Route: V2検証用の起動でも、デモはV1形式のメモリ上だけで動くことを示すため
        case demo(isV2Route: Bool)
    }

    private struct ReviewPresentation: Identifiable {
        let session: AIWorkoutProposalCoordinator.ReviewSession
        let context: ModelContext

        var id: UUID { session.id }
    }

    let presentation: AIWorkoutChatPresentation
    // この画面の入力欄の文章。会話（presentation）は共有しても、入力欄の文章は画面ごとに分ける
    let draft: AIWorkoutChatDraft
    let context: ModelContext
    var mode: Mode = .standard
    @State private var reviewPresentation: ReviewPresentation?
    @State private var canReopenReview = false
    // 入力欄にカーソルがあるか。音声入力ボタンで入力欄へカーソルを移すために使う
    @FocusState private var isInputFocused: Bool

    private var isDemo: Bool { mode != .standard }

    // 送信ボタンとEnterで同じ条件を使う（空欄・送信中・取消中・確認画面を開いている間は送らない）
    private var canSubmit: Bool {
        AIWorkoutChatSubmitRule.canSubmit(presentation: presentation, text: draft.text)
    }

    // 入力中のテキスト欄のカーソル位置に改行を入れる。AppKitの「改行を挿入する」操作をそのまま送る。
    // 日本語入力の変換中は何もせず、入力メソッドに任せる（変換中のテキストを壊さないため）
    private func insertLineBreak() -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return false }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    // 入力欄へカーソルを移してから、メニューの「音声入力を開始」と同じ操作（startDictation:）を入力欄へ送る。
    // カーソルの移動が反映されてから送るため、1回あとの処理に回す
    private func startDictation() {
        isInputFocused = true
        DispatchQueue.main.async {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }

    private func submitIfPossible() {
        guard canSubmit else { return }
        Task { await presentation.submit(from: draft) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if case let .demo(isV2Route) = mode {
                demoBanner(isV2Route: isV2Route)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if presentation.messages.isEmpty {
                            ContentUnavailableView {
                                Label(L10n.string("chat.empty.title"), systemImage: "bubble.left.and.bubble.right")
                            } description: {
                                Text(AIWorkoutChatText.emptyDescription(isDemo: isDemo))
                            }
                            .frame(maxWidth: .infinity, minHeight: 220)
                        }
                        ForEach(presentation.messages) { message in
                            messageBubble(message)
                                .id(message.id)
                        }
                        if presentation.isSending || presentation.isCancelling {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(AIWorkoutChatText.status(isCancelling: presentation.isCancelling))
                                    .foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            .id("sending-status")
                            .accessibilityIdentifier(presentation.isCancelling ? "chatCancellingStatus" : "chatSendingStatus")
                        }
                        if let review = presentation.bodyWeightReview {
                            AIBodyWeightReviewCard(review: review,
                                                   onApprove: { presentation.approveBodyWeightReview() },
                                                   onCancel: { presentation.cancel(restoringInto: draft) })
                                .id(review.id)
                        }
                        if let review = presentation.goalReview {
                            AIGoalReviewCard(review: review,
                                             onApprove: { presentation.approveGoalReview() },
                                             onCancel: { presentation.cancel(restoringInto: draft) })
                                .id(review.id)
                        }
                        if let notice = presentation.noticeMessage {
                            Label(notice, systemImage: "checkmark.circle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("chatNoticeMessage")
                        }
                        if let error = presentation.errorMessage {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("chatFailureMessage")
                        }
                        if canReopenReview, reviewPresentation == nil, presentation.reviewSession != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.string("chat.review.closed"))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Button(L10n.string("chat.review.reopen"), systemImage: "arrow.up.right.square") {
                                    canReopenReview = false
                                    presentReviewIfNeeded()
                                }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("reopenWorkoutReviewButton")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(24)
                }
                .onChange(of: presentation.messages) {
                    if let last = presentation.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 10) {
                AIChatPermissionBanners(presentation: presentation, draft: draft)
                if presentation.pendingQuestion != nil {
                    Text(L10n.string("chat.input.answerPrompt"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField(AIWorkoutChatText.inputPlaceholder(isDemo: isDemo), text: Binding(
                        get: { draft.text },
                        set: { draft.text = $0 }
                    ), axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.roundedBorder)
                        .disabled(presentation.isSending || presentation.isCancelling || presentation.hasOpenReview
                                  || presentation.isAwaitingPermission)
                        // Shift+Enterは改行にする（Enterだけなら下のonSubmitで送信）
                        .onKeyPress(.return, phases: .down) { press in
                            guard press.modifiers.contains(.shift) else { return .ignored }
                            return insertLineBreak() ? .handled : .ignored
                        }
                        // Enterで送信する。日本語入力の変換中のEnterは入力メソッドが確定に使うので、ここには届かない
                        .onSubmit { submitIfPossible() }
                        .focused($isInputFocused)
                        .accessibilityIdentifier("chatInput")
                    if presentation.isSending || presentation.isCancelling {
                        Button(L10n.string("chat.cancelRequest"), systemImage: "stop.circle") { presentation.cancel(restoringInto: draft) }
                            .buttonStyle(.bordered)
                            .disabled(presentation.isCancelling)
                            .accessibilityIdentifier("cancelChatRequestButton")
                    } else {
                        if presentation.pendingQuestion != nil {
                            Button(L10n.string("chat.discardConversation"), systemImage: "xmark.circle") { presentation.cancel(restoringInto: draft) }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("discardChatConversationButton")
                        }
                        // macOS標準の音声入力を起動する。音声の処理はmacOSの音声入力の設定に従い、アプリはマイクを直接使わない
                        Button {
                            startDictation()
                        } label: {
                            Label(L10n.string("common.dictation"), systemImage: "mic")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.bordered)
                        .help(L10n.string("common.dictation.help"))
                        .disabled(presentation.hasOpenReview)
                        .accessibilityIdentifier("startDictationButton")
                        Button {
                            submitIfPossible()
                        } label: {
                            Label(L10n.string("chat.send"), systemImage: "arrow.up.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("submitChatButton")
                    }
                }
                recentWorkoutsToggle
                Text(AIWorkoutChatText.footer(isDemo: isDemo))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(.regularMaterial)
        }
        // 通常画面のサイドバー横に収まる大きさ（MainViewの最小幅を広げない）
        .frame(minWidth: 560, minHeight: 360)
        .tint(AIWorkoutChatStyle.accent)
        .onAppear(perform: presentReviewIfNeeded)
        .onChange(of: presentation.reviewSession?.id) { presentReviewIfNeeded() }
        .sheet(item: $reviewPresentation, onDismiss: {
            presentation.refreshReviewState()
            reviewPresentation = nil
            // pending sessionが残ったときだけ手動で再オープンできるようにする。
            canReopenReview = presentation.reviewSession != nil
        }) { item in
            AIWorkoutProposalReviewForm(session: item.session, context: item.context, notice: isDemo
                ? L10n.string("chat.demo.reviewNotice")
                : nil)
        }
    }

    // 直近の記録を付けるかのスイッチ。デモは外部へ送らないので出さない
    @ViewBuilder private var recentWorkoutsToggle: some View {
        if !isDemo {
            Toggle(isOn: Binding(
                get: { presentation.includeRecentWorkouts },
                set: { presentation.includeRecentWorkouts = $0 }
            )) {
                Text(AIWorkoutChatText.recentWorkoutsToggle())
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(presentation.isSending || presentation.isCancelling || presentation.hasOpenReview
                      || presentation.isAwaitingPermission)
            .help(AIWorkoutChatText.recentWorkoutsToggleHelp())
            .accessibilityIdentifier("includeRecentWorkoutsToggle")
        }
    }

    private func demoBanner(isV2Route: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(L10n.string("chat.demo.banner.title"), systemImage: "theatermasks")
                .font(.subheadline.weight(.semibold))
            Text(L10n.string("chat.demo.banner.body"))
            if isV2Route {
                Text(L10n.string("chat.demo.banner.v2Note"))
            }
            AIWorkoutChatDemoSavedCount()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chatDemoBanner")
    }

    @ViewBuilder private func messageBubble(_ message: AIWorkoutChatPresentation.Message) -> some View {
        HStack {
            if message.role == .assistant { bubble(message, isUser: false); Spacer(minLength: 70) }
            else { Spacer(minLength: 70); bubble(message, isUser: true) }
        }
        .frame(maxWidth: .infinity)
    }

    private func bubble(_ message: AIWorkoutChatPresentation.Message, isUser: Bool) -> some View {
        Text(message.text)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .foregroundStyle(isUser ? .white : .primary)
            .background(isUser ? AIWorkoutChatStyle.accent : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: 520, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(AIWorkoutChatText.messageAccessibilityLabel(
                speaker: isUser ? .user : (isDemo ? .demo : .assistant), text: message.text))
    }

    private func presentReviewIfNeeded() {
        guard reviewPresentation == nil, let session = presentation.reviewSession else { return }
        reviewPresentation = ReviewPresentation(session: session, context: context)
    }
}

// 送信できるかの条件。メインウィンドウのチャットとメニューバーのパネルで同じ条件を使う。
// 会話（presentation）の状態は共有なので、どこか1か所で送信中・確認中・許可待ちなら、どの画面からも送れない
@MainActor enum AIWorkoutChatSubmitRule {
    static func canSubmit(presentation: AIWorkoutChatPresentation, text: String) -> Bool {
        !presentation.isSending && !presentation.isCancelling && !presentation.hasOpenReview
            && !presentation.isAwaitingPermission
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// AIがデータ（直近の記録・目標の一覧）を求めたときの確認。メインウィンドウのチャットとメニューバーのパネルで使う。
// 「送る」を押したときだけ、データを付けて同じ依頼を送り直す。送らない・失敗したときは、操作した画面の入力欄に依頼の文章を戻す
@MainActor struct AIChatPermissionBanners: View {
    let presentation: AIWorkoutChatPresentation
    let draft: AIWorkoutChatDraft

    var body: some View {
        if presentation.isAwaitingRecentWorkoutsPermission {
            recentWorkoutsPermissionBanner
        }
        if presentation.isAwaitingGoalsPermission {
            goalsPermissionBanner
        }
    }

    private var recentWorkoutsPermissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(AIWorkoutChatText.recentWorkoutsPermissionTitle(), systemImage: "questionmark.folder")
                .font(.subheadline.weight(.semibold))
            Text(AIWorkoutChatText.recentWorkoutsPermissionBody())
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.string("chat.permission.decline")) { presentation.declineRecentWorkouts(into: draft) }
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("declineRecentWorkoutsButton")
                Button(L10n.string("chat.recentWorkouts.permission.send")) { Task { await presentation.sendRecentWorkouts(from: draft) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("sendRecentWorkoutsButton")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(AIWorkoutChatStyle.accent.opacity(0.08)))
        .accessibilityIdentifier("recentWorkoutsPermissionBanner")
    }

    private var goalsPermissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.string("chat.goals.permission.title"), systemImage: "questionmark.folder")
                .font(.subheadline.weight(.semibold))
            Text(L10n.string("chat.goals.permission.body"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.string("chat.permission.decline")) { presentation.declineGoals(into: draft) }
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("declineGoalsButton")
                Button(L10n.string("chat.goals.permission.send")) { Task { await presentation.sendGoals(from: draft) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("sendGoalsButton")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(AIWorkoutChatStyle.accent.opacity(0.08)))
        .accessibilityIdentifier("goalsPermissionBanner")
    }
}

// MARK: - デモ（合成AI・外部通信なし）

// デモで保存した件数だけを表示する。modelContainer環境はデモのcontainerに差し替えてあるので、
// このQueryが読むのはデモ用のmemory storeだけ
struct AIWorkoutChatDemoSavedCount: View {
    @Query private var workouts: [Workout]

    var body: some View {
        Text(AIWorkoutChatText.demoSavedCount(workouts.count))
            .accessibilityIdentifier("chatDemoSavedCount")
    }
}

// 通常画面の「チャットで記録」から開くデモ一式。実際のAIには接続せず、固定の台本で応答する。
// - containerはこのfactoryが毎回新しく作るmemory-onlyのV1 storeだけで、外から渡す口はない
//   （通常ストア・V2検証用ストアのcontainer/contextを受け取らないので、そこへは保存できない）
// - 種目・項目も固定の合成データで、実データを読まない
// - 承認した記録はこのstoreにだけ保存され、通常の履歴には出ない。インスタンスが解放されれば消える
@MainActor final class AIWorkoutChatDemoSession {
    enum Preparation {
        case ready(AIWorkoutChatDemoSession)
        case failed(String)
    }

    static func exerciseName(localizer: Localizer = L10n.current) -> String { localizer.string("chat.demo.synthetic.exercise") }
    static func question(localizer: Localizer = L10n.current) -> String { localizer.string("chat.demo.script.question") }
    static let weightValue = "40"
    static let repsValue = "8"
    static let setCount = 2
    // 初期化に失敗したときの固定文。内部のエラー内容は表示しない
    static func unavailableMessage(localizer: Localizer = L10n.current) -> String { localizer.string("chat.demo.unavailable.message") }

    let container: ModelContainer
    let presentation: AIWorkoutChatPresentation
    let exerciseID: UUID
    let weightMetricID: UUID
    let repsMetricID: UUID
    let localizer: Localizer

    // 表示（modelContainer環境）と承認の両方で同じcontextを使うため、mainContextに揃える
    var context: ModelContext { container.mainContext }

    private init(container: ModelContainer, presentation: AIWorkoutChatPresentation, exerciseID: UUID, weightMetricID: UUID, repsMetricID: UUID, localizer: Localizer) {
        self.container = container
        self.presentation = presentation
        self.exerciseID = exerciseID
        self.weightMetricID = weightMetricID
        self.repsMetricID = repsMetricID
        self.localizer = localizer
    }

    static func make(calendar: Calendar = .current, localizer: Localizer = L10n.current) throws -> AIWorkoutChatDemoSession {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("MeleteChatDemo-\(UUID().uuidString)", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let weight = MetricDefinition(name: localizer.string("chat.demo.synthetic.weight"), unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: localizer.string("chat.demo.synthetic.reps"), unit: localizer.string("chat.demo.synthetic.repsUnit"), allowsDecimal: false, isRequired: true, sortOrder: 1)
        let exercise = Exercise(name: exerciseName(localizer: localizer), metrics: [weight, reps])
        context.insert(exercise)
        try context.save()

        let provider = AIWorkoutChatDemoProvider(exerciseID: exercise.id, weightMetricID: weight.id, repsMetricID: reps.id, question: question(localizer: localizer), weightUnit: weight.unit, repsUnit: reps.unit)
        let presentation = AIWorkoutChatPresentation(coordinator: AIWorkoutChatCoordinator(provider: provider), context: context, calendar: calendar)
        return AIWorkoutChatDemoSession(container: container, presentation: presentation, exerciseID: exercise.id, weightMetricID: weight.id, repsMetricID: reps.id, localizer: localizer)
    }

    // 失敗しても通常ストアへは切り替えず、固定のエラーにする（fail closed）
    // make はテストで失敗を模すためだけに差し替える（nilなら通常のfactory）。どちらもcontainerは受け取らない
    static func prepare(using make: (() throws -> AIWorkoutChatDemoSession)? = nil, localizer: Localizer = L10n.current) -> Preparation {
        do {
            if let make { return .ready(try make()) }
            return .ready(try Self.make(localizer: localizer))
        } catch {
            return .failed(unavailableMessage(localizer: localizer))
        }
    }
}

// デモ用の固定台本provider。通信は一切せず、入力文も読まない。
// 新しい会話（履歴なし）には質問を、回答（履歴あり）にはseedの種目IDと固定の合成値の候補を返す。
// 日付は依頼時に coordinator が決めた today をそのまま使う（未来日にならない）
@MainActor private final class AIWorkoutChatDemoProvider: AIWorkoutChatProvider {
    private let exerciseID: UUID
    private let weightMetricID: UUID
    private let repsMetricID: UUID
    private let question: String
    private let weightUnit: String
    private let repsUnit: String

    init(exerciseID: UUID, weightMetricID: UUID, repsMetricID: UUID, question: String, weightUnit: String, repsUnit: String) {
        self.exerciseID = exerciseID
        self.weightMetricID = weightMetricID
        self.repsMetricID = repsMetricID
        self.question = question
        self.weightUnit = weightUnit
        self.repsUnit = repsUnit
    }

    func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
        try Task.checkCancellation()
        let json: [String: Any]
        if request.history.isEmpty {
            json = ["kind": "askQuestion", "question": question]
        } else {
            let set: [String: Any] = ["values": [
                ["metricID": weightMetricID.uuidString, "value": AIWorkoutChatDemoSession.weightValue, "unit": weightUnit],
                ["metricID": repsMetricID.uuidString, "value": AIWorkoutChatDemoSession.repsValue, "unit": repsUnit],
            ]]
            json = [
                "kind": AIWorkoutProposal.createWorkoutKind,
                "day": request.today,
                "entries": [["exerciseID": exerciseID.uuidString, "sets": Array(repeating: set, count: AIWorkoutChatDemoSession.setCount)]],
            ]
        }
        return AIWorkoutChatResponse(json: try JSONSerialization.data(withJSONObject: json))
    }
}

// MARK: - 確認カードの表示文言

// 体重・目標の確認カードの表示文言。文言だけを持ち、承認・保存・削除の処理は変えない。
// 体重の値・単位、日付、目標の名前は翻訳せずにそのまま差し込む
enum AIChatReviewCardText {
    // 提案の種類（新しく作る・既存を修正する・削除する）
    enum Action: Equatable {
        case create
        case update
        case delete
    }

    static func bodyWeightTitle(_ action: Action, localizer: Localizer = L10n.current) -> String {
        switch action {
        case .create: localizer.string("aiReview.bodyWeight.title.create")
        case .update: localizer.string("aiReview.bodyWeight.title.update")
        case .delete: localizer.string("aiReview.bodyWeight.title.delete")
        }
    }

    static func goalTitle(_ action: Action, localizer: Localizer = L10n.current) -> String {
        switch action {
        case .create: localizer.string("aiReview.goal.title.create")
        case .update: localizer.string("aiReview.goal.title.update")
        case .delete: localizer.string("aiReview.goal.title.delete")
        }
    }

    // 承認ボタンは運動記録の確認画面と同じ文言を使う
    static func approveButton(isDeletion: Bool, localizer: Localizer = L10n.current) -> String {
        AIWorkoutProposalReviewText.approveButton(isDeletion: isDeletion, localizer: localizer)
    }

    static func cancelButton(localizer: Localizer = L10n.current) -> String {
        localizer.string("common.cancel")
    }

    static func before(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.before")
    }

    static func after(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.after")
    }

    // 体重の値と単位（kg）。値は現行の書式のまま、単位も翻訳しない
    static func bodyWeightValue(_ scaledValue: Int64) -> String {
        "\(BodyWeightInput.formatted(scaledValue))\(BodyWeightInput.unit)"
    }

    static func bodyWeightDayLabel(localizer: Localizer = L10n.current) -> String {
        localizer.string("weight.date")
    }

    static func bodyWeightValueLabel(localizer: Localizer = L10n.current) -> String {
        localizer.string("weight.field")
    }

    static func bodyWeightDeleteValueLabel(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.bodyWeight.deleteValue")
    }

    // 同じ日の体重を上書きするとき、変更前の値が残らないことの注意
    static func bodyWeightOverwriteNote(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.bodyWeight.overwriteNote")
    }

    static func irreversibleDeletion(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.deletion.irreversible")
    }

    // 目標の確認カードの補足。作成・修正・削除で、判定に使う記録や残るものを示す
    static func goalNote(_ action: Action, localizer: Localizer = L10n.current) -> String {
        switch action {
        case .create: localizer.string("goalForm.description")
        case .update: localizer.string("aiReview.goal.note.update")
        case .delete: localizer.string("aiReview.goal.note.delete")
        }
    }

    // start・deadline は表示用に整えた日付
    static func goalPeriod(start: String, deadline: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("goals.detail.period", start, deadline)
    }

    static func goalDeadline(_ deadline: String, localizer: Localizer = L10n.current) -> String {
        localizer.format("goals.detail.deadline", deadline)
    }

    static func goalNoDeadline(localizer: Localizer = L10n.current) -> String {
        localizer.string("aiReview.goal.noDeadline")
    }
}

// MARK: - 体重の確認カード

// AIが提案した体重の記録・修正・削除を、チャットの中で確認する。承認したときだけ保存・削除する。
// メインウィンドウのチャットとメニューバーのパネルの両方で使う
@MainActor struct AIBodyWeightReviewCard: View {
    let review: AIBodyWeightReview
    let onApprove: () -> Void
    let onCancel: () -> Void

    private func weight(_ scaledValue: Int64) -> String {
        AIChatReviewCardText.bodyWeightValue(scaledValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch review.change {
            case let .record(day, scaledValue, previous):
                Label(AIChatReviewCardText.bodyWeightTitle(previous == nil ? .create : .update), systemImage: "scalemass")
                    .font(.headline)
                LabeledContent(AIChatReviewCardText.bodyWeightDayLabel(), value: MainView.displayDay(day))
                if let previous {
                    LabeledContent(AIChatReviewCardText.before(), value: weight(previous.scaledValue))
                    LabeledContent(AIChatReviewCardText.after(), value: weight(scaledValue))
                    Text(AIChatReviewCardText.bodyWeightOverwriteNote())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent(AIChatReviewCardText.bodyWeightValueLabel(), value: weight(scaledValue))
                }
            case let .delete(target):
                Label(AIChatReviewCardText.bodyWeightTitle(.delete), systemImage: "trash")
                    .font(.headline)
                LabeledContent(AIChatReviewCardText.bodyWeightDayLabel(), value: MainView.displayDay(target.day))
                LabeledContent(AIChatReviewCardText.bodyWeightDeleteValueLabel(), value: weight(target.scaledValue))
                Text(AIChatReviewCardText.irreversibleDeletion())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(AIChatReviewCardText.cancelButton(), action: onCancel)
                    .disabled(review.state != .pending)
                    .accessibilityIdentifier("cancelBodyWeightReviewButton")
                Button(AIChatReviewCardText.approveButton(isDeletion: isDeletion), role: isDeletion ? .destructive : nil, action: onApprove)
                    .buttonStyle(.borderedProminent)
                    .disabled(review.state != .pending)
                    .accessibilityIdentifier("approveBodyWeightReviewButton")
            }
        }
        .padding(14)
        .frame(maxWidth: 520, alignment: .leading)
        .background(AIWorkoutChatStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("bodyWeightReviewCard")
    }

    private var isDeletion: Bool {
        if case .delete = review.change { return true }
        return false
    }
}

// MARK: - 目標の確認カード

// AIが提案した目標の作成・修正・削除を、チャットの中で確認する。承認したときだけ保存・削除する。
// メインウィンドウのチャットとメニューバーのパネルの両方で使う
@MainActor struct AIGoalReviewCard: View {
    let review: AIGoalReview
    let onApprove: () -> Void
    let onCancel: () -> Void

    // 目標の内容の行（名前と、期限・期間）
    @ViewBuilder private func goalLines(_ goal: GoalSnapshot) -> some View {
        Text(GoalText.title(goal)).fontWeight(.semibold)
        if goal.kind == .continuation, let start = goal.startDay, let deadline = goal.deadline {
            Text(AIChatReviewCardText.goalPeriod(start: MainView.displayDay(start), deadline: MainView.displayDay(deadline))).font(.subheadline).foregroundStyle(.secondary)
        } else if let deadline = goal.deadline {
            Text(AIChatReviewCardText.goalDeadline(MainView.displayDay(deadline))).font(.subheadline).foregroundStyle(.secondary)
        } else if goal.kind == .frequency {
            Text(AIChatReviewCardText.goalNoDeadline()).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch review.change {
            case .create:
                Label(AIChatReviewCardText.goalTitle(.create), systemImage: "target").font(.headline)
                if let preview = review.preview { goalLines(preview) }
                Text(AIChatReviewCardText.goalNote(.create)).font(.caption).foregroundStyle(.secondary)
            case let .update(original, _):
                Label(AIChatReviewCardText.goalTitle(.update), systemImage: "target").font(.headline)
                Text(AIChatReviewCardText.before()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                goalLines(original)
                Text(AIChatReviewCardText.after()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if let preview = review.preview { goalLines(preview) }
                Text(AIChatReviewCardText.goalNote(.update)).font(.caption).foregroundStyle(.secondary)
            case let .delete(target):
                Label(AIChatReviewCardText.goalTitle(.delete), systemImage: "trash").font(.headline)
                goalLines(target)
                Text(AIChatReviewCardText.goalNote(.delete)).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(AIChatReviewCardText.cancelButton(), action: onCancel)
                    .disabled(review.state != .pending)
                    .accessibilityIdentifier("cancelGoalReviewButton")
                Button(AIChatReviewCardText.approveButton(isDeletion: isDeletion), role: isDeletion ? .destructive : nil, action: onApprove)
                    .buttonStyle(.borderedProminent)
                    .disabled(review.state != .pending)
                    .accessibilityIdentifier("approveGoalReviewButton")
            }
        }
        .padding(14)
        .frame(maxWidth: 520, alignment: .leading)
        .background(AIWorkoutChatStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("goalReviewCard")
    }

    private var isDeletion: Bool {
        if case .delete = review.change { return true }
        return false
    }
}

// メニューバーのパネル：最近の運動記録と、音声クイック記録。
// 設計案 docs/menu-bar-voice-recording-design.md の1.1節（合意済み方針）に沿う。
// - 新しい保存の経路は作らない。候補の検証・保存は既存のAIチャットの仕組み（承認時の既存の保存境界）をそのまま使う
// - 音声入力はmacOSの音声入力（startDictation:）。アプリ自身はマイクの音声を受け取らない
// - 文字起こしは入力欄に入るだけで、送信は利用者が「送信」を押したときだけ

// MARK: - 最近の運動記録（読むだけ）

struct MenuBarRecentWorkoutSummary: Identifiable, Equatable {
    struct SetLine: Equatable {
        let exerciseName: String
        let setOrder: Int
        let valuesText: String
    }

    let id: UUID
    // 実施日（yyyy-MM-dd）。クリックでメインウィンドウの「記録」画面のこの日を開く
    let day: String
    let exerciseNames: [String]
    // 表示するセット（最大 setLimit）
    let sets: [SetLine]
    // 表示しないセット（4セット目以降）の数
    let hiddenSetCount: Int
}

enum MenuBarRecentWorkouts {
    // 期間で区切らず、最新の3件
    static let workoutLimit = 3
    // 1件（1回の運動記録）あたりに表示するセットの数
    static let setLimit = 3

    /// 表示する記録の読み方。並び（実施日の新しい順、同じ実施日は作成日時の新しい順）と件数（workoutLimit）は、
    /// ここだけで決める。パネルの @Query もテストも、この条件で読む
    static var descriptor: FetchDescriptor<Workout> {
        // dayは yyyy-MM-dd なので、文字列の順で日付の順になる
        var descriptor = FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.day, order: .reverse),
                                                           SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = workoutLimit
        return descriptor
    }

    /// descriptor で読んだ記録を、その並びのまま表示用にまとめる。
    /// セットは種目の並び順・セットの並び順で数え、setLimit を超えた分は件数だけにする
    static func summaries(from workouts: [Workout], localizer: Localizer = L10n.current) -> [MenuBarRecentWorkoutSummary] {
        workouts.map { summary(of: $0, localizer: localizer) }
    }

    static func summary(of workout: Workout, localizer: Localizer = L10n.current) -> MenuBarRecentWorkoutSummary {
        let records = workout.records.sorted { $0.sortOrder < $1.sortOrder }
        let allSets: [MenuBarRecentWorkoutSummary.SetLine] = records.flatMap { record in
            record.sets.sorted { $0.sortOrder < $1.sortOrder }.map { set in
                let values = set.values.sorted { lhs, rhs in
                    lhs.name != rhs.name ? lhs.name < rhs.name : lhs.metricID.uuidString < rhs.metricID.uuidString
                }
                return MenuBarRecentWorkoutSummary.SetLine(exerciseName: record.exerciseName, setOrder: set.sortOrder,
                                                           valuesText: values.map { valueText($0, localizer: localizer) }.joined(separator: "　·　"))
            }
        }
        // 同じ種目を2回記録した場合も、種目名は1回だけ出す（並びは最初に出てきた順）
        var exerciseNames: [String] = []
        for name in records.map(\.exerciseName) where !exerciseNames.contains(name) { exerciseNames.append(name) }
        return MenuBarRecentWorkoutSummary(id: workout.id, day: workout.day, exerciseNames: exerciseNames,
                                           sets: Array(allSets.prefix(setLimit)),
                                           hiddenSetCount: max(0, allSets.count - setLimit))
    }

    /// 保存時の名前・単位（MetricValueのスナップショット）で表示する。履歴画面と同じ書式・同じ「未入力」の訳を使う
    static func valueText(_ value: MetricValue, localizer: Localizer = L10n.current) -> String {
        WorkoutHistoryText.value(name: value.name, scaledValue: value.scaledValue, unit: value.unit, localizer: localizer)
    }
}

// メニューバーのパネルの表示文言。チャット画面と同じ意味の文言は、チャット画面のキー（AIWorkoutChatText など）を使う。
// 利用者やAIの会話の文、種目名・項目名は翻訳せずにそのまま差し込む
enum MenuBarQuickRecordText {
    // 最近の運動記録の1セット分の行（種目名・セット番号・値）
    static func setLine(_ line: MenuBarRecentWorkoutSummary.SetLine, localizer: Localizer = L10n.current) -> String {
        localizer.format("menuBar.recent.setLine", line.exerciseName, line.setOrder, line.valuesText)
    }

    // 種目名の並び。区切り（日本語の「、」・英語の「, 」）は表示言語に合わせる
    static func exerciseNames(_ names: [String], localizer: Localizer = L10n.current) -> String {
        names.joined(separator: localizer.string("menuBar.recent.exerciseSeparator"))
    }

    // 表示しないセットの数。英語の set / sets は翻訳側で選ぶ
    static func moreSets(_ count: Int, localizer: Localizer = L10n.current) -> String {
        localizer.format("menuBar.recent.moreSets", count)
    }

    // 会話の1行。話し手と本文の順番は翻訳側で入れ替えられるよう、位置指定で差し込む
    static func message(_ message: AIWorkoutChatPresentation.Message, isDemo: Bool, localizer: Localizer = L10n.current) -> String {
        let speakerKey = switch message.role {
        case .user: "menuBar.speaker.user"
        case .assistant: isDemo ? "menuBar.speaker.demo" : "menuBar.speaker.ai"
        }
        return localizer.format("menuBar.message", localizer.string(speakerKey), message.text)
    }

    // メインウィンドウで「直近N日の記録を送る」をオンにしているときの表示。日数の複数形は翻訳側で選ぶ
    static func includesRecentWorkouts(days: Int = AIWorkoutProposalLimits.recentWorkoutDays, localizer: Localizer = L10n.current) -> String {
        localizer.format("menuBar.includesRecentWorkouts", days)
    }

    static func footer(isDemo: Bool, localizer: Localizer = L10n.current) -> String {
        localizer.string(isDemo ? "menuBar.footer.demo" : "menuBar.footer")
    }
}

// MARK: - パネルの状態

enum MenuBarQuickRecordMode: Equatable {
    // 起動時にストアを開けなかった。記録も入力も出さない
    case startupFailed
    // V2検証用の起動（scratch検証ビルドをV2の隔離ストアで起動したときも）。パネルは使えない
    case v2Disabled
    // UIテスト用の隔離起動・scratch検証ビルド（V1）。外部通信なしのデモ（パネル専用、メインウィンドウのデモとは別）
    case isolatedDemo
    // 実際のAI。メインウィンドウと同じ1つの会話
    case live
    // 接続済み・モデル選択済みで、送る内容への同意だけが足りない。メインウィンドウの同意の画面へ案内する
    case needsConsent
    // 未接続・モデル未選択など。設定画面へ案内する（デモは出さない）
    case notConnected

    static func resolve(containerAvailable: Bool, storeMode: MainView.StoreMode, isolatedStoreActive: Bool,
                        hasChatConfiguration: Bool, needsDataSharingConsent: Bool) -> MenuBarQuickRecordMode {
        guard containerAvailable else { return .startupFailed }
        // V2検証用の扱いを隔離起動より優先する（scratch検証ビルドのV2も無効にする）
        if storeMode == .isolatedV2Experimental { return .v2Disabled }
        // 隔離起動では実際のAIへ送らない（AI接続もここでは無効になっている）
        if isolatedStoreActive { return .isolatedDemo }
        if hasChatConfiguration { return .live }
        if needsDataSharingConsent { return .needsConsent }
        return .notConnected
    }
}

// パネルを閉じても残すもの。パネルのビューは閉じるたびに作り直されることがあるため、アプリ全体で1つ持つ。
// どれもメモリにだけ持ち、ファイル・UserDefaultsには書かない
@Observable @MainActor final class MenuBarQuickRecordModel {
    // パネルの入力欄の文章（メインウィンドウの入力欄とは別）
    let draft = AIWorkoutChatDraft()
    // 隔離起動のパネル用のデモ。メインウィンドウのデモとは別の会話・別のデモ用メモリ
    private(set) var demo: AIWorkoutChatDemoSession.Preparation?

    func prepareDemoIfNeeded() {
        // 初めて使うときだけ作る。失敗したら固定エラーのままにし、通常ストアには切り替えない
        if demo == nil { demo = AIWorkoutChatDemoSession.prepare() }
    }
}

// MARK: - パネルの画面

@MainActor struct MenuBarQuickRecordPanel: View {
    let container: ModelContainer?
    let storeMode: MainView.StoreMode
    let isolatedStoreActive: Bool
    @ObservedObject var aiConnection: ChatGPTConnectionSettingsModel
    let liveChat: SharedLiveWorkoutChat
    let navigator: MainWindowNavigator
    let model: MenuBarQuickRecordModel
    let bodyWeightStore: BodyWeightStoreStatus
    let goalStore: GoalStoreStatus

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    // パネルの中身の高さ。画面に収まらないときだけスクロールさせるために測る
    @State private var contentHeight: CGFloat = 0

    // パネルの高さの上限。確認画面を出すと中身が画面より高くなり、承認ボタンが画面の外に出ることがあるため、
    // 画面の使える高さ（メニューバーとDockを除く）から少し余白を引いた高さまでにする
    private var maxPanelHeight: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 700) - 40
    }

    private var mode: MenuBarQuickRecordMode {
        MenuBarQuickRecordMode.resolve(containerAvailable: container != nil, storeMode: storeMode,
                                       isolatedStoreActive: isolatedStoreActive,
                                       hasChatConfiguration: aiConnection.chatConfiguration != nil,
                                       needsDataSharingConsent: aiConnection.needsDataSharingConsent)
    }

    var body: some View {
        ScrollView {
            panelContent
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        // 中身が収まるときは中身の高さ、収まらないときは上限の高さにしてスクロールする（測る前は高さを決めない）
        .frame(width: 440, height: contentHeight > 0 ? min(contentHeight, maxPanelHeight) : nil)
        .tint(AIWorkoutChatStyle.accent)
        // 接続の状態（ログイン済みか）を読み直す。メインウィンドウの「チャットで記録」を開いたときと同じ
        .onAppear { aiConnection.refresh() }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Melete").font(.headline)
                Spacer()
                if isolatedStoreActive {
                    Text(L10n.string("debug.isolatedStoreActive"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("melete-quick-record-isolated-store-active")
                }
            }
            switch mode {
            case .startupFailed:
                Label(L10n.string("menuBar.startupFailed"), systemImage: "externaldrive.badge.exclamationmark")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordStartupFailed")
            case .v2Disabled:
                Text(L10n.string("menuBar.v2Disabled"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("quickRecordV2Disabled")
            case .isolatedDemo, .live, .needsConsent, .notConnected:
                if let container {
                    MenuBarRecentWorkoutsSection { day in navigator.open(.workoutDay(day), openWindow: openWindow) }
                        .modelContainer(container)
                    Divider()
                    quickRecordSection(container: container)
                }
            }
            Divider()
            HStack {
                Button(L10n.string("menuBar.openMelete")) { navigator.bringToFront(openWindow: openWindow) }
                    .accessibilityIdentifier("quickRecordOpenMainWindow")
                Button(L10n.string("menuBar.settings")) { openAppSettings() }
                Spacer()
                Button(L10n.string("menuBar.quit")) { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
    }

    @ViewBuilder private func quickRecordSection(container: ModelContainer) -> some View {
        switch mode {
        case .live:
            if let configuration = aiConnection.chatConfiguration {
                Group {
                    if let presentation = liveChat.presentation(forModel: configuration.model) {
                        MenuBarQuickRecordChat(presentation: presentation, draft: model.draft, context: container.mainContext,
                                               isDemo: false)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                // メインウィンドウと同じ1つの会話を使う（まだ無ければここで作る。モデルが同じなら作り直さない）
                .onAppear { prepareLiveChat(container: container) }
                .onChange(of: configuration.model) { prepareLiveChat(container: container) }
            }
        case .isolatedDemo:
            switch model.demo {
            case let .ready(demo)?:
                // デモはデモ用のmemory storeだけを使う。最近の記録（隔離ストア）には反映されない
                MenuBarQuickRecordChat(presentation: demo.presentation, draft: model.draft, context: demo.context,
                                       isDemo: true)
                    .modelContainer(demo.container)
            case let .failed(message)?:
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordDemoUnavailable")
            case nil:
                ProgressView().frame(maxWidth: .infinity)
                    .onAppear { model.prepareDemoIfNeeded() }
            }
        case .needsConsent:
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.string("menuBar.quickRecord.title")).font(.headline)
                Text(L10n.string("menuBar.needsConsent.body"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.string("menuBar.needsConsent.button")) { navigator.open(.chat, openWindow: openWindow) }
                    .accessibilityIdentifier("quickRecordOpenConsent")
            }
            .accessibilityIdentifier("quickRecordNeedsConsent")
        case .notConnected:
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.string("menuBar.quickRecord.title")).font(.headline)
                Text(L10n.string("menuBar.notConnected.body"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.string("menuBar.notConnected.button")) { openAppSettings() }
                    .accessibilityIdentifier("quickRecordOpenSettings")
            }
            .accessibilityIdentifier("quickRecordNotConnected")
        case .startupFailed, .v2Disabled:
            EmptyView()
        }
    }

    private func prepareLiveChat(container: ModelContainer) {
        guard let configuration = aiConnection.chatConfiguration else { return }
        liveChat.prepare(service: configuration.service, model: configuration.model, context: container.mainContext,
                         bodyWeightStore: bodyWeightStore, goalStore: goalStore)
    }

    private func openAppSettings() {
        // メニューバーから開くときは、Meleteが前面に無いことがあるので先に前面に出す
        NSApp.activate()
        openSettings()
    }
}

// 最近の運動記録。起動時に決めたストア（通常・隔離）から読むだけで、編集・削除はしない
@MainActor private struct MenuBarRecentWorkoutsSection: View {
    let onOpenDay: (String) -> Void
    @Query private var workouts: [Workout]

    init(onOpenDay: @escaping (String) -> Void) {
        self.onOpenDay = onOpenDay
        _workouts = Query(MenuBarRecentWorkouts.descriptor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("menuBar.recent.title")).font(.headline)
            let summaries = MenuBarRecentWorkouts.summaries(from: workouts)
            if summaries.isEmpty {
                Text(L10n.string("home.empty.title"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("quickRecordNoWorkouts")
            }
            ForEach(summaries) { summary in
                Button { onOpenDay(summary.day) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MainView.displayDay(summary.day)).font(.subheadline.weight(.semibold))
                        Text(MenuBarQuickRecordText.exerciseNames(summary.exerciseNames)).font(.subheadline)
                        ForEach(Array(summary.sets.enumerated()), id: \.offset) { _, line in
                            Text(MenuBarQuickRecordText.setLine(line))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if summary.hiddenSetCount > 0 {
                            Text(MenuBarQuickRecordText.moreSets(summary.hiddenSetCount))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(AIWorkoutChatStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.string("menuBar.recent.openHelp"))
                .accessibilityIdentifier("quickRecordWorkout_\(summary.id.uuidString)")
            }
        }
    }
}

// パネルのクイック記録。会話（presentation）は実際のAIならメインウィンドウと共有、デモならパネル専用。
// 入力欄の文章（draft）はパネル専用
@MainActor private struct MenuBarQuickRecordChat: View {
    let presentation: AIWorkoutChatPresentation
    let draft: AIWorkoutChatDraft
    // 承認したときに保存するcontext。実際のAIなら起動時のストアのmainContext、デモならデモ用memory storeのcontext
    let context: ModelContext
    let isDemo: Bool
    @FocusState private var isInputFocused: Bool

    // パネルでは直近のやりとりだけを表示する（全体はメインウィンドウの「チャットで記録」で見られる）
    private static let visibleMessageCount = 4

    private var canSubmit: Bool {
        AIWorkoutChatSubmitRule.canSubmit(presentation: presentation, text: draft.text)
    }

    private var isInputLocked: Bool {
        presentation.isSending || presentation.isCancelling || presentation.hasOpenReview || presentation.isAwaitingPermission
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("menuBar.quickRecord.title")).font(.headline)
            if isDemo {
                VStack(alignment: .leading, spacing: 2) {
                    Label(L10n.string("chat.demo.banner.title"), systemImage: "theatermasks").fontWeight(.semibold)
                    Text(L10n.string("menuBar.demo.body"))
                    AIWorkoutChatDemoSavedCount()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("quickRecordDemoBanner")
            }
            ForEach(presentation.messages.suffix(Self.visibleMessageCount)) { message in
                Text(MenuBarQuickRecordText.message(message, isDemo: isDemo))
                    .font(.callout)
                    .foregroundStyle(message.role == .user ? .primary : .secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.isSending || presentation.isCancelling {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(AIWorkoutChatText.status(isCancelling: presentation.isCancelling))
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .accessibilityIdentifier(presentation.isCancelling ? "quickRecordCancellingStatus" : "quickRecordSendingStatus")
            }
            // 運動記録の候補。シートではなくパネルの中に置く（同じ候補をメインウィンドウにも同時に出してよい）
            if let session = presentation.reviewSession {
                AIWorkoutProposalReviewForm(session: session, context: context, notice: isDemo
                    ? L10n.string("menuBar.demo.reviewNotice")
                    : nil, onFinish: { presentation.refreshReviewState() })
                    .id(session.id)
                    .frame(height: 420)
            }
            if let review = presentation.bodyWeightReview {
                AIBodyWeightReviewCard(review: review,
                                       onApprove: { presentation.approveBodyWeightReview() },
                                       onCancel: { presentation.cancel(restoringInto: draft) })
            }
            if let review = presentation.goalReview {
                AIGoalReviewCard(review: review,
                                 onApprove: { presentation.approveGoalReview() },
                                 onCancel: { presentation.cancel(restoringInto: draft) })
            }
            if let notice = presentation.noticeMessage {
                Label(notice, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordNotice")
            }
            if let error = presentation.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordFailure")
            }
            AIChatPermissionBanners(presentation: presentation, draft: draft)
            if presentation.pendingQuestion != nil {
                Text(L10n.string("chat.input.answerPrompt"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            inputRow
            // メインウィンドウの「直近14日の記録を送る」は会話と一緒に共有される。パネルには切り替えを置かず、オンの間だけ知らせる
            if !isDemo && presentation.includeRecentWorkouts {
                Label(MenuBarQuickRecordText.includesRecentWorkouts(), systemImage: "paperclip")
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordIncludesRecentWorkouts")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("menuBar.checkNumbers"))
                Text(L10n.string("menuBar.dictationHint"))
                Text(MenuBarQuickRecordText.footer(isDemo: isDemo))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(AIWorkoutChatText.inputPlaceholder(isDemo: isDemo), text: Binding(
                get: { draft.text },
                set: { draft.text = $0 }
            ), axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .disabled(isInputLocked)
                // Shift+Enterは改行、Enterだけなら送信（メインウィンドウのチャットと同じ）
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    return insertLineBreak() ? .handled : .ignored
                }
                .onSubmit { submitIfPossible() }
                .focused($isInputFocused)
                .accessibilityIdentifier("quickRecordInput")
            if presentation.isSending || presentation.isCancelling {
                Button(L10n.string("chat.cancelRequest"), systemImage: "stop.circle") { presentation.cancel(restoringInto: draft) }
                    .disabled(presentation.isCancelling)
                    .accessibilityIdentifier("quickRecordCancelRequest")
            } else {
                if presentation.pendingQuestion != nil {
                    Button(L10n.string("chat.discardConversation"), systemImage: "xmark.circle") { presentation.cancel(restoringInto: draft) }
                        .labelStyle(.iconOnly)
                        .help(L10n.string("chat.discardConversation"))
                        .accessibilityIdentifier("quickRecordDiscardConversation")
                }
                // この画面の入力欄だけを空にする。何も送らない
                Button(L10n.string("menuBar.clear"), systemImage: "delete.left") { draft.text = "" }
                    .labelStyle(.iconOnly)
                    .help(L10n.string("menuBar.clear.help"))
                    .disabled(draft.text.isEmpty || isInputLocked)
                    .accessibilityIdentifier("quickRecordClearInput")
                // macOS標準の音声入力を起動する。音声の処理はmacOSの音声入力の設定に従い、アプリはマイクを直接使わない
                Button {
                    startDictation()
                } label: {
                    Label(L10n.string("common.dictation"), systemImage: "mic").labelStyle(.iconOnly)
                }
                .help(L10n.string("common.dictation.help"))
                .disabled(isInputLocked)
                .accessibilityIdentifier("quickRecordStartDictation")
                Button {
                    submitIfPossible()
                } label: {
                    Label(L10n.string("chat.send"), systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
                .accessibilityIdentifier("quickRecordSubmit")
            }
        }
    }

    private func submitIfPossible() {
        guard canSubmit else { return }
        Task { await presentation.submit(from: draft) }
    }

    // 入力欄へカーソルを移してから、メニューの「音声入力を開始」と同じ操作（startDictation:）を送る。
    // カーソルの移動が反映されてから送るため、1回あとの処理に回す（AIWorkoutChatViewと同じ）
    private func startDictation() {
        isInputFocused = true
        DispatchQueue.main.async {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }

    // 入力中のテキスト欄のカーソル位置に改行を入れる。日本語入力の変換中は何もしない（AIWorkoutChatViewと同じ）
    private func insertLineBreak() -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return false }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return true
    }
}

#if DEBUG
// UIテスト用の代わりのウィンドウ（メニューバーのパネルと同じ画面を普通のウィンドウで開く）。
// DEBUG構成の隔離起動で、起動引数に flag があるときだけ開き、中身もそのときだけ表示する
enum MenuBarQuickRecordProbe {
    static let windowID = "melete-quick-record-probe"
    static let flag = "--melete-quick-record-probe"

    static func isAllowed(isolatedStoreActive: Bool, arguments: [String]) -> Bool {
        isolatedStoreActive && arguments.contains(flag)
    }

    // 起動後に1回だけ開く（メインウィンドウを増やしても開き直さない）
    @MainActor static var didOpen = false
}

// メインウィンドウに置き、条件を満たすときだけ代わりのウィンドウを開く
struct MenuBarQuickRecordProbeOpener: View {
    let isAllowed: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                guard isAllowed, !MenuBarQuickRecordProbe.didOpen else { return }
                MenuBarQuickRecordProbe.didOpen = true
                openWindow(id: MenuBarQuickRecordProbe.windowID)
            }
    }
}
#endif
