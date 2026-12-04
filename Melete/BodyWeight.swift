import Foundation
import SwiftData

// 体重（FR-04）。運動記録とは別のストアファイル（MeleteBodyWeight.store）に保存する。
// 運動記録のストア（V1スキーマ）には型を足さないので、既存データの移行は起きない。
// 1日1件で、単位はkgだけ。値は運動記録と同じく1000倍した整数で持つ（小数の誤差を避けるため）

@Model final class BodyWeight {
    var id: UUID
    /// 測定日（yyyy-MM-dd、利用者のローカル日付）
    var day: String
    /// 体重を1000倍した整数（70.25kgなら70250）
    var scaledValue: Int64
    /// 単位。今はkgだけだが、将来の変更に備えて記録ごとに持つ
    var unit: String
    var createdAt: Date
    var updatedAt: Date

    init(day: String, scaledValue: Int64) {
        id = UUID()
        self.day = day
        self.scaledValue = scaledValue
        unit = BodyWeightInput.unit
        createdAt = .now
        updatedAt = .now
    }

    var snapshot: BodyWeightSnapshot {
        BodyWeightSnapshot(id: id, day: day, scaledValue: scaledValue)
    }
}

enum BodyWeightSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [BodyWeight.self] }
}

/// 画面で確認した時点の体重記録。保存・削除の直前に最新データと照合し、
/// 確認後に別の画面や別のMeleteで変わっていたら上書きしない
struct BodyWeightSnapshot: Equatable, Identifiable {
    let id: UUID
    let day: String
    let scaledValue: Int64
}

enum BodyWeightInput {
    static let unit = "kg"
    /// 受け付ける範囲（1000倍した値）。0より大きく1000kg未満
    static let allowedScaledRange: ClosedRange<Int64> = 10...999_990

    /// 入力欄の文字列を1000倍した整数にする。0より大きく1000未満、小数第2位までだけ受け付ける
    static func parse(_ text: String) -> Int64? {
        // 小数第3位までの読み取りは運動記録と共通の処理を使い、ここで第2位までに絞る
        guard let scaled = MetricInput.parse(text, allowsDecimal: true),
              scaled % 10 == 0,
              allowedScaledRange.contains(scaled) else { return nil }
        return scaled
    }

    static func formatted(_ scaledValue: Int64) -> String {
        NSDecimalNumber(decimal: Decimal(scaledValue) / Decimal(1000)).stringValue
    }
}

enum BodyWeightStore {
    static let fileName = "MeleteBodyWeight.store"

    /// 通常の保存場所。運動記録のストア（default.store）と同じApplication Supportに置く
    static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent(fileName)
    }

    static func makeContainer(url: URL) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: BodyWeightSchemaV1.self)
        let configuration = ModelConfiguration("MeleteBodyWeight", schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}

/// 画面に渡す体重ストアの状態。開けなかった場合も運動記録の機能は使えるよう、起動エラーにはしない
enum BodyWeightStoreStatus {
    case available(ModelContainer)
    case unavailable
}

enum BodyWeightWritingError: LocalizedError, Equatable {
    case invalidValue
    case futureDay
    /// その日には別の記録がある。上書きしてよいか利用者に確認する
    case alreadyRecorded(BodyWeightSnapshot)
    /// 確認した後に、対象の記録が変更・削除された
    case changed
    case unsavedContext

    var errorDescription: String? {
        switch self {
        case .invalidValue:
            return "体重は0より大きく1000未満の数値（小数第2位まで）で入力してください。"
        case .futureDay:
            return "未来の日付には記録できません。"
        case .alreadyRecorded(let existing):
            return "\(MainView.displayDay(existing.day))にはすでに\(BodyWeightInput.formatted(existing.scaledValue))\(BodyWeightInput.unit)の記録があります。"
        case .changed:
            return "体重の記録が確認した後に変更されています。画面を開き直してからもう一度お試しください。変更は保存していません。"
        case .unsavedContext:
            return "未保存の変更があるため、体重を保存できません。画面を開き直してください。"
        }
    }
}

// 体重の保存・削除の入口。運動記録と同じく、メインスレッドの同期関数で、照合からsave()までをStoreWriteLockで囲む
@MainActor enum BodyWeightWriting {
    /// 体重を保存する。
    /// - original: 編集する記録（新しく記録するときはnil）
    /// - overwriting: 利用者が上書きを承認した、同じ日の既存の記録。確認していなければnil
    static func save(day: Date, scaledValue: Int64, editing original: BodyWeightSnapshot?, overwriting confirmed: BodyWeightSnapshot?,
                     in context: ModelContext, calendar: Calendar = .current, now: Date = .now) throws {
        guard BodyWeightInput.allowedScaledRange.contains(scaledValue), scaledValue % 10 == 0 else { throw BodyWeightWritingError.invalidValue }
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw BodyWeightWritingError.futureDay }
        let dayKey = Workout.dayString(from: day, calendar: calendar)
        try StoreWriteLock.withLock(for: context) {
            guard !context.hasChanges else { throw BodyWeightWritingError.unsavedContext }

            var editingEntry: BodyWeight?
            if let original {
                guard let current = try fetch(id: original.id, in: context), current.snapshot == original else { throw BodyWeightWritingError.changed }
                editingEntry = current
            }
            let sameDay = try fetch(day: dayKey, in: context).filter { $0.id != original?.id }

            if let existing = sameDay.first {
                // 1日1件なので、同じ日の記録は利用者が上書きを承認したものと一致するときだけ置き換える
                guard let confirmed, sameDay.count == 1, existing.snapshot == confirmed else {
                    throw BodyWeightWritingError.alreadyRecorded(existing.snapshot)
                }
                if let editingEntry {
                    // 編集で日付を既存の日に移すときは、移す先の記録を消して、編集中の記録を残す
                    context.delete(existing)
                    apply(day: dayKey, scaledValue: scaledValue, to: editingEntry)
                } else {
                    apply(day: dayKey, scaledValue: scaledValue, to: existing)
                }
            } else {
                // 上書きを承認した記録が、確認の後に消えていた場合は、念のため保存せずに確認し直してもらう
                guard confirmed == nil else { throw BodyWeightWritingError.changed }
                if let editingEntry {
                    apply(day: dayKey, scaledValue: scaledValue, to: editingEntry)
                } else {
                    context.insert(BodyWeight(day: dayKey, scaledValue: scaledValue))
                }
            }

            do {
                try context.save()
            } catch {
                // 保存できなかった変更を残さない（次の保存で意図せず書き込まれないように）
                context.rollback()
                throw error
            }
        }
    }

    /// 体重の記録を削除する。確認した時点から変わっていたら削除しない
    static func delete(_ target: BodyWeightSnapshot, in context: ModelContext) throws {
        try StoreWriteLock.withLock(for: context) {
            guard !context.hasChanges else { throw BodyWeightWritingError.unsavedContext }
            guard let current = try fetch(id: target.id, in: context), current.snapshot == target else { throw BodyWeightWritingError.changed }
            context.delete(current)
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        }
    }

    private static func apply(day: String, scaledValue: Int64, to entry: BodyWeight) {
        entry.day = day
        entry.scaledValue = scaledValue
        entry.unit = BodyWeightInput.unit
        entry.updatedAt = .now
    }

    private static func fetch(id: UUID, in context: ModelContext) throws -> BodyWeight? {
        var descriptor = FetchDescriptor<BodyWeight>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private static func fetch(day: String, in context: ModelContext) throws -> [BodyWeight] {
        try context.fetch(FetchDescriptor<BodyWeight>(predicate: #Predicate { $0.day == day }))
    }
}
