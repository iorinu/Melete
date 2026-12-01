import Foundation
import SwiftData

// 永続ストアへの書き込み（最新データとの照合からsaveまで）を、プロセスをまたいで1つずつにするためのロック。
// 同じストアを開いた別のMelete（複数起動、Debug版と通常版など）の保存が、照合とsaveの間に入らないようにする。
// ストアの横のロックファイルにflockで排他ロックを取る。協調するMelete同士にだけ効き、ほかのツールによる書き込みは防げない。
// メモリ上だけのストア（デモ・プレビュー）は1プロセス内で完結するのでロックしない
enum StoreWriteLockError: LocalizedError, Equatable {
    case busy
    case unavailable

    var errorDescription: String? {
        switch self {
        case .busy:
            return "別のMeleteが保存中です。少し待ってからもう一度保存してください。変更は保存していません。"
        case .unavailable:
            return "保存の準備ができませんでした。変更は保存していません。"
        }
    }
}

@MainActor enum StoreWriteLock {
    /// ロックファイル名はストアのファイル名にこれを付けたもの（例: Melete.store-melete-write-lock）
    nonisolated static let lockFileSuffix = "-melete-write-lock"

    // 同じプロセス内で入れ子になった書き込み（AI提案の承認から記録の保存を呼ぶなど）は、取得済みのロックをそのまま使う。
    // flockは開いたファイルごとのロックなので、同じプロセスでも開き直すと自分自身と衝突して待ち続けてしまうため
    private static var held: [String: (descriptor: Int32, depth: Int)] = [:]

    /// 他のプロセスの保存を待つ最長時間。単体テストでは短くする
    static var waitTimeout: TimeInterval = 3

    static func withLock<T>(for context: ModelContext, _ body: () throws -> T) throws -> T {
        guard let lockURL = lockFileURL(for: context) else { return try body() }
        let path = lockURL.path
        if let current = held[path] {
            held[path] = (current.descriptor, current.depth + 1)
            defer { release(path) }
            return try body()
        }
        let descriptor = try acquire(path: path, timeout: waitTimeout)
        held[path] = (descriptor, 1)
        defer { release(path) }
        return try body()
    }

    /// ロックファイルの場所。メモリ上だけのストアや、ファイルの場所が分からないストアはnil（ロックしない）
    static func lockFileURL(for context: ModelContext) -> URL? {
        let stores = context.container.configurations.filter { !$0.isStoredInMemoryOnly }
        guard let store = stores.first?.url, store.isFileURL else { return nil }
        return store.deletingLastPathComponent().appendingPathComponent(store.lastPathComponent + lockFileSuffix)
    }

    private static func acquire(path: String, timeout: TimeInterval) throws -> Int32 {
        // シンボリックリンクはたどらない（別の場所のファイルを作ったりロックしたりしないため）
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw StoreWriteLockError.unavailable }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            // closeなどでerrnoが変わる前に取っておく
            let failure = errno
            // 他のプロセスが保存中。保存は短時間で終わるので少しずつ待ち、期限を過ぎたら諦める（メインスレッドを長く止めない）
            guard failure == EWOULDBLOCK || failure == EINTR, Date() < deadline else {
                close(descriptor)
                throw failure == EWOULDBLOCK ? StoreWriteLockError.busy : StoreWriteLockError.unavailable
            }
            usleep(10_000)
        }
        return descriptor
    }

    private static func release(_ path: String) {
        guard let current = held[path] else { return }
        if current.depth > 1 {
            held[path] = (current.descriptor, current.depth - 1)
            return
        }
        held[path] = nil
        // closeでロックも外れる
        close(current.descriptor)
    }
}
