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

/// Quick picks (Today, Tomorrow, Next week, Ongoing) over a calendar that stops a year out. The calendar is dimmed until
/// a day is picked, so nothing looks chosen before he chooses.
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
            DatePicker("", selection: Binding(
                get: { dateOf(day: picked ?? today) },
                set: { choice = .date(min(max(localDay($0), range.min), range.max)) }
            ), in: dateOf(day: range.min)...dateOf(day: range.max), displayedComponents: .date)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .opacity(picked == nil ? 0.55 : 1)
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
