import Foundation
import SQLite3

// 通常のデータの保存場所。0.1.0から、Application Support直下ではなく専用のフォルダ（jp.iorinu.Melete）に置く。
// 以前の版は運動記録をSwiftDataの初期値の名前（default.store）でApplication Support直下に保存していた。
// サンドボックスを使わないアプリどうしでは同じ名前のファイルを使ってしまうおそれがあるため、専用のフォルダに移す（利用者と合意、2026-12-04）。
// UIテスト用の隔離ストアは、これまでどおり隔離したフォルダを使い、ここは使わない
struct MeleteStoreLocation: Equatable {
    static let folderName = "jp.iorinu.Melete"
    static let workoutFileName = "Melete.store"

    let directory: URL

    static var production: MeleteStoreLocation {
        MeleteStoreLocation(directory: URL.applicationSupportDirectory.appendingPathComponent(folderName, isDirectory: true))
    }

    var workoutStoreURL: URL { directory.appendingPathComponent(Self.workoutFileName) }
    var bodyWeightStoreURL: URL { directory.appendingPathComponent(BodyWeightStore.fileName) }
    var goalStoreURL: URL { directory.appendingPathComponent(GoalStore.fileName) }
}

enum LegacyStoreMigrationError: LocalizedError, Equatable {
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case let .copyFailed(name):
            return "以前の場所のデータ（\(name)）を新しい保存場所へ移せませんでした。以前の場所のデータはそのまま残っています。ほかのMeleteを終了してから、もう一度起動してください。"
        }
    }
}

// 以前の場所（Application Support直下）のデータを、専用のフォルダへコピーする。
// - 新しい場所に移行済みの印があるか、新しい場所にデータがあるときは何もしない
// - 以前の場所のファイルがMeleteのもの（Meleteの表がすべてある）ときだけコピーする。ほかのアプリのファイルには触れない
// - SQLiteのオンラインbackupでコピーし（書き込み途中のWALの内容も含めて一貫した内容になる）、整合性と各表の行数を確かめてから
//   正式な名前に置き換える。以前の場所のファイルは消さず、変更もしない
// - コピー中は、以前のMeleteの書き込みロック（StoreWriteLockと同じロックファイル）を取り、ほかのMeleteの保存と重ならないようにする
enum LegacyStoreMigration {
    struct Store: Equatable {
        let legacyFileName: String
        let newFileName: String
        /// Meleteのファイルだと判断するために必要な表（SwiftDataがモデルごとに作る表）
        let requiredTables: Set<String>
    }

    static let markerFileName = ".melete-legacy-migration-done"

    static let stores: [Store] = [
        Store(legacyFileName: "default.store", newFileName: MeleteStoreLocation.workoutFileName,
              requiredTables: ["ZEXERCISE", "ZMETRICDEFINITION", "ZWORKOUT", "ZEXERCISERECORD", "ZSETRECORD", "ZMETRICVALUE"]),
        Store(legacyFileName: BodyWeightStore.fileName, newFileName: BodyWeightStore.fileName, requiredTables: ["ZBODYWEIGHT"]),
        Store(legacyFileName: GoalStore.fileName, newFileName: GoalStore.fileName, requiredTables: ["ZGOAL"]),
    ]

    /// 移行する。コピーしたファイルの名前（以前の場所の名前）を返す。
    /// 運動記録のコピーに失敗したら投げる（空のデータで起動して、記録が消えたように見せないため）。
    /// 体重・目標のコピーに失敗した場合も投げる（同じ理由）
    @discardableResult
    static func migrateIfNeeded(legacyDirectory: URL, location: MeleteStoreLocation, fileManager: FileManager = .default,
                                lockTimeout: TimeInterval = 3) throws -> [String] {
        try fileManager.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let marker = location.directory.appendingPathComponent(markerFileName)
        guard !fileManager.fileExists(atPath: marker.path) else { return [] }
        var copied: [String] = []
        for store in stores {
            let legacy = legacyDirectory.appendingPathComponent(store.legacyFileName)
            let destination = location.directory.appendingPathComponent(store.newFileName)
            // 新しい場所に既にある（移行済み・新しく使い始めた）なら上書きしない
            guard !fileManager.fileExists(atPath: destination.path), fileManager.fileExists(atPath: legacy.path) else { continue }
            guard isMeleteStore(legacy, requiredTables: store.requiredTables) else { continue }
            do {
                try copy(legacy, to: destination, fileManager: fileManager, lockTimeout: lockTimeout)
            } catch {
                throw LegacyStoreMigrationError.copyFailed(store.legacyFileName)
            }
            copied.append(store.legacyFileName)
        }
        // 次からは以前の場所を見ない（新しい場所のデータを消した後に、古いデータが戻ってこないように）
        fileManager.createFile(atPath: marker.path, contents: Data("Melete legacy store migration v1\n".utf8))
        return copied
    }

    // 以前の場所のファイルを読み取り専用で開き、必要な表がすべてあるか確かめる。
    // SQLiteとして読めないファイル（ほかのアプリのものなど）は、Meleteのものではないとして触れない
    static func isMeleteStore(_ url: URL, requiredTables: Set<String>) -> Bool {
        guard let database = try? open(url, flags: SQLITE_OPEN_READONLY) else { return false }
        defer { sqlite3_close_v2(database) }
        guard let tables = try? strings(database, "SELECT name FROM sqlite_master WHERE type = 'table'") else { return false }
        return requiredTables.isSubset(of: Set(tables))
    }

    private static func copy(_ legacy: URL, to destination: URL, fileManager: FileManager, lockTimeout: TimeInterval) throws {
        // 以前のMeleteが保存中なら待つ（StoreWriteLockと同じロックファイル）
        let lockPath = legacy.path + StoreWriteLock.lockFileSuffix
        let lock = try acquireLock(path: lockPath, timeout: lockTimeout)
        defer { close(lock) }

        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent)-migrating-\(UUID().uuidString)")
        defer { removeDatabaseFiles(temporary, fileManager: fileManager) }

        let source = try open(legacy, flags: SQLITE_OPEN_READONLY)
        defer { sqlite3_close_v2(source) }
        let target = try open(temporary, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        do {
            guard let backup = sqlite3_backup_init(target, "main", source, "main") else { throw MigrationFailure.sqlite }
            let step = sqlite3_backup_step(backup, -1)
            let finish = sqlite3_backup_finish(backup)
            guard step == SQLITE_DONE, finish == SQLITE_OK else { throw MigrationFailure.sqlite }
            // コピーの中身を確かめる: 整合性と、Zで始まる各表の行数が元と同じこと
            guard try strings(target, "PRAGMA integrity_check") == ["ok"] else { throw MigrationFailure.verification }
            let tables = try strings(source, "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'Z%'")
            for table in tables {
                // 表の名前はsqlite_masterから読んだもの。念のため英数字と_だけのときに限る
                guard table.range(of: #"^[A-Za-z0-9_]+$"#, options: .regularExpression) != nil else { throw MigrationFailure.verification }
                let query = "SELECT COUNT(*) FROM \"\(table)\""
                guard try strings(source, query) == strings(target, query) else { throw MigrationFailure.verification }
            }
            sqlite3_close_v2(target)
        } catch {
            sqlite3_close_v2(target)
            throw error
        }
        // 確かめたファイルを正式な名前にする（同じフォルダ内の移動なので、途中の状態の正式なファイルは残らない）
        try fileManager.moveItem(at: temporary, to: destination)
    }

    private enum MigrationFailure: Error {
        case sqlite
        case verification
        case lock
    }

    private static func open(_ url: URL, flags: Int32) throws -> OpaquePointer {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, flags, nil)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close_v2(database) }
            throw MigrationFailure.sqlite
        }
        return database
    }

    private static func strings(_ database: OpaquePointer, _ sql: String) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw MigrationFailure.sqlite }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw MigrationFailure.sqlite }
            rows.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
        }
        return rows
    }

    private static func acquireLock(path: String, timeout: TimeInterval) throws -> Int32 {
        // シンボリックリンクはたどらない（StoreWriteLockと同じ）
        let descriptor = Darwin.open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw MigrationFailure.lock }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else {
                close(descriptor)
                throw MigrationFailure.lock
            }
            usleep(10_000)
        }
        return descriptor
    }

    private static func removeDatabaseFiles(_ url: URL, fileManager: FileManager) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? fileManager.removeItem(atPath: url.path + suffix)
        }
    }
}
