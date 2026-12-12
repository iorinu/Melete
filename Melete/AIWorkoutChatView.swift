import AppKit
import Observation
import SwiftData
import SwiftUI

enum AIWorkoutChatStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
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
                                Label("運動をチャットで記録", systemImage: "bubble.left.and.bubble.right")
                            } description: {
                                Text(isDemo
                                     ? "依頼を入力すると、固定の台本で質問し、合成値の記録候補を確認画面に表示します。入力内容は読み取りません。"
                                     : "運動や体重の記録、目標の作成と、それらの修正・削除を入力すると、必要に応じて質問し、候補を確認画面に表示します。体重の記録はAIへ送りません。")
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
                                Text(presentation.isCancelling ? "取消中です。停止を確認しています…" : "送信中…")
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
                                Text("確認画面が閉じられました。記録候補の確認はまだ完了していません。")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Button("確認画面を開く", systemImage: "arrow.up.right.square") {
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
                    Text("質問への回答を入力")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField(isDemo ? "運動内容を入力…" : "運動・体重・目標の内容を入力…", text: Binding(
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
                        Button("取消", systemImage: "stop.circle") { presentation.cancel(restoringInto: draft) }
                            .buttonStyle(.bordered)
                            .disabled(presentation.isCancelling)
                            .accessibilityIdentifier("cancelChatRequestButton")
                    } else {
                        if presentation.pendingQuestion != nil {
                            Button("会話を破棄", systemImage: "xmark.circle") { presentation.cancel(restoringInto: draft) }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("discardChatConversationButton")
                        }
                        // macOS標準の音声入力を起動する。音声の処理はmacOSの音声入力の設定に従い、アプリはマイクを直接使わない
                        Button {
                            startDictation()
                        } label: {
                            Label("音声入力", systemImage: "mic")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.bordered)
                        .help("音声入力（macOS標準）")
                        .disabled(presentation.hasOpenReview)
                        .accessibilityIdentifier("startDictationButton")
                        Button {
                            submitIfPossible()
                        } label: {
                            Label("送信", systemImage: "arrow.up.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("submitChatButton")
                    }
                }
                recentWorkoutsToggle
                Text(isDemo
                     ? "デモのため外部へは送信しません。記録は確認画面で承認した場合にのみ、デモ用メモリへ保存されます。"
                     : "送信内容はAI接続先に送られます。記録は確認画面で承認した場合にのみ保存されます。")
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
                ? "デモ: 数値は固定の合成値で、チャットの入力内容は反映されていません。承認するとこのウィンドウ内のデモ用メモリにだけ保存し、通常の履歴には反映されません。ウィンドウを閉じると消えます。"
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
                Text("直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の記録を送る（記録の修正・削除を頼むとき）")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(presentation.isSending || presentation.isCancelling || presentation.hasOpenReview
                      || presentation.isAwaitingPermission)
            .help("オンにした送信にだけ、今日を含む直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の運動記録を付けます。送信するとオフに戻ります。")
            .accessibilityIdentifier("includeRecentWorkoutsToggle")
        }
    }

    private func demoBanner(isV2Route: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("デモ（合成AI・外部通信なし）", systemImage: "theatermasks")
                .font(.subheadline.weight(.semibold))
            Text("実際のAIには接続していません。固定の台本で応答し、入力内容は読み取りません。承認した記録はこのウィンドウ内のデモ用メモリにだけ保存され、通常の履歴には反映されず、ウィンドウを閉じると消えます。")
            if isV2Route {
                Text("V2検証用ストアとは別の、V1形式のデモ用メモリを使います。V2としては保存しません。")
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
            .accessibilityLabel("\(isUser ? "あなた" : (isDemo ? "デモの質問" : "AIの質問")): \(message.text)")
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
            Label("AIが直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の運動記録を求めています", systemImage: "questionmark.folder")
                .font(.subheadline.weight(.semibold))
            Text("記録の修正・削除のために、今日を含む直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の運動記録（日付・種目名・セットの値と単位・記録のID）を送ってよいか選んでください。送らない場合は何も送らず、何も保存しません。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("送らない") { presentation.declineRecentWorkouts(into: draft) }
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("declineRecentWorkoutsButton")
                Button("記録を送る") { Task { await presentation.sendRecentWorkouts(from: draft) } }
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
            Label("AIが目標の一覧を求めています", systemImage: "questionmark.folder")
                .font(.subheadline.weight(.semibold))
            Text("目標の修正・削除のために、目標の一覧（種類・種目名・項目・目標の値と単位・期限・週の日数・月数・ID）を送ってよいか選んでください。達成の状況と体重の記録は送りません。送らない場合は何も送らず、何も保存しません。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("送らない") { presentation.declineGoals(into: draft) }
                    .disabled(presentation.isSending)
                    .accessibilityIdentifier("declineGoalsButton")
                Button("目標を送る") { Task { await presentation.sendGoals(from: draft) } }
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
        Text("このデモで保存した記録: \(workouts.count)件（デモ用メモリ内のみ）")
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

    static let exerciseName = "デモ種目（合成）"
    static let question = "（デモ）何セット行いましたか？\nこれは固定の台本です。回答の内容は読み取らず、次に決まった合成値の記録候補を表示します。"
    static let weightValue = "40"
    static let repsValue = "8"
    static let setCount = 2
    // 初期化に失敗したときの固定文。内部のエラー内容は表示しない
    static let unavailableMessage = "デモを準備できませんでした。何も保存していません。通常の記録には影響ありません。"

    let container: ModelContainer
    let presentation: AIWorkoutChatPresentation
    let exerciseID: UUID
    let weightMetricID: UUID
    let repsMetricID: UUID

    // 表示（modelContainer環境）と承認の両方で同じcontextを使うため、mainContextに揃える
    var context: ModelContext { container.mainContext }

    private init(container: ModelContainer, presentation: AIWorkoutChatPresentation, exerciseID: UUID, weightMetricID: UUID, repsMetricID: UUID) {
        self.container = container
        self.presentation = presentation
        self.exerciseID = exerciseID
        self.weightMetricID = weightMetricID
        self.repsMetricID = repsMetricID
    }

    static func make(calendar: Calendar = .current) throws -> AIWorkoutChatDemoSession {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("MeleteChatDemo-\(UUID().uuidString)", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        let exercise = Exercise(name: exerciseName, metrics: [weight, reps])
        context.insert(exercise)
        try context.save()

        let provider = AIWorkoutChatDemoProvider(exerciseID: exercise.id, weightMetricID: weight.id, repsMetricID: reps.id)
        let presentation = AIWorkoutChatPresentation(coordinator: AIWorkoutChatCoordinator(provider: provider), context: context, calendar: calendar)
        return AIWorkoutChatDemoSession(container: container, presentation: presentation, exerciseID: exercise.id, weightMetricID: weight.id, repsMetricID: reps.id)
    }

    // 失敗しても通常ストアへは切り替えず、固定のエラーにする（fail closed）
    // make はテストで失敗を模すためだけに差し替える（nilなら通常のfactory）。どちらもcontainerは受け取らない
    static func prepare(using make: (() throws -> AIWorkoutChatDemoSession)? = nil) -> Preparation {
        do {
            if let make { return .ready(try make()) }
            return .ready(try Self.make())
        } catch {
            return .failed(unavailableMessage)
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

    init(exerciseID: UUID, weightMetricID: UUID, repsMetricID: UUID) {
        self.exerciseID = exerciseID
        self.weightMetricID = weightMetricID
        self.repsMetricID = repsMetricID
    }

    func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
        try Task.checkCancellation()
        let json: [String: Any]
        if request.history.isEmpty {
            json = ["kind": "askQuestion", "question": AIWorkoutChatDemoSession.question]
        } else {
            let set: [String: Any] = ["values": [
                ["metricID": weightMetricID.uuidString, "value": AIWorkoutChatDemoSession.weightValue, "unit": "kg"],
                ["metricID": repsMetricID.uuidString, "value": AIWorkoutChatDemoSession.repsValue, "unit": "回"],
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

// MARK: - 体重の確認カード

// AIが提案した体重の記録・修正・削除を、チャットの中で確認する。承認したときだけ保存・削除する。
// メインウィンドウのチャットとメニューバーのパネルの両方で使う
@MainActor struct AIBodyWeightReviewCard: View {
    let review: AIBodyWeightReview
    let onApprove: () -> Void
    let onCancel: () -> Void

    private func weight(_ scaledValue: Int64) -> String {
        "\(BodyWeightInput.formatted(scaledValue))\(BodyWeightInput.unit)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch review.change {
            case let .record(day, scaledValue, previous):
                Label(previous == nil ? "体重を記録" : "体重を修正", systemImage: "scalemass")
                    .font(.headline)
                LabeledContent("測定日", value: MainView.displayDay(day))
                if let previous {
                    LabeledContent("変更前", value: weight(previous.scaledValue))
                    LabeledContent("変更後", value: weight(scaledValue))
                    Text("体重は1日1件なので、承認すると変更前の値は残りません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("体重", value: weight(scaledValue))
                }
            case let .delete(target):
                Label("体重を削除", systemImage: "trash")
                    .font(.headline)
                LabeledContent("測定日", value: MainView.displayDay(target.day))
                LabeledContent("削除する値", value: weight(target.scaledValue))
                Text("削除した内容は元に戻せません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("キャンセル", action: onCancel)
                    .disabled(review.state != .pending)
                    .accessibilityIdentifier("cancelBodyWeightReviewButton")
                Button(isDeletion ? "承認して削除" : "承認して保存", role: isDeletion ? .destructive : nil, action: onApprove)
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
            Text("期間：\(MainView.displayDay(start))〜\(MainView.displayDay(deadline))").font(.subheadline).foregroundStyle(.secondary)
        } else if let deadline = goal.deadline {
            Text("期限：\(MainView.displayDay(deadline))").font(.subheadline).foregroundStyle(.secondary)
        } else if goal.kind == .frequency {
            Text("期限なし").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch review.change {
            case .create:
                Label("目標を作成", systemImage: "target").font(.headline)
                if let preview = review.preview { goalLines(preview) }
                Text("作成した後に入力した記録で、達成したかを判定します。").font(.caption).foregroundStyle(.secondary)
            case let .update(original, _):
                Label("目標を修正", systemImage: "target").font(.headline)
                Text("変更前").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                goalLines(original)
                Text("変更後").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if let preview = review.preview { goalLines(preview) }
                Text("判定に使う記録（目標を作った後に入力したもの）は変わりません。").font(.caption).foregroundStyle(.secondary)
            case let .delete(target):
                Label("目標を削除", systemImage: "trash").font(.headline)
                goalLines(target)
                Text("運動や体重の記録は削除されません。削除した目標は元に戻せません。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("キャンセル", action: onCancel)
                    .disabled(review.state != .pending)
                    .accessibilityIdentifier("cancelGoalReviewButton")
                Button(isDeletion ? "承認して削除" : "承認して保存", role: isDeletion ? .destructive : nil, action: onApprove)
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

    /// 実施日の新しい順、同じ実施日は作成日時の新しい順に並べ、先頭から workoutLimit 件を表示用にまとめる。
    /// セットは種目の並び順・セットの並び順で数え、setLimit を超えた分は件数だけにする
    static func summaries(from workouts: [Workout]) -> [MenuBarRecentWorkoutSummary] {
        let sorted = workouts.sorted { lhs, rhs in
            // dayは yyyy-MM-dd なので、文字列の比較で日付の順になる
            lhs.day != rhs.day ? lhs.day > rhs.day : lhs.createdAt > rhs.createdAt
        }
        return sorted.prefix(workoutLimit).map(summary)
    }

    static func summary(of workout: Workout) -> MenuBarRecentWorkoutSummary {
        let records = workout.records.sorted { $0.sortOrder < $1.sortOrder }
        let allSets: [MenuBarRecentWorkoutSummary.SetLine] = records.flatMap { record in
            record.sets.sorted { $0.sortOrder < $1.sortOrder }.map { set in
                let values = set.values.sorted { lhs, rhs in
                    lhs.name != rhs.name ? lhs.name < rhs.name : lhs.metricID.uuidString < rhs.metricID.uuidString
                }
                return MenuBarRecentWorkoutSummary.SetLine(exerciseName: record.exerciseName, setOrder: set.sortOrder,
                                                           valuesText: values.map(valueText).joined(separator: "　·　"))
            }
        }
        return MenuBarRecentWorkoutSummary(id: workout.id, day: workout.day, exerciseNames: records.map(\.exerciseName),
                                           sets: Array(allSets.prefix(setLimit)),
                                           hiddenSetCount: max(0, allSets.count - setLimit))
    }

    /// 保存時の名前・単位（MetricValueのスナップショット）で表示する。ホームと同じく、未入力は「未入力」
    static func valueText(_ value: MetricValue) -> String {
        guard let raw = value.scaledValue else { return "\(value.name): 未入力" }
        let number = Decimal(raw) / Decimal(1000)
        return "\(value.name): \(NSDecimalNumber(decimal: number).stringValue)\(value.unit)"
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
                    Text("隔離ストア使用中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("melete-quick-record-isolated-store-active")
                }
            }
            switch mode {
            case .startupFailed:
                Label("データを開けませんでした。データは初期化されていません。アプリを終了して再度起動してください。",
                      systemImage: "externaldrive.badge.exclamationmark")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordStartupFailed")
            case .v2Disabled:
                Text("V2検証用の起動では使えません。")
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
                Button("Meleteを開く") { navigator.bringToFront(openWindow: openWindow) }
                    .accessibilityIdentifier("quickRecordOpenMainWindow")
                Button("設定…") { openAppSettings() }
                Spacer()
                Button("Meleteを終了") { NSApp.terminate(nil) }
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
                Text("音声クイック記録").font(.headline)
                Text("Meleteを開いて、AIに送る内容を確認してください。同意するまでは何も送りません。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("送る内容を確認する") { navigator.open(.chat, openWindow: openWindow) }
                    .accessibilityIdentifier("quickRecordOpenConsent")
            }
            .accessibilityIdentifier("quickRecordNeedsConsent")
        case .notConnected:
            VStack(alignment: .leading, spacing: 8) {
                Text("音声クイック記録").font(.headline)
                Text("AIに接続すると使えます。設定の「AI接続」でChatGPTに接続し、モデルを選んでください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("設定を開く") { openAppSettings() }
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
        var descriptor = FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.day, order: .reverse),
                                                           SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = MenuBarRecentWorkouts.workoutLimit
        _workouts = Query(descriptor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最近の運動記録").font(.headline)
            let summaries = MenuBarRecentWorkouts.summaries(from: workouts)
            if summaries.isEmpty {
                Text("運動記録はまだありません")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("quickRecordNoWorkouts")
            }
            ForEach(summaries) { summary in
                Button { onOpenDay(summary.day) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MainView.displayDay(summary.day)).font(.subheadline.weight(.semibold))
                        Text(summary.exerciseNames.joined(separator: "、")).font(.subheadline)
                        ForEach(Array(summary.sets.enumerated()), id: \.offset) { _, line in
                            Text("\(line.exerciseName) セット\(line.setOrder)　\(line.valuesText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if summary.hiddenSetCount > 0 {
                            Text("ほか\(summary.hiddenSetCount)セット")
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
                .help("メインウィンドウの「記録」でこの日を開く")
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
            Text("音声クイック記録").font(.headline)
            if isDemo {
                VStack(alignment: .leading, spacing: 2) {
                    Label("デモ（合成AI・外部通信なし）", systemImage: "theatermasks").fontWeight(.semibold)
                    Text("固定の台本で応答し、入力内容は読み取りません。承認した記録はパネルのデモ用メモリにだけ保存され、最近の記録には反映されません。メインウィンドウのデモとは別です。")
                    AIWorkoutChatDemoSavedCount()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("quickRecordDemoBanner")
            }
            ForEach(presentation.messages.suffix(Self.visibleMessageCount)) { message in
                Text("\(message.role == .user ? "あなた" : (isDemo ? "デモ" : "AI")): \(message.text)")
                    .font(.callout)
                    .foregroundStyle(message.role == .user ? .primary : .secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.isSending || presentation.isCancelling {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(presentation.isCancelling ? "取消中です。停止を確認しています…" : "送信中…")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .accessibilityIdentifier(presentation.isCancelling ? "quickRecordCancellingStatus" : "quickRecordSendingStatus")
            }
            // 運動記録の候補。シートではなくパネルの中に置く（同じ候補をメインウィンドウにも同時に出してよい）
            if let session = presentation.reviewSession {
                AIWorkoutProposalReviewForm(session: session, context: context, notice: isDemo
                    ? "デモ: 数値は固定の合成値で、入力内容は反映されていません。承認するとパネルのデモ用メモリにだけ保存します。"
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
                Text("質問への回答を入力")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            inputRow
            // メインウィンドウの「直近14日の記録を送る」は会話と一緒に共有される。パネルには切り替えを置かず、オンの間だけ知らせる
            if !isDemo && presentation.includeRecentWorkouts {
                Label("次の送信に直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の運動記録を付けます（メインウィンドウで設定）",
                      systemImage: "paperclip")
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickRecordIncludesRecentWorkouts")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("送る前に数字と単位を確かめてください。")
                Text("音声入力を使うには、システム設定の「キーボード」→「音声入力」をオンにしてください。")
                Text(isDemo
                     ? "デモのため外部へは送信しません。"
                     : "「送信」を押したときだけ、入力欄の文章などをAI接続先に送ります。記録は確認して承認したときだけ保存します。")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(isDemo ? "運動内容を入力…" : "運動・体重・目標の内容を入力…", text: Binding(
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
                Button("取消", systemImage: "stop.circle") { presentation.cancel(restoringInto: draft) }
                    .disabled(presentation.isCancelling)
                    .accessibilityIdentifier("quickRecordCancelRequest")
            } else {
                if presentation.pendingQuestion != nil {
                    Button("会話を破棄", systemImage: "xmark.circle") { presentation.cancel(restoringInto: draft) }
                        .labelStyle(.iconOnly)
                        .help("会話を破棄")
                        .accessibilityIdentifier("quickRecordDiscardConversation")
                }
                // この画面の入力欄だけを空にする。何も送らない
                Button("消去", systemImage: "delete.left") { draft.text = "" }
                    .labelStyle(.iconOnly)
                    .help("入力欄を消去")
                    .disabled(draft.text.isEmpty || isInputLocked)
                    .accessibilityIdentifier("quickRecordClearInput")
                // macOS標準の音声入力を起動する。音声の処理はmacOSの音声入力の設定に従い、アプリはマイクを直接使わない
                Button {
                    startDictation()
                } label: {
                    Label("音声入力", systemImage: "mic").labelStyle(.iconOnly)
                }
                .help("音声入力（macOS標準）")
                .disabled(isInputLocked)
                .accessibilityIdentifier("quickRecordStartDictation")
                Button {
                    submitIfPossible()
                } label: {
                    Label("送信", systemImage: "arrow.up.circle.fill")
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
