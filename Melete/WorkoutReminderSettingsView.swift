import SwiftUI

// 設定画面（⌘,）の「通知」タブ。運動の通知（FR-13）のオンオフ・日数・時刻と、許可の状態・次の通知の予定を表示する
struct WorkoutReminderSettingsView: View {
    @ObservedObject var model: WorkoutReminderModel

    var body: some View {
        Form {
            Section("運動の通知") {
                Toggle("運動していない日が続いたら通知する", isOn: Binding(
                    get: { model.settings.isEnabled },
                    set: { enabled in Task { await model.setEnabled(enabled) } }
                ))
                .disabled(!model.isAvailable)
                .accessibilityIdentifier("workoutReminderToggle")
                Stepper(value: Binding(
                    get: { model.settings.daysAfterLastWorkout },
                    set: { days in Task { await model.setDays(days) } }
                ), in: WorkoutReminderSettings.allowedDays) {
                    LabeledContent("通知を始める日", value: "最後の運動から\(model.settings.daysAfterLastWorkout)日後")
                }
                .disabled(!model.isAvailable)
                .accessibilityIdentifier("workoutReminderDays")
                DatePicker("時刻", selection: Binding(
                    get: { timeDate },
                    set: { date in
                        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                        Task { await model.setTime(hour: components.hour ?? 20, minute: components.minute ?? 0) }
                    }
                ), displayedComponents: .hourAndMinute)
                .disabled(!model.isAvailable)
                .accessibilityIdentifier("workoutReminderTime")
                LabeledContent("macOSの許可") {
                    Text(permissionText).accessibilityIdentifier("workoutReminderPermission")
                }
                LabeledContent("次の通知") {
                    Text(nextText)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("workoutReminderNext")
                }
                if let message = model.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reason = model.disabledReason {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("通知について") {
                Text("最後の運動の日から設定した日数がたつと、次に運動を記録するまで毎日、設定した時刻に通知します。運動の記録がまだないときは通知しません。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("通知が始まる前から\(WorkoutReminderSchedule.maxOneShotDays)日以上Meleteを一度も開かないと、通知が止まります。Meleteを開くと予約し直します。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("通知には日数だけを表示し、種目名や記録の内容は表示しません。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .task { await model.refreshPermission() }
    }

    // DatePickerは日時を扱うので、今日の日付に設定の時刻を合わせた日時を渡す
    private var timeDate: Date {
        Calendar.current.date(bySettingHour: model.settings.hour, minute: model.settings.minute, second: 0, of: Date()) ?? Date()
    }

    private var permissionText: String {
        switch model.permission {
        case .allowed: "許可されています"
        case .denied: "許可されていません（システム設定の「通知」で変更できます）"
        case .notDetermined: "まだ確認していません（オンにしたときに確認します）"
        case .unknown: model.isAvailable ? "確認中…" : "使えません"
        }
    }

    private var nextText: String {
        guard model.isAvailable else { return "—" }
        guard model.settings.isEnabled else { return "オフ" }
        guard model.permission == .allowed else { return "許可されていないため通知しません" }
        guard model.lastWorkoutDay != nil else { return "運動の記録がまだないため通知しません" }
        guard let next = model.plan.nextFireDate else { return "予約していません" }
        let text = next.formatted(date: .long, time: .shortened)
        return model.plan.repeatsDaily ? "\(text)（以後、運動を記録するまで毎日）" : "\(text)から毎日（運動を記録するまで）"
    }
}
