import SwiftUI

/// What he picked for a task's deadline: nothing yet, a day, or Ongoing.
public enum DeadlineChoice: Equatable, Sendable {
    case none
    case date(Int)
    case ongoing

    public init(_ c: BoardCard) {
        if let d = c.deadline { self = .date(d) } else { self = c.ongoing || c.state == .ongoing ? .ongoing : .none }
    }
}

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private let dayFormat: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "d MMM"
    return f
}()

/// The local calendar day `date` falls on, as whole days since 1970-01-01 (core's unit for deadlines).
public func localDay(_ date: Date, calendar: Calendar = .current) -> Int {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    let midnight = utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day)) ?? date
    return Int((midnight.timeIntervalSince1970 / 86400).rounded(.down))
}

/// Local midnight of a day number, for a date picker.
public func dateOf(day: Int, calendar: Calendar = .current) -> Date {
    let c = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(day) * 86400))
    return calendar.date(from: c) ?? Date(timeIntervalSince1970: Double(day) * 86400)
}

/// A day number as "4 Jan".
func dayLabel(_ day: Int) -> String { dayFormat.string(from: Date(timeIntervalSince1970: Double(day) * 86400)) }

/// A card's deadline in plain words: "Overdue by 2 days", "Due today", "Due tomorrow", "Due in 3 days", "Due 4 Jan",
/// "Ongoing" or "Needs a deadline". A finished task is never overdue: it shows its date.
public func deadlineLine(_ c: BoardCard, today: Int) -> String {
    guard let d = c.deadline else { return c.ongoing || c.state == .ongoing ? "Ongoing" : "Needs a deadline" }
    if c.done { return "Due \(dayLabel(d))" }
    let n = d - today
    switch n {
    case ..<0: return "Overdue by \(-n) \(n == -1 ? "day" : "days")"
    case 0: return "Due today"
    case 1: return "Due tomorrow"
    case 2...6: return "Due in \(n) days"
    default: return "Due \(dayLabel(d))"
    }
}

/// Red once a deadline has passed, orange while it is at most 3 days away; only on open tasks with a date.
public func deadlineTone(_ c: BoardCard, today: Int) -> Tone? {
    guard !c.done, let d = c.deadline else { return nil }
    return d < today ? .red : d - today <= 3 ? .orange : nil
}

/// The days a deadline may be set to: today up to a year out. A deadline already past (`current`) stays inside the
/// range, so the calendar never moves it to today on its own.
public func deadlineChoices(today: Int, current: Int? = nil) -> (min: Int, max: Int) {
    (min(today, current ?? today), today + 366)
}

/// What to send for a deadline he picked: nothing when he picked nothing or what the task already has.
func deadlineFields(_ choice: DeadlineChoice, was task: BoardCard) -> [String: Any]? {
    guard choice != DeadlineChoice(task) else { return nil }
    switch choice {
    case .none: return nil
    case .ongoing: return ["ongoing": true, "deadline": NSNull()]
    case .date(let d): return ["deadline": d, "ongoing": false]
    }
}

/// A new task needs a title and a date or Ongoing.
public func canCreate(title: String, deadline: DeadlineChoice) -> Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && deadline != .none
}

extension Tone {
    var color: Color { self == .red ? .red : .orange }
}

/// The first day of the month `day` is in, `months` later.
func monthStart(_ day: Int, adding months: Int = 0) -> Int {
    let c = utc.dateComponents([.year, .month], from: Date(timeIntervalSince1970: Double(day) * 86400))
    let d = utc.date(from: DateComponents(year: c.year, month: (c.month ?? 1) + months, day: 1)) ?? Date(timeIntervalSince1970: Double(day) * 86400)
    return Int((d.timeIntervalSince1970 / 86400).rounded(.down))
}

/// A month's weeks as day numbers, from `firstWeekday` (1 is Sunday); nil where a week reaches outside the month.
func monthWeeks(_ start: Int, firstWeekday: Int) -> [[Int?]] {
    let count = monthStart(start, adding: 1) - start
    let weekday = ((start + 4) % 7 + 7) % 7 // 1970-01-01 was a Thursday; 0 is Sunday
    let lead = (weekday - (firstWeekday - 1) + 7) % 7
    let cells = (0..<((lead + count + 6) / 7 * 7)).map { i in i >= lead && i < lead + count ? start + i - lead : nil }
    return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
}

/// One month as wide as the space it is given (the system's calendar has one small size), its arrows stopping at the
/// range's ends. Nothing is marked until a day is picked; today has a ring.
private struct MonthGrid: View {
    let picked: Int?
    let today: Int
    let range: ClosedRange<Int>
    let pick: (Int) -> Void
    @State private var month: Int

    init(picked: Int?, today: Int, range: ClosedRange<Int>, pick: @escaping (Int) -> Void) {
        self.picked = picked; self.today = today; self.range = range; self.pick = pick
        _month = State(initialValue: monthStart(picked ?? today))
    }

    private static let name: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return f
    }()

    var body: some View {
        let first = Calendar.current.firstWeekday
        let names = Calendar.current.shortStandaloneWeekdaySymbols
        VStack(spacing: 6) {
            HStack {
                Text(Self.name.string(from: Date(timeIntervalSince1970: Double(month) * 86400))).font(.system(size: 13, weight: .semibold))
                Spacer()
                step("chevron.left", -1, "Earlier month").disabled(month <= range.lowerBound)
                step("chevron.right", 1, "Later month").disabled(monthStart(month, adding: 1) > range.upperBound)
            }
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(names[(first - 1 + i) % 7]).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
                }
            }
            // Always six rows tall, so the popup keeps its size from month to month.
            VStack(spacing: 2) {
                let weeks = monthWeeks(month, firstWeekday: first)
                ForEach(0..<6, id: \.self) { w in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { i in
                            if w < weeks.count, let day = weeks[w][i] { cell(day) } else { Color.clear.frame(maxWidth: .infinity).frame(height: 28) }
                        }
                    }
                }
            }
        }
        .onChange(of: picked) { if let picked { month = monthStart(picked) } }
    }

    private func step(_ symbol: String, _ by: Int, _ help: String) -> some View {
        Button { month = monthStart(month, adding: by) } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }

    private func cell(_ day: Int) -> some View {
        let on = day == picked
        let inRange = range.contains(day)
        return Button { pick(day) } label: {
            Text("\(day - month + 1)").font(.system(size: 12.5, weight: on || day == today ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(on ? AnyShapeStyle(.white) : inRange ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                .frame(width: 28, height: 28)
                .background { if on { Circle().fill(Color.accentColor) } else if day == today { Circle().strokeBorder(Color.accentColor.opacity(0.7)) } }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!inRange)
        .accessibilityLabel(dayLabel(day)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Quick picks (Today, Tomorrow, Next week, Ongoing) over a calendar that stops a year out.
public struct DeadlinePicker: View {
    @Binding var choice: DeadlineChoice
    let today: Int
    /// The day the picker opened on, when it was set; kept in range even when it has passed.
    private let opened: Int?

    public init(choice: Binding<DeadlineChoice>, today: Int) {
        _choice = choice
        self.today = today
        if case .date(let d) = choice.wrappedValue { opened = d } else { opened = nil }
    }

    public var body: some View {
        let range = deadlineChoices(today: today, current: opened)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                chip("Today", .date(today))
                chip("Tomorrow", .date(today + 1))
                chip("Next week", .date(today + 7))
                chip("Ongoing", .ongoing, icon: "infinity")
            }
            MonthGrid(picked: picked, today: today, range: range.min...range.max) { choice = .date($0) }
            Group {
                switch choice {
                case .none: Text("Pick a date or Ongoing")
                case .ongoing: Text("No end date")
                case .date(let d): Text(deadlineLine(BoardCard(id: "", deadline: d, state: .dated), today: today))
                }
            }
            .note()
        }
    }

    private var picked: Int? { if case .date(let d) = choice { d } else { nil } }

    private func chip(_ title: String, _ value: DeadlineChoice, icon: String? = nil) -> some View {
        let on = choice == value
        return Button { choice = value } label: {
            HStack(spacing: 3) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(title)
            }
            .lineLimit(1)
            .fixedSize()
            .font(.system(size: 12, weight: on ? .semibold : .regular))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(on ? Color.accentColor : .primary)
            .background(on ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
