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
                Label(L10n.string("coaching.title"), systemImage: "bubble.left.and.text.bubble.right").font(.headline)
                Spacer()
                if let coaching {
                    if coaching.isGenerating {
                        ProgressView().controlSize(.small)
                        Button(L10n.string("common.cancel"), systemImage: "stop.circle") { coaching.cancel() }
                            .accessibilityIdentifier("cancelCoachingButton")
                    } else {
                        Button(hasResult(coaching) ? L10n.string("coaching.button.recreate") : L10n.string("coaching.button.create"),
                               systemImage: "arrow.clockwise", action: refresh)
                            .accessibilityIdentifier("refreshCoachingButton")
                    }
                }
            }
            if let coaching {
                switch coaching.state {
                case .idle:
                    Text(L10n.string("coaching.idle"))
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case .noGoals:
                    Text(L10n.string("coaching.noGoals"))
                        .font(.subheadline).foregroundStyle(.secondary)
                case .generating:
                    Text(L10n.string("coaching.generating")).font(.subheadline).foregroundStyle(.secondary)
                case let .failed(message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("coachingFailureMessage")
                case let .result(result, createdAt, reused):
                    resultView(result, createdAt: createdAt, reused: reused, outdated: coaching.isOutdated,
                               languageNotice: coaching.resultLanguageNotice)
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

    @ViewBuilder private func resultView(_ result: GoalCoaching, createdAt: Date, reused: Bool, outdated: Bool,
                                         languageNotice: GoalCoachingCacheLanguage?) -> some View {
        // 今の表示言語以外で作られた結果は、本文より先に、そのことを示す（最新の結果に見せない）
        if let languageNotice {
            Label(Self.languageNoticeText(languageNotice), systemImage: "character.bubble")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("coachingLanguageNotice")
        }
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
                            Text(verbatim: goalTitles[item.goalID] ?? L10n.string("coaching.deletedGoal")).font(.subheadline.weight(.semibold))
                        }
                        if let comment = item.comment {
                            Text(verbatim: comment).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        if outdated {
            Label(L10n.string("coaching.outdated"), systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("coachingOutdatedNotice")
        }
        Text(verbatim: Self.footnote(createdAt: createdAt, reused: reused))
            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// 作成時刻と見通しの注意。時刻は表示言語＋macOSの地域設定で書式化する
    static func footnote(createdAt: Date, reused: Bool, localizer: Localizer = L10n.current) -> String {
        let time = createdAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(localizer.dateLocale()))
        return localizer.format(reused ? "coaching.footnote.reused" : "coaching.footnote.created", time)
    }

    /// 切替前の言語・言語が不明な旧形式の結果である旨。旧形式では特定の言語名を出さない
    static func languageNoticeText(_ notice: GoalCoachingCacheLanguage, localizer: Localizer = L10n.current) -> String {
        switch notice {
        case let .known(language):
            localizer.format("coaching.language.previous", localizer.string("language.name.\(language.rawValue)"))
        case .unknown:
            localizer.string("coaching.language.unknown")
        }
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
