import AppKit
import SwiftUI

private enum MenuStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

// ホームの「おすすめメニュー」（FR-10）。ボタンを押したときだけ作り、表示するだけで記録は作らない。
// AIの文はすべて verbatim で表示する（Markdownやリンクとして解釈させない）
struct MenuRecommendationCard: View {
    /// 使えないとき（未接続・未同意・検証用の起動）はnil
    let recommender: MenuRecommendationModel?
    let unavailableReason: String
    let generate: () -> Void
    // 条件の入力欄にカーソルがあるか。音声入力ボタンで入力欄へカーソルを移すために使う
    @FocusState private var isConditionFocused: Bool

    // 入力欄へカーソルを移してから、メニューの「音声入力を開始」と同じ操作（startDictation:）を送る（チャットの音声入力と同じ）。
    // カーソルの移動が反映されてから送るため、1回あとの処理に回す
    private func startDictation() {
        isConditionFocused = true
        DispatchQueue.main.async {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L10n.string("menu.title"), systemImage: "sparkles").font(.headline)
            if let recommender {
                Text(verbatim: L10n.format("menu.description", AIWorkoutProposalLimits.recentWorkoutDays))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField(L10n.string("menu.condition.label"), text: Binding(get: { recommender.condition }, set: { recommender.condition = $0 }),
                              prompt: Text(verbatim: L10n.string("menu.condition.prompt")))
                        .textFieldStyle(.roundedBorder)
                        .disabled(recommender.isGenerating)
                        .onSubmit { if !recommender.isGenerating { generate() } }
                        .focused($isConditionFocused)
                        .accessibilityIdentifier("menuConditionField")
                    // macOS標準の音声入力を起動する。音声の処理はmacOSの設定に従い、アプリはマイクを直接使わない
                    Button {
                        startDictation()
                    } label: {
                        Label(L10n.string("common.dictation"), systemImage: "mic").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .help(L10n.string("common.dictation.help"))
                    .disabled(recommender.isGenerating)
                    .accessibilityIdentifier("menuDictationButton")
                    if recommender.isGenerating {
                        ProgressView().controlSize(.small)
                        Button(L10n.string("common.cancel"), systemImage: "stop.circle") { recommender.cancel() }
                            .accessibilityIdentifier("cancelMenuButton")
                    } else {
                        Button(hasResult(recommender) ? L10n.string("menu.button.recreate") : L10n.string("menu.button.create"),
                               systemImage: "sparkles", action: generate)
                            .buttonStyle(.borderedProminent)
                            .tint(MenuStyle.accent)
                            .accessibilityIdentifier("generateMenuButton")
                    }
                }
                switch recommender.state {
                case .idle, .generating:
                    EmptyView()
                case let .failed(message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("menuFailureMessage")
                case let .result(menu):
                    result(menu)
                }
            } else {
                Text(unavailableReason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MenuStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("menuRecommendationCard")
    }

    private func hasResult(_ recommender: MenuRecommendationModel) -> Bool {
        if case .result = recommender.state { return true }
        return false
    }

    @ViewBuilder private func result(_ menu: MenuRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: menu.title).font(.title3.weight(.semibold))
            if let summary = menu.summary {
                Text(verbatim: summary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(menu.items) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: item.name).fontWeight(.semibold)
                        if item.exerciseID == nil {
                            Text(L10n.string("menu.unregisteredExercise"))
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                    ForEach(Array(item.sets.enumerated()), id: \.offset) { index, set in
                        Text(verbatim: L10n.format("menu.setLine", index + 1, set)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let note = item.note {
                        Text(verbatim: note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !menu.missingInfo.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("menu.missingInfo")).font(.caption.weight(.semibold))
                    ForEach(Array(menu.missingInfo.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: L10n.format("common.bulletLine", line)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(.secondary)
            }
            Text(L10n.string("menu.disclaimer"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("menuRecommendationResult")
    }
}
