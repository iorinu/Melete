import SwiftUI

private enum CoachingStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

// ホームの「今日の声かけ」（FR-11・FR-12）。AIの文はすべて verbatim で表示する（Markdownやリンクとして解釈させない）
struct GoalCoachingCard: View {
    /// 使えないとき（未接続・未同意・検証用の起動）はnil
    let coaching: GoalCoachingModel?
    let unavailableReason: String
    /// 見通しの横に出す目標の名前（目標のIDから）
    let goalTitles: [UUID: String]
    let refresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("今日の声かけ", systemImage: "bubble.left.and.text.bubble.right").font(.headline)
                Spacer()
                if let coaching {
                    if coaching.isGenerating {
                        ProgressView().controlSize(.small)
                        Button("取消", systemImage: "stop.circle") { coaching.cancel() }
                            .accessibilityIdentifier("cancelCoachingButton")
                    } else {
                        Button(hasResult(coaching) ? "作り直す" : "声かけを作る", systemImage: "arrow.clockwise", action: refresh)
                            .accessibilityIdentifier("refreshCoachingButton")
                    }
                }
            }
            if let coaching {
                switch coaching.state {
                case .idle:
                    Text("目標の状況をAIが短く伝えます。目標と関係する記録をAIに送ります。")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case .noGoals:
                    Text("目標がないため、声かけは作りません（AIには送っていません）。")
                        .font(.subheadline).foregroundStyle(.secondary)
                case .generating:
                    Text("作成中…").font(.subheadline).foregroundStyle(.secondary)
                case let .failed(message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("coachingFailureMessage")
                case let .result(result, createdAt, reused):
                    resultView(result, createdAt: createdAt, reused: reused, outdated: coaching.isOutdated)
                }
            } else {
                Text(unavailableReason).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CoachingStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("goalCoachingCard")
    }

    private func hasResult(_ coaching: GoalCoachingModel) -> Bool {
        if case .result = coaching.state { return true }
        return false
    }

    @ViewBuilder private func resultView(_ result: GoalCoaching, createdAt: Date, reused: Bool, outdated: Bool) -> some View {
        Text(verbatim: result.message).fixedSize(horizontal: false, vertical: true)
        if !result.goals.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(result.goals, id: \.goalID) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(outlookLabel(item.outlook))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(outlookColor(item.outlook).opacity(0.15), in: Capsule())
                            Text(verbatim: goalTitles[item.goalID] ?? "削除された目標").font(.subheadline.weight(.semibold))
                        }
                        if let comment = item.comment {
                            Text(verbatim: comment).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        if outdated {
            Label("この声かけを作った後に、目標や記録が変わりました。「作り直す」で最新にできます。", systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("coachingOutdatedNotice")
        }
        Text("\(createdAt.formatted(date: .omitted, time: .shortened))に作成\(reused ? "（今日作ったものを表示）" : "")。見通しはAIの推定で、達成の判定は目標画面のとおりです。")
            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func outlookLabel(_ outlook: GoalCoaching.Outlook) -> String { outlook.title }

    private func outlookColor(_ outlook: GoalCoaching.Outlook) -> Color {
        switch outlook {
        case .onTrack: .green
        case .behind: .orange
        case .insufficientData, .notEvaluated: .secondary
        }
    }
}
