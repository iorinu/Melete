import Charts
import SwiftData
import SwiftUI

private enum BodyWeightStyle {
    static let accent = Color(red: 0.76, green: 0.31, blue: 0.16)
}

// 体重画面（FR-04）。推移のグラフと記録の一覧を表示し、追加・編集・削除する。
// modelContainer環境には体重のストア（運動記録とは別のファイル）を渡して使う
struct BodyWeightView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BodyWeight.day, order: .reverse) private var entries: [BodyWeight]
    @State private var formRequest: BodyWeightFormRequest?
    @State private var pendingDeletion: BodyWeightSnapshot?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.string("weight.title")).font(.system(size: 32, weight: .bold, design: .rounded))
                    Text(L10n.string("weight.description"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { formRequest = BodyWeightFormRequest(original: nil) } label: {
                    Label(L10n.string("weight.add"), systemImage: "plus").fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(BodyWeightStyle.accent)
                .accessibilityIdentifier("addBodyWeightButton")
            }

            if entries.isEmpty {
                ContentUnavailableView {
                    Label(L10n.string("weight.empty"), systemImage: "scalemass")
                } description: {
                    Text(L10n.string("weight.emptyHint"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chart
                List(entries) { entry in
                    HStack(spacing: 14) {
                        Text(MainView.displayDay(entry.day))
                            .font(.headline)
                            .frame(minWidth: 160, alignment: .leading)
                        Text("\(BodyWeightInput.formatted(entry.scaledValue))\(entry.unit)")
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                        Spacer()
                        Button(L10n.string("weight.edit"), systemImage: "pencil") {
                            formRequest = BodyWeightFormRequest(original: entry.snapshot)
                        }
                        .accessibilityIdentifier("editBodyWeight_\(entry.id.uuidString)")
                        Button(role: .destructive) {
                            pendingDeletion = entry.snapshot
                        } label: {
                            Label(L10n.string("weight.delete"), systemImage: "trash")
                        }
                        .labelStyle(.iconOnly)
                        .help(L10n.string("weight.deleteHelp"))
                        .accessibilityLabel("\(MainView.displayDay(entry.day))の体重を削除")
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $formRequest) { request in
            BodyWeightForm(original: request.original) { day, scaledValue, overwriting in
                save(day: day, scaledValue: scaledValue, original: request.original, overwriting: overwriting)
            }
        }
        .alert(L10n.string("common.error.title"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(L10n.string("common.ok"), role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog(L10n.string("weight.delete.confirmTitle"), isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible) {
            Button(L10n.string("common.delete.confirm"), role: .destructive) { confirmDeletion() }
                .accessibilityIdentifier("confirmDeleteBodyWeight")
            Button(L10n.string("common.cancel"), role: .cancel) { pendingDeletion = nil }
        } message: {
            if let target = pendingDeletion {
                Text("\(MainView.displayDay(target.day))の\(BodyWeightInput.formatted(target.scaledValue))\(BodyWeightInput.unit)を削除します。削除した内容は元に戻せません。")
            }
        }
    }

    // 推移のグラフ。横軸は測定日、縦軸は体重（0から始めず、記録の範囲に合わせる）
    private var chart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("weight.chart.trend")).font(.headline)
            Chart(entries.reversed()) { entry in
                if let date = WorkoutAnalysis.chartDate(for: entry.day) {
                    let value = NSDecimalNumber(decimal: Decimal(entry.scaledValue) / Decimal(1000)).doubleValue
                    LineMark(x: .value("測定日", date, unit: .day), y: .value("体重（kg）", value))
                        .foregroundStyle(BodyWeightStyle.accent.opacity(0.6))
                    PointMark(x: .value("測定日", date, unit: .day), y: .value("体重（kg）", value))
                        .foregroundStyle(BodyWeightStyle.accent)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxisLabel("体重（kg）")
            .frame(height: 200)
            .accessibilityIdentifier("bodyWeightChart")
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func save(day: Date, scaledValue: Int64, original: BodyWeightSnapshot?, overwriting: BodyWeightSnapshot?) -> BodyWeightSaveOutcome {
        do {
            try BodyWeightWriting.save(day: day, scaledValue: scaledValue, editing: original, overwriting: overwriting, in: context)
            return .saved
        } catch BodyWeightWritingError.alreadyRecorded(let existing) {
            return .needsOverwrite(existing)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func confirmDeletion() {
        guard let target = pendingDeletion else { return }
        pendingDeletion = nil
        do {
            try BodyWeightWriting.delete(target, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// ホームに出す最新の体重。modelContainer環境には体重のストアを渡して使う
struct BodyWeightLatestSummary: View {
    @Query(sort: \BodyWeight.day, order: .reverse) private var entries: [BodyWeight]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "scalemass").foregroundStyle(BodyWeightStyle.accent)
            if let latest = entries.first {
                Text(L10n.string("weight.latest"))
                    .foregroundStyle(.secondary)
                Text("\(BodyWeightInput.formatted(latest.scaledValue))\(latest.unit)")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .accessibilityIdentifier("latestBodyWeight")
                Text(MainView.displayDay(latest.day))
                    .foregroundStyle(.secondary)
            } else {
                Text("体重の記録はまだありません。")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BodyWeightStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct BodyWeightFormRequest: Identifiable {
    let id = UUID()
    /// 編集する記録。新しく記録するときはnil
    let original: BodyWeightSnapshot?
}

enum BodyWeightSaveOutcome {
    case saved
    /// 同じ日に記録があるので、上書きしてよいか確認する
    case needsOverwrite(BodyWeightSnapshot)
    case failed(String)
}

struct BodyWeightForm: View {
    @Environment(\.dismiss) private var dismiss
    let original: BodyWeightSnapshot?
    var onSave: (Date, Int64, BodyWeightSnapshot?) -> BodyWeightSaveOutcome
    @State private var day: Date
    @State private var text: String
    @State private var validationError: String?
    // 上書きの確認中の、同じ日の既存の記録
    @State private var pendingOverwrite: BodyWeightSnapshot?

    init(original: BodyWeightSnapshot?, onSave: @escaping (Date, Int64, BodyWeightSnapshot?) -> BodyWeightSaveOutcome) {
        self.original = original
        self.onSave = onSave
        let calendar = Calendar.current
        let initialDay = original.flatMap { WorkoutValueEditing.date(from: $0.day, calendar: calendar) } ?? .now
        _day = State(initialValue: calendar.startOfDay(for: initialDay))
        _text = State(initialValue: original.map { BodyWeightInput.formatted($0.scaledValue) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(original == nil ? L10n.string("weight.form.create") : L10n.string("weight.form.edit")).font(.system(.title, design: .rounded).weight(.bold))
                Text(L10n.string("weight.form.description")).font(.subheadline).foregroundStyle(.secondary)
            }
            Form {
                DatePicker(L10n.string("weight.date"), selection: $day, in: ...Date.now, displayedComponents: .date)
                    .accessibilityIdentifier("bodyWeightDayPicker")
                HStack {
                    TextField(L10n.string("weight.field"), text: $text, prompt: Text(L10n.string("weight.placeholder")) )
                        .accessibilityIdentifier("bodyWeightField")
                    Text(BodyWeightInput.unit).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let validationError { Text(validationError).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                Button("保存") { save(overwriting: nil) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("saveBodyWeightButton")
            }
        }
        .padding(26)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 300)
        .tint(BodyWeightStyle.accent)
        // 親画面のダイアログはシートの裏に隠れることがあるので、上書きの確認はフォームの中で出す
        .confirmationDialog(L10n.string("weight.overwrite.title"), isPresented: Binding(get: { pendingOverwrite != nil }, set: { if !$0 { pendingOverwrite = nil } }), titleVisibility: .visible) {
            Button(L10n.string("weight.overwrite"), role: .destructive) {
                let existing = pendingOverwrite
                pendingOverwrite = nil
                save(overwriting: existing)
            }
            .accessibilityIdentifier("confirmOverwriteBodyWeight")
            Button(L10n.string("common.cancel"), role: .cancel) { pendingOverwrite = nil }
        } message: {
            if let existing = pendingOverwrite {
                Text("\(MainView.displayDay(existing.day))には\(BodyWeightInput.formatted(existing.scaledValue))\(BodyWeightInput.unit)の記録があります。体重は1日1件なので、上書きすると元の値は残りません。")
            }
        }
    }

    private func save(overwriting: BodyWeightSnapshot?) {
        guard let scaled = BodyWeightInput.parse(text) else {
            validationError = BodyWeightWritingError.invalidValue.errorDescription
            return
        }
        switch onSave(day, scaled, overwriting) {
        case .saved:
            dismiss()
        case .needsOverwrite(let existing):
            validationError = nil
            pendingOverwrite = existing
        case .failed(let message):
            validationError = message
        }
    }
}
