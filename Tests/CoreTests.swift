import Carbon.HIToolbox
import Foundation

func scratch() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("kit-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

let coreTests: [TestCase] = [
    test("should show modifiers in ⌃⌥⇧⌘ order then the key") {
        let c = KeyCombo(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | shiftKey | controlKey | optionKey))
        expectEqual(c.display, "⌃⌥⇧⌘X")
        expectEqual(KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey)).display, "⌘Space")
        expectEqual(KeyCombo(keyCode: 200, modifiers: 0).keyName, "Key 200")
    },
    test("should refuse a combo with no ⌘ ⌃ or ⌥, or with more than two modifiers") {
        expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)).isAllowed)
        expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey | optionKey)).isAllowed)
        expect(KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey)).isAllowed)
    },
    test("should keep a KeyCombo the same through JSON") {
        let c = KeyCombo(keyCode: 7, modifiers: UInt32(cmdKey))
        expectEqual(try JSONDecoder().decode(KeyCombo.self, from: JSONEncoder().encode(c)), c)
    },
    test("should store and read back a row when using SQLite") {
        let dir = scratch()
        let db = try Database(path: dir.appendingPathComponent("t.sqlite").path)
        try db.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, at REAL, data BLOB)")
        try db.run("INSERT INTO t (name, at, data) VALUES (?, ?, ?)", ["one", 1_700_000_000.0, Data([1, 2])])
        var names: [String] = [], blobs: [Data] = []
        try db.query("SELECT name, data FROM t") { r in names.append(r.text(0) ?? ""); blobs.append(r.blob(1) ?? Data()) }
        expectEqual(names, ["one"])
        expectEqual(blobs, [Data([1, 2])])
        expectEqual(try db.scalarInt("SELECT count(*) FROM t"), 1)
        try? FileManager.default.removeItem(at: dir)
    },
    test("should roll back every write in a transaction that throws") {
        let dir = scratch()
        let db = try Database(path: dir.appendingPathComponent("t.sqlite").path)
        try db.exec("CREATE TABLE t (n INTEGER)")
        struct Stop: Error {}
        _ = try? db.transaction { try db.run("INSERT INTO t VALUES (1)"); throw Stop() }
        expectEqual(try db.scalarInt("SELECT count(*) FROM t"), 0)
        try? FileManager.default.removeItem(at: dir)
    },
    test("should refuse to write when the database is opened read only") {
        let dir = scratch()
        let path = dir.appendingPathComponent("t.sqlite").path
        let writer = try Database(path: path)
        try writer.exec("CREATE TABLE t (n INTEGER)")
        try writer.run("INSERT INTO t VALUES (1)")
        let reader = try Database(path: path, readOnly: true)
        var seen: [Int] = []
        try reader.query("SELECT n FROM t") { seen.append($0.int(0)) }
        expectEqual(seen, [1])
        var threw = false
        do { try reader.run("INSERT INTO t VALUES (2)") } catch { threw = true }
        expect(threw, "insert on a read-only connection must throw")
        try? FileManager.default.removeItem(at: dir)
    },
    test("should fail to open a missing file and create nothing when read only") {
        let dir = scratch()
        let path = dir.appendingPathComponent("missing.sqlite").path
        var threw = false
        do { _ = try Database(path: path, readOnly: true) } catch { threw = true }
        expect(threw, "opening a missing file read-only must throw")
        expect(!FileManager.default.fileExists(atPath: path), "no file may be created")
        try? FileManager.default.removeItem(at: dir)
    },
    test("should read rows another connection wrote in WAL mode when read only") {
        let dir = scratch()
        let path = dir.appendingPathComponent("t.sqlite").path
        let writer = try Database(path: path)
        try writer.exec("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE t (n INTEGER)")
        try writer.run("INSERT INTO t VALUES (7)")
        let reader = try Database(path: path, readOnly: true)
        expectEqual(try reader.scalarInt("SELECT n FROM t"), 7)
        try? FileManager.default.removeItem(at: dir)
    },
]
