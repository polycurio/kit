import Foundation

private let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
    c.locale = Locale(identifier: "en_US_POSIX")
    return c
}()

private func planned(post: String?, film: String?) -> Reel {
    var r = Reel.idea("R", series: nil, order: 0, now: 1000, id: "R")
    r.stage = .planned
    r.postDay = post
    r.filmDay = film
    return r
}

let contentTests: [TestCase] = [
    test("should date review the day before filming when a planned reel is not approved") {
        let r = contentDated(planned(post: nil, film: nil), postDay: "2026-12-25", rhythm: ContentRhythm(), today: "2026-12-19", calendar: calendar)
        let out = contentReviewDue([r], today: "2026-12-19", calendar: calendar)
        expectEqual(out.map(\.reviewDay), ["2026-12-22"])
    },
    test("should date review today when the day before filming has passed") {
        let out = contentReviewDue([planned(post: "2026-12-21", film: "2026-12-19")], today: "2026-12-19", calendar: calendar)
        expectEqual(out.map(\.reviewDay), ["2026-12-19"])
    },
    test("should leave approved reels without a review step") {
        var r = planned(post: "2026-12-25", film: "2026-12-23")
        r.approvedAt = 5
        expectEqual(contentReviewDue([r], today: "2026-12-19", calendar: calendar).count, 0)
    },
    test("should list review before film for the same reel") {
        var r = planned(post: "2026-12-21", film: "2026-12-19")
        r.reviewDay = "2026-12-19"
        expectEqual(contentRows([r], through: "2026-12-19", today: "2026-12-19").map(\.step), [.review, .film])
    },
    test("should not tick a review step") {
        var r = planned(post: "2026-12-21", film: "2026-12-19")
        r.reviewDay = "2026-12-19"
        expect(!contentTickable(r, .review))
        expectEqual(contentTick(r, .review, now: 9), r)
    },
    test("should clear review when approved") {
        var r = planned(post: "2026-12-21", film: "2026-12-19")
        r.reviewDay = "2026-12-19"
        let out = contentApprove(r, now: 9)
        expectEqual(out.approvedAt, 9)
        expectEqual(out.reviewDay, nil)
        expectEqual(contentRows([out], through: "2026-12-19", today: "2026-12-19").map(\.step), [.film])
    },
    test("should clear review when skipped") {
        var r = planned(post: "2026-12-21", film: "2026-12-19")
        r.reviewDay = "2026-12-19"
        expectEqual(contentSkip(r, top: 0, now: 9).reviewDay, nil)
    },
    test("should work out the review day again when an unapproved reel is moved") {
        var r = contentDated(planned(post: nil, film: nil), postDay: "2026-12-25", rhythm: ContentRhythm(), today: "2026-12-19", calendar: calendar)
        r.reviewDay = "2026-12-22"
        let sooner = contentPostOn(r, day: "2026-12-22", rhythm: ContentRhythm(), today: "2026-12-19", calendar: calendar)
        expectEqual(sooner.filmDay, "2026-12-20")
        expectEqual(contentReviewDue([sooner], today: "2026-12-19", calendar: calendar).map(\.reviewDay), ["2026-12-19"])
        let later = contentPostOn(r, day: "2026-12-30", rhythm: ContentRhythm(), today: "2026-12-19", calendar: calendar)
        expectEqual(contentReviewDue([later], today: "2026-12-19", calendar: calendar).map(\.reviewDay), ["2026-12-27"])
        r.approvedAt = 5
        r.reviewDay = nil
        let approved = contentPostOn(r, day: "2026-12-22", rhythm: ContentRhythm(), today: "2026-12-19", calendar: calendar)
        expectEqual(contentReviewDue([approved], today: "2026-12-19", calendar: calendar).count, 0)
    },
    test("should not parse an idea when only a series tag is given") {
        expectEqual(parseIdeaText("#comm"), nil)
    },
]
