import Foundation
import SwiftUI

// MARK: - Day boundaries (ActivityWatch settings)

/// Mirrors aw-webui settings `startOfDay` / `startOfWeek` (defaults match the web UI).
struct DaySettings: Codable, Sendable, Equatable {
    /// `"HH:mm"` offset from midnight, e.g. `"04:00"`.
    var startOfDay: String
    /// `"Monday"` or `"Sunday"` (anything else treated as Sunday/local week).
    var startOfWeek: String

    static let awDefaults = DaySettings(startOfDay: "04:00", startOfWeek: "Monday")

    var startOfDayComponents: (hour: Int, minute: Int) {
        let parts = startOfDay.split(separator: ":")
        let hour = parts.first.flatMap { Int($0) } ?? 0
        let minute = parts.dropFirst().first.flatMap { Int($0) } ?? 0
        return (max(0, min(23, hour)), max(0, min(59, minute)))
    }

    /// Whether weeks start on Monday (AW `isoWeek`) vs Sunday (`week`).
    var weekStartsOnMonday: Bool {
        startOfWeek.lowercased().hasPrefix("mon")
    }
}

// MARK: - Time range

enum TimeRange: String, CaseIterable, Identifiable, Codable, Sendable {
    case today
    case yesterday
    case week
    case lastSevenDays

    var id: String { rawValue }
    var isSingleDay: Bool { self == .today || self == .yesterday }

    var abbreviation: String {
        switch self {
        case .today: return "T"
        case .yesterday: return "Y"
        case .week: return "W"
        case .lastSevenDays: return "7D"
        }
    }

    var displayName: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .week: return "Week"
        case .lastSevenDays: return "7-days"
        }
    }

    /// Local period as start...end for the AW query API, using the user's day/week settings.
    ///
    /// Matches aw-webui `get_today_with_offset` / `get_day_start_with_offset`: a non-zero
    /// `startOfDay` (e.g. `04:00`) means hours before that offset still count as the previous day.
    func period(
        now: Date = Date(),
        calendar: Calendar = .current,
        daySettings: DaySettings = .awDefaults
    ) -> (start: Date, end: Date) {
        let days = Self.lastSevenDays(now: now, calendar: calendar, daySettings: daySettings)
        switch self {
        case .today: return (days[6].start, now)
        case .yesterday: return (days[5].start, days[6].start)
        case .week:
            let firstWeekday = daySettings.weekStartsOnMonday ? 2 : 1
            let weekday = calendar.component(.weekday, from: days[6].start)
            return (days[6 - (weekday - firstWeekday + 7) % 7].start, now)
        case .lastSevenDays: return (days[0].start, now)
        }
    }

    /// Recompute the local boundary for each day, including 23/25-hour DST days.
    static func lastSevenDays(
        now: Date,
        calendar: Calendar = .current,
        daySettings: DaySettings
    ) -> [DateInterval] {
        let (hour, minute) = daySettings.startOfDayComponents
        func boundary(_ date: Date) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)
                ?? calendar.startOfDay(for: date)
        }
        let offset = now < boundary(now) ? -1 : 0
        let starts = (-6...0).map { index in
            boundary(calendar.date(byAdding: .day, value: index + offset, to: now) ?? now)
        }
        return zip(starts, starts.dropFirst() + [now]).map { DateInterval(start: $0, end: $1) }
    }
}

// MARK: - AW settings category

struct AWCategoryClass: Codable, Sendable, Identifiable {
    let id: Int?
    let name: [String]
    let rule: AWRule
    let data: AWCategoryData?

    var label: String { name.joined(separator: " › ") }
    var colorHex: String? { data?.color }
}

struct AWRule: Codable, Sendable {
    let type: String
    let regex: String?
    let ignore_case: Bool?
}

struct AWCategoryData: Codable, Sendable {
    let color: String?
    let score: AWScore?

    enum AWScore: Codable, Sendable {
        case int(Int)
        case string(String)

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let i = try? c.decode(Int.self) {
                self = .int(i)
            } else if let s = try? c.decode(String.self) {
                self = .string(s)
            } else {
                self = .string("")
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .int(let i): try c.encode(i)
            case .string(let s): try c.encode(s)
            }
        }
    }
}

// MARK: - Snapshot for widgets / UI

struct CategoryDuration: Codable, Identifiable, Sendable, Hashable {
    var id: String { path.joined(separator: "/") }
    let path: [String]
    let seconds: Double
    let colorHex: String?

    var label: String {
        path.last ?? path.joined(separator: " › ")
    }

    var fullLabel: String {
        path.joined(separator: " › ")
    }

    var color: Color {
        Color(hex: colorHex ?? CategoryPalette.color(for: path))
    }
}

struct DailyDuration: Codable, Sendable, Identifiable {
    let date: Date
    /// Future days have no measurement. An elapsed day can have zero activity.
    let seconds: Double?
    var id: Date { date }
}

/// Cache the unfiltered breakdown so a category change needs no new server query.
struct CategoryReport: Codable, Sendable {
    struct Slice: Codable, Sendable {
        let start: Date
        let categories: [CategoryDuration]
    }

    struct Day: Codable, Sendable {
        let interval: DateInterval
        let slices: [Slice]

        /// Only today and yesterday need hourly detail. Clip the current hour to now.
        static func periods(in day: DateInterval, hourly: Bool) -> [DateInterval] {
            var periods: [DateInterval] = []
            var start = day.start
            while day.end.timeIntervalSince(start) >= 0.001 {
                let end = hourly ? min(start.addingTimeInterval(3600), day.end) : day.end
                periods.append(DateInterval(start: start, end: end))
                start = end
            }
            return periods
        }
    }

    let hostname: String
    let fetchedAt: Date
    let settings: DaySettings
    let roots: [String]
    var colors: [String: String]
    let days: [Day]
    var settingsRevision: UUID?

    func snapshot(range: TimeRange, focus: String?, calendar: Calendar = .current) -> CategorySnapshot {
        let period = range.period(now: fetchedAt, calendar: calendar, daySettings: settings)
        // A skipped local boundary can resolve to a later hour than the configured one.
        let startHour = calendar.component(.hour, from: period.start)
        var totals: [[String]: Double] = [:]
        var daily: [DailyDuration] = []
        var hourly = range.isSingleDay ? Array<Double?>(repeating: nil, count: 24) : []
        // Overview groups by root. Focus groups by immediate child and keeps
        // time assigned directly to the root in a separate segment.
        var segments = Array(repeating: [String: Double](), count: range.isSingleDay ? 24 : 7)
        for day in days {
            if range == .week && day.interval.start < period.start { continue }
            if range.isSingleDay && day.interval.start != period.start { continue }
            var seconds = 0.0
            for slice in day.slices {
                var index = daily.count
                if range.isSingleDay {
                    // Merge repeated wall-clock hours and leave skipped hours empty.
                    let hour = calendar.component(.hour, from: slice.start)
                    index = (hour - startHour + 24) % 24
                }
                var subtotal = 0.0
                for category in slice.categories {
                    let root = category.path.first ?? "Uncategorized"
                    if let focus, root != focus { continue }
                    let path = focus == nil ? [root] : Array(category.path.prefix(2))
                    totals[path, default: 0] += category.seconds
                    segments[index][path.joined(separator: "/"), default: 0] += category.seconds
                    subtotal += category.seconds
                }
                if range.isSingleDay {
                    hourly[index] = (hourly[index] ?? 0) + subtotal
                }
                seconds += subtotal
            }
            daily.append(DailyDuration(date: day.interval.start, seconds: seconds))
        }
        if range == .week {
            // Preserve weekday positions without pulling previous-week data into the chart.
            for index in daily.count..<7 {
                if let date = calendar.date(byAdding: .day, value: index, to: period.start) {
                    daily.append(DailyDuration(date: date, seconds: nil))
                }
            }
        }
        var categories: [CategoryDuration] = totals.map { path, seconds in
            CategoryDuration(path: path, seconds: seconds, colorHex: colors[path.joined(separator: "/")])
        }
        categories.sort { $0.seconds == $1.seconds ? $0.id < $1.id : $0.seconds > $1.seconds }
        return CategorySnapshot(
            fetchedAt: fetchedAt, timeRange: range, periodStart: period.start, periodEnd: period.end,
            totalSeconds: categories.reduce(0) { $0 + $1.seconds }, categories: categories,
            serverHostname: hostname, errorMessage: nil, daily: daily, hourly: hourly,
            segments: segments, focusColor: focus.flatMap { colors[$0] }
        )
    }
}

struct CategorySnapshot: Codable, Sendable {
    let fetchedAt: Date
    let timeRange: TimeRange
    let periodStart: Date
    let periodEnd: Date
    let totalSeconds: Double
    let categories: [CategoryDuration]
    let serverHostname: String?
    let errorMessage: String?
    var daily: [DailyDuration] = []
    var hourly: [Double?] = []
    var segments: [[String: Double]] = []
    var focusColor: String?

    var baseCategory: String?

    /// Segments are ordered bottom to top, independently of the ranked list.
    func stack(at index: Int) -> [CategoryDuration] {
        guard segments.indices.contains(index) else { return [] }
        let values = segments[index]
        var stack = categories.compactMap { category -> CategoryDuration? in
            guard let seconds = values[category.id], seconds > 0 else { return nil }
            return CategoryDuration(path: category.path, seconds: seconds, colorHex: category.colorHex)
        }
        if let baseCategory, let index = stack.firstIndex(where: { $0.path == [baseCategory] }), index > 0 {
            let base = stack.remove(at: index)
            stack.insert(base, at: 0)
        }
        return stack
    }

    static let empty = CategorySnapshot(
        fetchedAt: .distantPast,
        timeRange: .today,
        periodStart: .distantPast,
        periodEnd: .distantPast,
        totalSeconds: 0,
        categories: [],
        serverHostname: nil,
        errorMessage: nil
    )

    func withError(_ message: String?) -> CategorySnapshot {
        CategorySnapshot(
            fetchedAt: fetchedAt,
            timeRange: timeRange,
            periodStart: periodStart,
            periodEnd: periodEnd,
            totalSeconds: totalSeconds,
            categories: categories,
            serverHostname: serverHostname,
            errorMessage: message,
            daily: daily,
            hourly: hourly,
            segments: segments,
            focusColor: focusColor, baseCategory: baseCategory
        )
    }
}

// MARK: - Formatting

enum DurationFormat {
    static func short(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        if h > 0 {
            return String(format: "%dh %02dm", h, m)
        }
        return String(format: "%dm", m)
    }

    static func compact(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m" }
        return "<1m"
    }
}

// MARK: - Colors

enum CategoryPalette {
    private static let defaults: [String: String] = [
        "Work": "#34C759",
        "Media": "#FF3B30",
        "Comms": "#5AC8FA",
        "Learning": "#7B64FF",
        "Finance": "#AB149E",
        "Uncategorized": "#8E8E93",
    ]

    static func color(for path: [String]) -> String {
        if path.count == 1, let root = path.first, let hex = defaults[root] {
            return hex
        }
        // Stable hash-ish color from path
        let hash = path.joined().utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let hues: [String] = ["#FF9500", "#FF2D55", "#5856D6", "#007AFF", "#32ADE6", "#30B0C7", "#34C759"]
        return hues[Int(hash.magnitude % UInt(hues.count))]
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b: Double
        switch cleaned.count {
        case 3:
            r = Double((value >> 8) & 0xF) / 15
            g = Double((value >> 4) & 0xF) / 15
            b = Double(value & 0xF) / 15
        case 6:
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        default:
            r = 0.5; g = 0.5; b = 0.5
        }
        self.init(red: r, green: g, blue: b)
    }
}
