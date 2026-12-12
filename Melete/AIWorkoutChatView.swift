import AppKit
import SwiftData
import SwiftUI

private enum AIWorkoutChatStyle {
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
    let context: ModelContext
    var mode: Mode = .standard
    @State private var reviewPresentation: ReviewPresentation?
    @State private var canReopenReview = false
    // 入力欄にカーソルがあるか。音声入力ボタンで入力欄へカーソルを移すために使う
    @FocusState private var isInputFocused: Bool

    private var isDemo: Bool { mode != .standard }

    // 送信ボタンとEnterで同じ条件を使う（空欄・送信中・取消中・確認画面を開いている間は送らない）
    private var canSubmit: Bool {
        !presentation.isSending && !presentation.isCancelling && !presentation.hasOpenReview
            && !presentation.isAwaitingPermission
            && !presentation.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        Task { await presentation.submit() }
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
                                                   onCancel: { presentation.cancel() })
                                .id(review.id)
                        }
                        if let review = presentation.goalReview {
                            AIGoalReviewCard(review: review,
                                             onApprove: { presentation.approveGoalReview() },
                                             onCancel: { presentation.cancel() })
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
                if presentation.isAwaitingRecentWorkoutsPermission {
                    recentWorkoutsPermissionBanner
                }
                if presentation.isAwaitingGoalsPermission {
                    goalsPermissionBanner
                }
                if presentation.pendingQuestion != nil {
                    Text(L10n.string("chat.input.answerPrompt"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField(AIWorkoutChatText.inputPlaceholder(isDemo: isDemo), text: Binding(
                        get: { presentation.inputText },
                        set: { presentation.inputText = $0 }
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
                        Button(L10n.string("chat.cancelRequest"), systemImage: "stop.circle") { presentation.cancel() }
                            .buttonStyle(.bordered)
                            .disabled(presentation.isCancelling)
                            .accessibilityIdentifier("cancelChatRequestButton")
                    } else {
                        if presentation.pendingQuestion != nil {
                            Button(L10n.string("chat.discardConversation"), systemImage: "xmark.circle") { presentation.cancel() }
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

    // AIが直近の記録を求めたときの確認。「送る」を押したときだけ、記録を付けて同じ依頼を送り直す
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
                Button(L10n.string("chat.permission.decline")) { presentation.declineRecentWorkouts() }
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("declineRecentWorkoutsButton")
                Button(L10n.string("chat.recentWorkouts.permission.send")) { Task { await presentation.sendRecentWorkouts() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("sendRecentWorkoutsButton")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(AIWorkoutChatStyle.accent.opacity(0.08)))
        .accessibilityIdentifier("recentWorkoutsPermissionBanner")
    }

    // AIが目標の一覧を求めたときの確認。「目標を送る」を押したときだけ、目標の一覧を付けて同じ依頼を送り直す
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
                Button(L10n.string("chat.permission.decline")) { presentation.declineGoals() }
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("declineGoalsButton")
                Button(L10n.string("chat.goals.permission.send")) { Task { await presentation.sendGoals() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("sendGoalsButton")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(AIWorkoutChatStyle.accent.opacity(0.08)))
        .accessibilityIdentifier("goalsPermissionBanner")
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

// MARK: - デモ（合成AI・外部通信なし）

// デモで保存した件数だけを表示する。modelContainer環境はデモのcontainerに差し替えてあるので、
// このQueryが読むのはデモ用のmemory storeだけ
private struct AIWorkoutChatDemoSavedCount: View {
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

// AIが提案した体重の記録・修正・削除を、チャットの中で確認する。承認したときだけ保存・削除する
@MainActor private struct AIBodyWeightReviewCard: View {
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

// AIが提案した目標の作成・修正・削除を、チャットの中で確認する。承認したときだけ保存・削除する
@MainActor private struct AIGoalReviewCard: View {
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
