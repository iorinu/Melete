import Foundation
import SwiftUI

// 利用目的（FR-05）。ダイエット・筋力アップ・健康維持から複数選べ、未設定も許す。
// 設定（UserDefaults）に保存し、運動記録・体重・目標のデータには影響しない（変えても記録や目標は消えない）。
// 初めて起動したときに選ぶシートを出し、スキップもできる。後から設定の「利用目的」タブで変えられる

enum UserPurpose: String, CaseIterable, Identifiable {
    case diet
    case strength
    case health

    var id: String { rawValue }

    var title: String { L10n.string("purpose.\(rawValue)") }

    var symbol: String {
        switch self {
        case .diet: "flame"
        case .strength: "dumbbell"
        case .health: "heart"
        }
    }
}

@MainActor final class UserPurposeModel: ObservableObject {
    @Published private(set) var purposes: Set<UserPurpose>
    // 初回の案内（シート）を出すか。選んで保存しても、スキップしても、それ以後は出さない
    @Published private(set) var needsOnboarding: Bool

    private static let purposesKey = "MeleteUserPurposes"
    private static let onboardingDoneKey = "MeleteUserPurposeOnboardingDone"

    // nilなら保存しない（UIテスト用の起動・起動エラー）
    private let defaults: UserDefaults?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // 知らない値（将来の版で増えた目的など）は読み飛ばす
        let stored = defaults.stringArray(forKey: Self.purposesKey) ?? []
        purposes = Set(stored.compactMap(UserPurpose.init(rawValue:)))
        needsOnboarding = !defaults.bool(forKey: Self.onboardingDoneKey)
    }

    // 保存しない・案内も出さないモデル（UIテスト用の起動で、画面の操作を案内のシートで止めないため）
    init() {
        defaults = nil
        purposes = []
        needsOnboarding = false
    }

    static func makeProduction(isolatedStoreActive: Bool, startupFailed: Bool) -> UserPurposeModel {
        if isolatedStoreActive || startupFailed { return UserPurposeModel() }
        return UserPurposeModel(defaults: .standard)
    }

    func set(_ purpose: UserPurpose, selected: Bool) {
        var next = purposes
        if selected { next.insert(purpose) } else { next.remove(purpose) }
        save(next)
    }

    // 初回の案内で選んだ目的を保存し、案内を終える
    func completeOnboarding(with selected: Set<UserPurpose>) {
        save(selected)
        finishOnboarding()
    }

    // 初回の案内をスキップする（目的は未設定のまま）
    func skipOnboarding() {
        finishOnboarding()
    }

    /// 表示用の文（例: 「筋力アップ・健康維持」/「Build strength, Stay healthy」）。未設定ならnil
    var summary: String? {
        let ordered = UserPurpose.allCases.filter(purposes.contains)
        return ordered.isEmpty ? nil : ordered.map(\.title).joined(separator: L10n.string("purpose.separator"))
    }

    private func save(_ next: Set<UserPurpose>) {
        purposes = next
        // 並び順を固定して保存する（同じ選択なら同じ値になるように）
        defaults?.set(UserPurpose.allCases.filter(next.contains).map(\.rawValue), forKey: Self.purposesKey)
    }

    private func finishOnboarding() {
        needsOnboarding = false
        defaults?.set(true, forKey: Self.onboardingDoneKey)
    }
}

// 設定画面（⌘,）の「利用目的」タブ
struct UserPurposeSettingsView: View {
    @ObservedObject var model: UserPurposeModel

    var body: some View {
        Form {
            Section(L10n.string("purpose.settings.section")) {
                ForEach(UserPurpose.allCases) { purpose in
                    Toggle(isOn: Binding(
                        get: { model.purposes.contains(purpose) },
                        set: { model.set(purpose, selected: $0) }
                    )) {
                        Label(purpose.title, systemImage: purpose.symbol)
                    }
                    .accessibilityIdentifier("purposeToggle_\(purpose.rawValue)")
                }
            }
            Section {
                Text(L10n.string("purpose.settings.note"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

// 初めて起動したときに出す、利用目的を選ぶシート。スキップできる
struct UserPurposeOnboardingView: View {
    @ObservedObject var model: UserPurposeModel
    @State private var selected: Set<UserPurpose> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string("onboarding.welcome")).font(.system(.title, design: .rounded).weight(.bold))
                Text(L10n.string("onboarding.purpose.prompt"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(UserPurpose.allCases) { purpose in
                    Toggle(isOn: Binding(
                        get: { selected.contains(purpose) },
                        set: { isOn in if isOn { selected.insert(purpose) } else { selected.remove(purpose) } }
                    )) {
                        Label(purpose.title, systemImage: purpose.symbol)
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("onboardingPurpose_\(purpose.rawValue)")
                }
            }
            HStack {
                Spacer()
                Button(L10n.string("common.skip")) { model.skipOnboarding() }
                    .accessibilityIdentifier("skipPurposeOnboarding")
                Button(L10n.string("common.save")) { model.completeOnboarding(with: selected) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
                    .accessibilityIdentifier("savePurposeOnboarding")
            }
        }
        .padding(26)
        .frame(width: 420)
        // シートの外側のクリックやEscで閉じても、案内は終えずに次回も出す（選ぶかスキップしてもらう）
        .interactiveDismissDisabled()
    }
}
