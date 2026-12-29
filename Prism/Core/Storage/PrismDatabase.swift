import Foundation
import SQLite3

/// Lightweight, zero-dependency local SQLite3 (WAL mode) persistence engine
/// backing Clipboard History and Screen Time Analytics (100% offline).
public final class PrismDatabase: @unchecked Sendable {
    public static let shared = PrismDatabase()

    public let appSupportDirectory: URL
    public let clipboardMediaDirectory: URL
    private var db: OpaquePointer?
    private let lock = NSLock()

    private init(inMemory: Bool = false) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.appSupportDirectory = base.appendingPathComponent("Prism", isDirectory: true)
        self.clipboardMediaDirectory = appSupportDirectory.appendingPathComponent("ClipboardMedia", isDirectory: true)

        try? FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: clipboardMediaDirectory, withIntermediateDirectories: true)

        let dbPath = inMemory ? ":memory:" : appSupportDirectory.appendingPathComponent("prism.sqlite").path
        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            execute("PRAGMA journal_mode = WAL;")
            execute("PRAGMA synchronous = NORMAL;")
            migrateSchema()
        }
    }

    public static func makeInMemoryForTesting() -> PrismDatabase {
        PrismDatabase(inMemory: true)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrateSchema() {
        execute("""
        CREATE TABLE IF NOT EXISTS clipboard_items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            text_content TEXT,
            preview_title TEXT NOT NULL,
            media_path TEXT,
            content_hash TEXT NOT NULL,
            source_bundle_id TEXT,
            source_app_name TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_clipboard_created ON clipboard_items(is_pinned DESC, created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clipboard_hash ON clipboard_items(content_hash);

        CREATE TABLE IF NOT EXISTS screen_time_sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            day_key TEXT NOT NULL,
            bundle_id TEXT NOT NULL,
            app_name TEXT NOT NULL,
            category TEXT NOT NULL,
            duration_seconds REAL NOT NULL,
            hour_bucket INTEGER NOT NULL,
            updated_at REAL NOT NULL,
            UNIQUE(day_key, bundle_id, hour_bucket)
        );
        CREATE INDEX IF NOT EXISTS idx_screentime_day ON screen_time_sessions(day_key);

        CREATE TABLE IF NOT EXISTS clipboard_snippets (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            keyword TEXT NOT NULL,
            content TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """)
        execute("ALTER TABLE clipboard_items ADD COLUMN rtf_path TEXT;")
        execute("ALTER TABLE clipboard_items ADD COLUMN ocr_text TEXT;")
        execute("ALTER TABLE clipboard_items ADD COLUMN pinboard_tag TEXT;")
    }

    public func execute(_ sql: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    public func withConnection<T>(_ body: (OpaquePointer) -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        return body(db)
    }
}
