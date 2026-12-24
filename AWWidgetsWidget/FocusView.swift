import SwiftUI
import WidgetKit

/// Shared layout for the overview and focused categories.
struct FocusView: View {
    let family: WidgetFamily
    let root: String?
    let snapshot: CategorySnapshot
    let selectionKey: String
    let focusTarget: String?

    private var color: Color {
        guard let root else { return .teal }
        return Color(hex: snapshot.focusColor ?? CategoryPalette.color(for: [root]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 6 : 5) {
            HStack(spacing: 5) {
                if root != nil {
                    Circle().fill(color).frame(width: 8, height: 8)
                } else if family != .systemSmall {
                    Image(systemName: "chart.bar.fill")
                        .symbolRenderingMode(.multicolor)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                Text(root ?? (family == .systemSmall ? "All" : "All Categories"))
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Group {
                    if family == .systemSmall {
                        Text(snapshot.fetchedAt, style: .time)
                    } else {
                        Text("Updated \(snapshot.fetchedAt, style: .time)")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                RefreshCategoriesButton()
            }
            if family != .systemSmall { controls }
            if family == .systemMedium {
                HStack(spacing: 8) {
                    headline.frame(width: 90, alignment: .leading)
                    chart
                }
            } else {
                headline
                chart
            }
            if family == .systemLarge {
                breakdown
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                option("All", label: "All Categories", choice: "all", selected: root == nil)
                option("Focus", label: focusTarget ?? "Focus", choice: "focus:" + (focusTarget ?? ""), selected: root != nil)
                    .disabled(focusTarget == nil)
            }
            .frame(maxWidth: 118)
            .padding(2)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            HStack(spacing: 0) {
                ForEach(TimeRange.allCases) { range in
                    option(range.abbreviation, label: range.displayName, choice: range.rawValue,
                           selected: range == snapshot.timeRange)
                }
            }
            .padding(2)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private func option(_ title: String, label: String, choice: String, selected: Bool) -> some View {
        Button(intent: SelectWidgetViewIntent(key: selectionKey, choice: choice)) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 21)
                .fixedSize(horizontal: false, vertical: true)
                .background(.primary.opacity(selected ? 0.19 : 0), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var breakdown: some View {
        if snapshot.categories.isEmpty {
            Text("No activity").font(.caption).foregroundStyle(.secondary)
        } else {
            Divider()
            ForEach(snapshot.categories.prefix(5)) { category in
                WidgetCategoryRow(category: category, total: snapshot.totalSeconds)
            }
        }
    }

    private var dateRange: String {
        let format = Date.FormatStyle.dateTime.month(.twoDigits).day(.twoDigits)
        let start = snapshot.periodStart.formatted(format)
        guard snapshot.timeRange == .week || snapshot.timeRange == .lastSevenDays,
              let last = snapshot.daily.last(where: { $0.seconds != nil }),
              last.date != snapshot.periodStart else { return start }
        return "\(start) – \(last.date.formatted(format))"
    }

    private var headline: some View {
        let total = Text(DurationFormat.short(snapshot.totalSeconds))
            .font(.title2.bold().monospacedDigit())
        let period = Text(family == .systemSmall ? snapshot.timeRange.abbreviation : dateRange)
            .font(.caption).foregroundStyle(.secondary)

        return Group {
            if family == .systemMedium {
                VStack(alignment: .leading, spacing: 4) {
                    period
                    total
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    total
                    Spacer(minLength: 4)
                    period
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
    }

    @ViewBuilder
    private var chart: some View {
        if snapshot.timeRange.isSingleDay {
            HourlyChart(snapshot: snapshot, color: color, compact: family == .systemSmall)
        } else {
            let peak = snapshot.daily.compactMap(\.seconds).max() ?? 0
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(snapshot.daily.indices, id: \.self) { index in
                    column(index, peak: peak)
                }
            }
        }
    }

    private func column(_ index: Int, peak: Double) -> some View {
        let day = snapshot.daily[index]
        let today = day.date == snapshot.daily.last(where: { $0.seconds != nil })?.date
        let future = day.seconds == nil
        let seconds = day.seconds ?? 0
        let minutes = Int(seconds.rounded()) / 60
        return VStack(spacing: 3) {
            if family != .systemSmall {
                Text(future ? "–" : String(format: "%d:%02d", minutes / 60, minutes % 60))
                    .font(.system(size: family == .systemMedium ? 9 : 11).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            ActivityBar(seconds: seconds, maximum: peak, segments: snapshot.stack(at: index),
                        color: color.opacity(today ? 1 : 0.55), widthRatio: 0.72)
            Text(day.date, format: .dateTime.weekday(family == .systemSmall ? .narrow : .abbreviated))
                .font(.caption2.weight(today ? .bold : .regular))
                .lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(today ? .primary : .secondary)
        }
        .opacity(future ? 0.45 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(day.date, format: .dateTime.month().day().weekday()))
        .accessibilityValue(future ? "Upcoming" : DurationFormat.short(seconds))
    }
}

/// Scale the whole column once so tiny segments never inflate its total height.
private struct ActivityBar: View {
    let seconds: Double
    let maximum: Double
    let segments: [CategoryDuration]
    let color: Color
    var widthRatio: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            if seconds > 0 && maximum > 0 {
                let height = max(2, proxy.size.height * seconds / maximum)
                VStack(spacing: 0) {
                    if segments.isEmpty {
                        color
                    } else {
                        ForEach(segments.reversed()) { segment in
                            let segmentHeight = height * segment.seconds / seconds
                            segment.color
                                .frame(height: segmentHeight)
                                .overlay(alignment: .bottom) {
                                    // Adjacent categories can share the same configured color.
                                    if segment.id != segments.first?.id && segmentHeight >= 2 {
                                        Rectangle().fill(.primary.opacity(0.32)).frame(height: 0.5)
                                    }
                                }
                        }
                    }
                }
                .frame(width: proxy.size.width * widthRatio, height: height)
                .clipShape(RoundedRectangle(cornerRadius: widthRatio == 1 ? 2 : 3))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
    }
}

private struct HourlyChart: View {
    let snapshot: CategorySnapshot
    let color: Color
    let compact: Bool

    private func label(_ index: Int) -> String {
        let start = Calendar.current.dateComponents([.hour, .minute], from: snapshot.periodStart)
        let hour = ((start.hour ?? 0) + index) % 24
        let minute = start.minute ?? 0
        return minute == 0 ? String(format: "%02d", hour) : String(format: "%02d:%02d", hour, minute)
    }

    var body: some View {
        let values = snapshot.hourly
        let maximum = max(3600, values.compactMap { $0 }.max() ?? 0)
        let step = compact ? 6 : 4
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                ZStack {
                    VStack(spacing: 0) {
                        Divider()
                        Spacer()
                        Divider()
                        Spacer()
                        Divider()
                    }
                    HStack(alignment: .bottom, spacing: compact ? 1 : 2) {
                        ForEach(values.indices, id: \.self) { index in
                            let seconds = values[index] ?? 0
                            ActivityBar(seconds: seconds, maximum: maximum,
                                        segments: snapshot.stack(at: index), color: color)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(label(index))
                            .accessibilityValue(values[index] == nil ? "No measurement" : DurationFormat.short(seconds))
                        }
                    }
                }
                if !compact {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Int(maximum / 60))m")
                        Spacer()
                        Text("\(Int(maximum / 120))m")
                        Spacer()
                        Text("0")
                    }
                    .frame(width: 30, alignment: .trailing)
                }
            }
            HStack(spacing: 0) {
                ForEach(0..<(24 / step), id: \.self) { tick in
                    Text(label(tick * step))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.trailing, compact ? 0 : 34)
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.65)
    }
}
