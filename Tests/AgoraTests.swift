import Foundation

private func agoraDB() throws -> Database {
    let db = try Database(path: ":memory:")
    try db.exec(agoraSchemaV1)
    return db
}

private func lead(_ db: Database, _ id: String, name: String, stage: String = "talking", day: String?, note: String? = nil, closed: Double? = nil) throws {
    try db.run("INSERT INTO leads (id, name, platform, stage, follow_up_day, follow_up_note, created_at, updated_at, closed_at) VALUES (?,?,?,?,?,?,?,?,?)",
               [id, name, "instagram", stage, day, note, 1.0, 1.0, closed])
}

let agoraTests: [TestCase] = [
    test("should round-trip every link through its URL") {
        let links: [AgoraLink] = [.tick(reel: "r1", step: .film), .tick(reel: "r1", step: .edit), .tick(reel: "r1", step: .post), .back(reel: "r2"),
                                  .skip(reel: "r3"), .idea(text: "Why I'm bad #comm"), .lead(text: "Asha wants a site"), .followed(lead: "l1"),
                                  .openReel("r4"), .openLead("l2")]
        for link in links { expectEqual(AgoraLink(url: link.url), link) }
        expectEqual(AgoraLink.tick(reel: "r1", step: .film).url.absoluteString, "agora://tick?reel=r1&step=film")
        expectEqual(AgoraLink.openLead("l2").url.absoluteString, "agora://open?lead=l2")
    },
    test("should round-trip the expected stage of a back link") {
        for stage in [ReelStage.posted, .edited, .filmed] {
            let link = AgoraLink.back(reel: "r2", from: stage)
            expectEqual(AgoraLink(url: link.url), link)
        }
        expectEqual(AgoraLink.back(reel: "r2", from: .edited).url.absoluteString, "agora://back?reel=r2&from=edited")
        expectEqual(AgoraLink.back(reel: "r2").url.absoluteString, "agora://back?reel=r2")
        expectEqual(AgoraLink(url: URL(string: "agora://back?reel=r2")!), .back(reel: "r2", from: nil))
        expect(AgoraLink(url: URL(string: "agora://back?reel=r2&from=nowhere")!) == nil, "a stage Agora does not know")
    },
    test("should reject a tick for the review step") {
        expect(AgoraLink(url: URL(string: "agora://tick?reel=r1&step=review")!) == nil)
    },
    test("should reject a link with a missing id") {
        for text in ["agora://tick?step=film", "agora://back", "agora://skip?reel=", "agora://followed", "agora://open", "agora://idea", "agora://nowhere?reel=r1"] {
            expect(AgoraLink(url: URL(string: text)!) == nil, text)
        }
    },
    test("should keep spaces and hashes in an idea link") {
        let link = AgoraLink.idea(text: "Why I'm bad #comm")
        expect(!link.url.absoluteString.contains(" ") && !link.url.absoluteString.contains("#"))
        expectEqual(AgoraLink(url: URL(string: link.url.absoluteString)!), link)
    },
    test("should read reels and series written with the schema") {
        let db = try agoraDB()
        try db.run("INSERT INTO series (id, name, colour, description, archived, created_at) VALUES ('s1','Comm','#ff0000','About talking',0,5)")
        try db.run("INSERT INTO reels (id, title, note, series, stage, queue_order, post_day, film_day, edit_day, review_day, filmed_at, approved_at, link, created_at, updated_at) VALUES ('r1','One','n','s1','planned',2,'2026-12-25','2026-12-23','2026-12-24','2026-12-22',NULL,9,NULL,1,2)")
        try db.run("INSERT INTO reels (id, title, stage, queue_order, created_at, updated_at) VALUES ('r2','Two','idea',1,1,1)")
        try db.run("INSERT INTO reels (id, title, stage, queue_order, created_at, updated_at) VALUES ('r3','Gone','removed',0,1,1)")
        let reels = try agoraReadReels(db)
        expectEqual(reels.map(\.id), ["r2", "r1"])
        expectEqual(reels[1].reviewDay, "2026-12-22")
        expectEqual(reels[1].approvedAt, 9)
        expectEqual(reels[1].stage, .planned)
        expectEqual(reels[1].filmedAt, nil)
        let series = try agoraReadSeries(db)
        expectEqual(series, [ContentSeries(id: "s1", name: "Comm", colour: "#ff0000", archived: false, description: "About talking", createdAt: 5)])
    },
    test("should list follow-ups due through a day with overdue first") {
        let db = try agoraDB()
        try lead(db, "a", name: "Zed", day: "2026-12-20")
        try lead(db, "b", name: "Amy", day: "2026-12-20", note: "ask")
        try lead(db, "c", name: "Old", day: "2026-12-15")
        try lead(db, "d", name: "Later", day: "2026-12-30")
        let out = try agoraReadFollowUps(db, through: "2026-12-20", today: "2026-12-19")
        expectEqual(out, [FollowUp(lead: "c", name: "Old", platform: "instagram", note: nil, day: "2026-12-15", late: true),
                          FollowUp(lead: "b", name: "Amy", platform: "instagram", note: "ask", day: "2026-12-20", late: false),
                          FollowUp(lead: "a", name: "Zed", platform: "instagram", note: nil, day: "2026-12-20", late: false)])
    },
    test("should leave out quiet and closed leads from follow-ups") {
        let db = try agoraDB()
        try lead(db, "q", name: "Quiet", stage: "quiet", day: "2026-12-18")
        try lead(db, "c", name: "Closed", day: "2026-12-18", closed: 3)
        try lead(db, "n", name: "NoDay", day: nil)
        try lead(db, "ok", name: "Ok", day: "2026-12-18")
        expectEqual(try agoraReadFollowUps(db, through: "2026-12-19", today: "2026-12-19").map(\.lead), ["ok"])
    },
    test("should use default rhythm when the setting is missing") {
        let db = try agoraDB()
        expectEqual(try agoraReadRhythm(db), ContentRhythm())
        try db.run("INSERT INTO settings (key, value) VALUES ('rhythm', 'not json')")
        expectEqual(try agoraReadRhythm(db), ContentRhythm())
        try db.run("INSERT OR REPLACE INTO settings (key, value) VALUES ('rhythm', ?)", [#"{"post":[1,9],"film":3,"edit":5,"ahead":1,"evening":100}"#])
        expectEqual(try agoraReadRhythm(db), ContentRhythm(post: [1], film: 3, edit: 3, ahead: 1, evening: 100))
    },
    test("should report whether the Kairos migration ran") {
        let db = try agoraDB()
        expect(!(try agoraMigrated(db)))
        try db.run("INSERT INTO settings (key, value) VALUES ('migrated_from_kairos', '1')")
        expect(try agoraMigrated(db))
    },
    test("should place the database under Application Support") {
        expectEqual(agoraDatabaseURL(home: URL(fileURLWithPath: "/Users/x")).path, "/Users/x/Library/Application Support/Agora/agora.sqlite")
    },
]
