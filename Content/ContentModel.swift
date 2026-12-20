import Foundation

enum ReelStage: String, Codable { case idea, planned, filmed, edited, posted, removed }

enum ReelStep: String, CaseIterable {
    case review, film, edit, post

    var label: String {
        switch self {
        case .review: return "Review"
        case .film: return "Film"
        case .edit: return "Edit"
        case .post: return "Post"
        }
    }

    var stage: ReelStage {
        switch self {
        case .review: return .planned
        case .film: return .filmed
        case .edit: return .edited
        case .post: return .posted
        }
    }
}

struct Reel: Equatable, Identifiable {
    var id: String
    var title: String
    var note: String?
    var series: String?
    var stage: ReelStage
    var queueOrder: Double
    var postDay: String?
    var filmDay: String?
    var editDay: String?
    var reviewDay: String? = nil
    var filmedAt: Double?
    var editedAt: Double?
    var postedAt: Double?
    var approvedAt: Double? = nil
    var link: String?
    var createdAt: Double
    var updatedAt: Double

    static func idea(_ title: String, series: String?, order: Double, now: Double, id: String = UUID().uuidString) -> Reel {
        Reel(id: id, title: title, note: nil, series: series, stage: .idea, queueOrder: order, postDay: nil, filmDay: nil, editDay: nil,
             filmedAt: nil, editedAt: nil, postedAt: nil, link: nil, createdAt: now, updatedAt: now)
    }
}

struct ContentSeries: Equatable, Identifiable {
    var id: String
    var name: String
    var colour: String
    var archived: Bool
    var description: String = ""
    var createdAt: Double
}

/// Which weekdays (1 = Sunday … 7 = Saturday) reels go up, and how many days before each one it is filmed and edited.
/// `ahead` is how many post days are kept filled; `evening` is the seconds after midnight the day's reminder comes.
struct ContentRhythm: Codable, Equatable {
    var post: [Int] = [2, 4, 6]
    var film = 2
    var edit = 1
    var ahead = 2
    var evening = 64800

    func clamped() -> ContentRhythm {
        let film = min(max(self.film, 0), 7)
        return ContentRhythm(post: Array(Set(post.filter { (1...7).contains($0) })).sorted(), film: film, edit: min(max(edit, 0), film),
                             ahead: min(max(ahead, 1), 7), evening: min(max(evening, 0), 86399))
    }
}

/// What Settings shows and saves after the rhythm was edited: the clamped rhythm, saved only when it differs from before.
func contentRhythmEdit(old: ContentRhythm, new: ContentRhythm) -> (shown: ContentRhythm, save: ContentRhythm?) {
    let shown = new.clamped()
    return (shown, shown == old ? nil : shown)
}

func contentDay(_ day: String, plus n: Int, calendar: Calendar) -> String {
    let date = Date(timeIntervalSince1970: dayStart(day, calendar: calendar))
    return dayKey(calendar.date(byAdding: .day, value: n, to: date)!.timeIntervalSince1970, calendar: calendar)
}

/// 1 = Sunday … 7 = Saturday.
func contentWeekday(_ day: String, calendar: Calendar) -> Int {
    calendar.component(.weekday, from: Date(timeIntervalSince1970: dayStart(day, calendar: calendar)))
}

/// The next `count` post days, today included.
func contentPostDays(from today: String, count: Int, rhythm: ContentRhythm, calendar: Calendar) -> [String] {
    guard count > 0, !rhythm.post.isEmpty else { return [] }
    let weekdays = Set(rhythm.post)
    var days: [String] = []
    for n in 0..<(7 * count + 7) {
        let day = contentDay(today, plus: n, calendar: calendar)
        if weekdays.contains(contentWeekday(day, calendar: calendar)) { days.append(day) }
        if days.count == count { break }
    }
    return days
}

private func filledPostDays(_ reels: [Reel]) -> Set<String> {
    Set(reels.filter { $0.stage != .idea && $0.stage != .removed }.compactMap(\.postDay))
}

/// The reels it dated and moved to planned: the top ideas, one for each unfilled post day.
func contentFill(_ reels: [Reel], rhythm: ContentRhythm, today: String, now: Double, calendar: Calendar) -> [Reel] {
    let open = contentEmptyPostDays(reels, rhythm: rhythm, today: today, calendar: calendar)
    let ideas = reels.filter { $0.stage == .idea }.sorted { $0.queueOrder < $1.queueOrder }
    return zip(open, ideas).map { day, idea in
        var reel = contentDated(idea, postDay: day, rhythm: rhythm, today: today, calendar: calendar)
        reel.stage = .planned
        reel.updatedAt = now
        return reel
    }
}

func contentDated(_ reel: Reel, postDay: String, rhythm: ContentRhythm, today: String, calendar: Calendar) -> Reel {
    var r = reel
    r.postDay = max(postDay, today)
    r.filmDay = max(contentDay(postDay, plus: -rhythm.film, calendar: calendar), today)
    r.editDay = max(contentDay(postDay, plus: -rhythm.edit, calendar: calendar), today)
    return r
}

struct ContentRow: Equatable, Identifiable {
    let reel: String
    let step: ReelStep
    let day: String
    let late: Bool

    var id: String { reel + "." + step.rawValue }
}

func contentRows(_ reels: [Reel], through day: String, today: String) -> [ContentRow] {
    let open: Set<ReelStage> = [.planned, .filmed, .edited]
    return reels.filter { open.contains($0.stage) }.flatMap { reel -> [ContentRow] in
        let review: Double? = reel.stage == .planned && reel.approvedAt == nil ? nil : 0
        let steps: [(ReelStep, String?, Double?)] = [(.review, reel.reviewDay, review), (.film, reel.filmDay, reel.filmedAt),
                                                     (.edit, reel.editDay, reel.editedAt), (.post, reel.postDay, reel.postedAt)]
        return steps.compactMap { step, stepDay, doneAt in
            guard doneAt == nil, let d = stepDay, d <= day else { return nil }
            return ContentRow(reel: reel.id, step: step, day: d, late: d < today)
        }
    }.sorted { ($0.day, ReelStep.allCases.firstIndex(of: $0.step)!, $0.reel) < ($1.day, ReelStep.allCases.firstIndex(of: $1.step)!, $1.reel) }
}

func contentEmptyPostDays(_ reels: [Reel], rhythm: ContentRhythm, today: String, calendar: Calendar) -> [String] {
    let filled = filledPostDays(reels)
    return contentPostDays(from: today, count: rhythm.ahead, rhythm: rhythm, calendar: calendar).filter { !filled.contains($0) }
}

/// Whether the step is still open on the reel: a second click on a row already ticked (a fast double click) ticks nothing.
func contentTickable(_ r: Reel, _ step: ReelStep) -> Bool {
    guard [.planned, .filmed, .edited].contains(r.stage) else { return false }
    switch step {
    case .review: return false
    case .film: return r.filmedAt == nil
    case .edit: return r.editedAt == nil
    case .post: return r.postedAt == nil
    }
}

func contentTick(_ r: Reel, _ step: ReelStep, now: Double) -> Reel {
    guard step != .review else { return r }
    var r = r
    r.stage = step.stage
    r.filmedAt = r.filmedAt ?? now
    if step != .film { r.editedAt = r.editedAt ?? now }
    if step == .post { r.postedAt = r.postedAt ?? now }
    r.updatedAt = now
    return r
}

/// The planned reels not yet approved that get a review day: the day before filming, or today when that has passed.
/// Only the reels it changed.
func contentReviewDue(_ reels: [Reel], today: String, calendar: Calendar) -> [Reel] {
    reels.compactMap { reel in
        guard reel.stage == .planned, reel.approvedAt == nil, reel.reviewDay == nil, let film = reel.filmDay else { return nil }
        var r = reel
        r.reviewDay = max(today, contentDay(film, plus: -1, calendar: calendar))
        return r
    }
}

func contentApprove(_ r: Reel, now: Double) -> Reel {
    var r = r
    r.approvedAt = now
    r.reviewDay = nil
    return r
}

func contentBack(_ r: Reel, now: Double) -> Reel {
    var r = r
    switch r.stage {
    case .posted: r.stage = .edited; r.postedAt = nil
    case .edited: r.stage = .filmed; r.editedAt = nil
    case .filmed: r.stage = .planned; r.filmedAt = nil
    default: return r
    }
    r.updatedAt = now
    return r
}

func contentSkip(_ r: Reel, top: Double, now: Double) -> Reel {
    var r = r
    r.stage = .idea
    r.postDay = nil
    r.filmDay = nil
    r.editDay = nil
    r.reviewDay = nil
    r.filmedAt = nil
    r.editedAt = nil
    r.postedAt = nil
    r.queueOrder = top - 1
    r.updatedAt = now
    return r
}

/// Skipping hands the day to another idea, so it needs one waiting; a late reel's day is past and never refilled.
func contentCanSkip(_ reel: Reel, in reels: [Reel], today: String) -> Bool {
    if let day = reel.postDay, day < today { return true }
    return reels.contains { $0.id != reel.id && $0.stage == .idea }
}

/// Skip: the reel goes back to the top of Ideas with its days cleared, and the post day it held goes to the next idea.
/// Every reel it changed, the skipped one first; empty when there is no such reel.
func contentSkipAndFill(_ id: String, in reels: [Reel], rhythm: ContentRhythm, today: String, now: Double, calendar: Calendar) -> [Reel] {
    guard let reel = reels.first(where: { $0.id == id }) else { return [] }
    let top = reels.filter { $0.stage == .idea && $0.id != id }.map(\.queueOrder).min() ?? 0
    let rest = reels.filter { $0.id != id }
    return [contentSkip(reel, top: top, now: now)] + contentFill(rest, rhythm: rhythm, today: today, now: now, calendar: calendar)
}

func contentPostOn(_ r: Reel, day: String, rhythm: ContentRhythm, today: String, calendar: Calendar) -> Reel {
    var r = contentDated(r, postDay: day, rhythm: rhythm, today: today, calendar: calendar)
    if r.stage == .idea { r.stage = .planned }
    if r.approvedAt == nil { r.reviewDay = nil }
    return r
}

func contentAlreadyFilmed(_ r: Reel, all: [Reel], rhythm: ContentRhythm, today: String, now: Double, calendar: Calendar) -> Reel {
    let filled = filledPostDays(all.filter { $0.id != r.id })
    var out = r
    if let day = contentPostDays(from: today, count: 8, rhythm: rhythm, calendar: calendar).first(where: { !filled.contains($0) }) {
        out = contentDated(r, postDay: day, rhythm: rhythm, today: today, calendar: calendar)
    } else {
        out.postDay = nil
        out.editDay = nil
    }
    out.filmDay = today
    out.filmedAt = now
    out.stage = .filmed
    out.updatedAt = now
    return out
}

/// `ideas` is in the order shown; the result is the queue order the moved idea takes at `index` among the others.
func contentQueueOrder(moving id: String, to index: Int, in ideas: [Reel]) -> Double {
    let rest = ideas.filter { $0.id != id }
    let at = min(max(index, 0), rest.count)
    switch (at > 0 ? rest[at - 1].queueOrder : nil, at < rest.count ? rest[at].queueOrder : nil) {
    case let (before?, after?): return (before + after) / 2
    case let (before?, nil): return before + 1
    case let (nil, after?): return after - 1
    case (nil, nil): return 0
    }
}
struct QuickIdea: Equatable {
    let title: String
    let series: String?
}

func parseIdeaText(_ text: String) -> QuickIdea? {
    var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    var series: String?
    if let i = words.lastIndex(where: { $0.hasPrefix("#") && $0.count > 1 }) {
        series = String(words.remove(at: i).dropFirst())
    }
    let title = words.joined(separator: " ")
    return title.isEmpty ? nil : QuickIdea(title: title, series: series)
}

func contentSeriesMatch(_ name: String, in series: [ContentSeries]) -> ContentSeries? {
    let key = name.lowercased()
    let live = series.filter { !$0.archived }
    return live.first { $0.name.lowercased() == key } ?? live.first { $0.name.lowercased().hasPrefix(key) }
}

/// The series a typed `#name` goes to: a live one it matches, else an archived one of that name (any case), brought back.
/// Nil means a new series.
func contentSeriesFor(_ name: String, in series: [ContentSeries]) -> ContentSeries? {
    if let live = contentSeriesMatch(name, in: series) { return live }
    let key = name.lowercased()
    return series.first { $0.archived && $0.name.lowercased() == key }.map { var s = $0; s.archived = false; return s }
}

/// Whether another series, archived or not, already has this name (any case): a rename to it is refused.
func contentSeriesNameTaken(_ name: String, by id: String, in series: [ContentSeries]) -> Bool {
    let key = name.lowercased()
    return series.contains { $0.id != id && $0.name.lowercased() == key }
}

/// What a one-line field (an idea's note, a posted reel's link) saves: on one line, trimmed, nil when empty.
func contentFieldText(_ text: String) -> String? {
    let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    return line.isEmpty ? nil : line
}

private let dayTextFormatter = DateFormatter()

func contentDayText(_ day: String, format: String, calendar: Calendar) -> String {
    dayTextFormatter.locale = calendar.locale ?? .current
    dayTextFormatter.calendar = calendar
    dayTextFormatter.timeZone = calendar.timeZone
    dayTextFormatter.dateFormat = format
    return dayTextFormatter.string(from: Date(timeIntervalSince1970: dayStart(day, calendar: calendar)))
}

func contentWeekdayName(_ day: String, calendar: Calendar) -> String { contentDayText(day, format: "EEEE", calendar: calendar) }

/// What a late step says: `late, from Wed`.
func contentLateText(from day: String, calendar: Calendar) -> String { "late, from " + contentDayText(day, format: "EEE", calendar: calendar) }
