import Foundation

/// The 04:00 that starts the day `t` falls in (work at 01:30 belongs to the evening before).
private func dayStartDate(_ t: Double, calendar: Calendar) -> Date {
    let date = Date(timeIntervalSince1970: t)
    let start = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: date)!
    return start > date ? calendar.date(byAdding: .day, value: -1, to: start)! : start
}

/// "yyyy-MM-dd" of the day `t` falls in, where a day runs from 04:00 to the next 04:00.
func dayKey(_ t: Double, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: dayStartDate(t, calendar: calendar))
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
}

/// The 04:00 that starts the day `day` ("yyyy-MM-dd").
func dayStart(_ day: String, calendar: Calendar) -> Double {
    let p = day.split(separator: "-").compactMap { Int($0) }
    let c = DateComponents(year: p[0], month: p[1], day: p[2], hour: 4)
    return calendar.date(from: c)!.timeIntervalSince1970
}
