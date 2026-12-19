import Foundation

struct FollowUp: Equatable {
    let lead: String
    let name: String
    let platform: String
    let note: String?
    let day: String
    let late: Bool
}

/// Every reel not removed, in queue order, as Kairos's `store.reels()` reads them.
func agoraReadReels(_ db: Database) throws -> [Reel] {
    var out: [Reel] = []
    try db.query("""
        SELECT id, title, note, series, stage, queue_order, post_day, film_day, edit_day, review_day, filmed_at, edited_at, posted_at,
               approved_at, link, created_at, updated_at FROM reels WHERE stage != 'removed' ORDER BY queue_order, created_at, rowid
        """) { r in
        guard let stage = r.text(4).flatMap(ReelStage.init(rawValue:)) else { throw DBError.sqlite("unknown reel stage \(r.text(4) ?? "nil")") }
        out.append(Reel(id: r.text(0) ?? "", title: r.text(1) ?? "", note: r.text(2), series: r.text(3), stage: stage, queueOrder: r.double(5),
                        postDay: r.text(6), filmDay: r.text(7), editDay: r.text(8), reviewDay: r.text(9),
                        filmedAt: r.isNull(10) ? nil : r.double(10), editedAt: r.isNull(11) ? nil : r.double(11),
                        postedAt: r.isNull(12) ? nil : r.double(12), approvedAt: r.isNull(13) ? nil : r.double(13),
                        link: r.text(14), createdAt: r.double(15), updatedAt: r.double(16)))
    }
    return out
}

func agoraReadSeries(_ db: Database) throws -> [ContentSeries] {
    var out: [ContentSeries] = []
    try db.query("SELECT id, name, colour, description, archived, created_at FROM series ORDER BY created_at, rowid") { r in
        out.append(ContentSeries(id: r.text(0) ?? "", name: r.text(1) ?? "", colour: r.text(2) ?? "", archived: r.int(4) != 0,
                                 description: r.text(3) ?? "", createdAt: r.double(5)))
    }
    return out
}

private func agoraSetting(_ db: Database, _ key: String) throws -> String? {
    var value: String?
    try db.query("SELECT value FROM settings WHERE key = ?", [key]) { value = $0.text(0) }
    return value
}

/// The saved rhythm, clamped; the defaults when it is missing or unreadable.
func agoraReadRhythm(_ db: Database) throws -> ContentRhythm {
    let saved = try agoraSetting(db, "rhythm").flatMap { try? JSONDecoder().decode(ContentRhythm.self, from: Data($0.utf8)) }
    return (saved ?? ContentRhythm()).clamped()
}

func agoraMigrated(_ db: Database) throws -> Bool {
    try agoraSetting(db, "migrated_from_kairos") != nil
}

/// Open leads (not quiet) whose follow-up is due on or before `through`, earliest day first, then by name.
func agoraReadFollowUps(_ db: Database, through day: String, today: String) throws -> [FollowUp] {
    var out: [FollowUp] = []
    try db.query("""
        SELECT id, name, platform, follow_up_note, follow_up_day FROM leads
        WHERE closed_at IS NULL AND stage != 'quiet' AND follow_up_day IS NOT NULL AND follow_up_day <= ?
        ORDER BY follow_up_day, name
        """, [day]) { r in
        let due = r.text(4) ?? ""
        out.append(FollowUp(lead: r.text(0) ?? "", name: r.text(1) ?? "", platform: r.text(2) ?? "", note: r.text(3), day: due, late: due < today))
    }
    return out
}
