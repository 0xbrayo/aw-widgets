import WidgetKit
import SwiftUI
import AppIntents
import AppKit
import OSLog

// MARK: - Configuration

struct CategoryWidgetConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Screen Time by Category"
    static var description = IntentDescription("Click ↻ on the widget to refresh categories and colors.")

    // Keep values primitive so locally signed builds can restore them without
    // resolving an AppEntity or AppEnum through the system's intent registry.
    @Parameter(title: "Focus Category", optionsProvider: CategoryOptions())
    var category: String?

    @Parameter(title: "Time Range", optionsProvider: RangeOptions())
    var timeRange: String?

    @Parameter(title: "Exclude AFK Time", default: true)
    var excludeAFK: Bool

    @Parameter(title: "Widget Slot", description: "Choose a different slot for identical copies.",
               optionsProvider: WidgetSlotOptions())
    var slot: String?

    var selectedRange: TimeRange {
        // Existing widgets may store a raw value or a previous display label.
        switch timeRange {
        case "This Week": return .week
        case "Last 7 Days": return .lastSevenDays
        default:
            return timeRange.flatMap(TimeRange.init(rawValue:))
                ?? TimeRange.allCases.first { $0.displayName == timeRange }
                ?? .today
        }
    }

    var root: String? { category == "All Categories" ? nil : category }
}

// WidgetKit doesn't expose an instance identifier in TimelineProviderContext.
// WidgetKit may reevaluate defaultResult on each reload. Keep Automatic stable
// and allow identical copies to opt into distinct slots in Edit Widget.
struct WidgetSlotOptions: DynamicOptionsProvider {
    func defaultResult() async -> String? { "Automatic" }

    func results() async throws -> [String] {
        ["Automatic"] + (1...20).map { "Slot \($0)" }
    }
}

struct WidgetSelection {
    let key: String
    let range: TimeRange
    let focus: String?
    let lastFocus: String?

    init(_ configuration: CategoryWidgetConfiguration, family: WidgetFamily,
         defaults: UserDefaults = .standard, preview: Bool = false) {
        let category = configuration.root
        let initialRange = configuration.selectedRange
        let automatic = "\(configuration.excludeAFK).\(initialRange.rawValue).\(category ?? "")"
        let slot = configuration.slot.flatMap { $0 == "Automatic" ? nil : $0 }
        key = "selection.\(family.rawValue).\(slot ?? automatic)"
        let saved = preview ? nil : defaults.dictionary(forKey: key) as? [String: String]
        let editable = family != .systemSmall
        let sameRange = saved?["initialRange"] == initialRange.rawValue
        range = editable && sameRange ? saved?["range"].flatMap(TimeRange.init(rawValue:)) ?? initialRange : initialRange
        let sameCategory = saved?["initialCategory"] == (category ?? "")
        let previous = saved?["lastFocus"]
        let remembered = category ?? previous
        lastFocus = remembered
        if editable && sameCategory, let mode = saved?["mode"] {
            focus = mode == "focus" ? remembered : nil
        } else {
            focus = category
        }

        guard !preview else { return }
        var state = saved ?? [:]
        if !sameRange { state["range"] = nil }
        if !sameCategory { state["mode"] = nil }
        state["initialRange"] = initialRange.rawValue
        state["initialCategory"] = category ?? ""
        state["lastFocus"] = remembered
        if state != saved { defaults.set(state, forKey: key) }
    }

    static func select(_ choice: String, for key: String, defaults: UserDefaults = .standard) {
        var state = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        if TimeRange(rawValue: choice) != nil {
            state["range"] = choice
        } else if choice == "all" {
            state["mode"] = "all"
        } else if choice.hasPrefix("focus:") {
            state["mode"] = "focus"
            state["lastFocus"] = String(choice.dropFirst("focus:".count))
        }
        defaults.set(state, forKey: key)
    }
}

struct SelectWidgetViewIntent: AppIntent {
    static var title: LocalizedStringResource = "Change Widget View"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Widget") var key: String
    @Parameter(title: "Selection") var choice: String

    init() {}

    init(key: String, choice: String) {
        self.key = key
        self.choice = choice
    }

    func perform() async throws -> some IntentResult {
        WidgetSelection.select(choice, for: key)
        return .result()
    }
}

struct RangeOptions: DynamicOptionsProvider {
    func defaultResult() async -> String? { "Today" }

    func results() async throws -> [String] {
        TimeRange.allCases.map(\.displayName)
    }
}

struct CategoryOptions: DynamicOptionsProvider {
    func defaultResult() async -> String? { "All Categories" }

    func results() async throws -> [String] {
        let names = try await SharedStore.shared.categoryNames()
        return ["All Categories"] + names
    }
}

struct RefreshCategoriesIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Categories and Colors"
    static var isDiscoverable: Bool { false }

    func perform() async throws -> some IntentResult {
        _ = try await SharedStore.shared.settings(forceRefresh: true)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct RefreshCategoriesButton: View {
    var body: some View {
        Button(intent: RefreshCategoriesIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.caption.bold())
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh categories and colors")
    }
}

// MARK: - Timeline

struct CategoryEntry: TimelineEntry {
    let date: Date
    let snapshot: CategorySnapshot
    let focus: String?
    var selectionKey = ""
    var focusTarget: String?
}

struct CategoryTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = CategoryEntry
    typealias Intent = CategoryWidgetConfiguration

    private let refreshInterval: TimeInterval = 5 * 60

    func placeholder(in context: Context) -> CategoryEntry {
        CategoryEntry(
            date: Date(),
            snapshot: .placeholder,
            focus: nil
        )
    }

    func snapshot(for configuration: CategoryWidgetConfiguration, in context: Context) async -> CategoryEntry {
        await entry(for: configuration, family: context.family, preview: context.isPreview)
    }

    func timeline(for configuration: CategoryWidgetConfiguration, in context: Context) async -> Timeline<CategoryEntry> {
        let current = await entry(for: configuration, family: context.family, preview: context.isPreview)
        let next = current.date.addingTimeInterval(refreshInterval)
        return Timeline(entries: [current], policy: .after(next))
    }

    func entry(for configuration: CategoryWidgetConfiguration, family: WidgetFamily,
               preview: Bool, store: SharedStore = .shared) async -> CategoryEntry {
        let selection = WidgetSelection(configuration, family: family, preview: preview)
        let range = selection.range
        let focus = selection.focus
        let excludeAFK = configuration.excludeAFK
        let now = Date()
        let report: CategoryReport?
        var errorMessage: String?
        if preview {
            // Browsing the widget gallery must never query or persist activity history.
            guard let cached = await store.cachedReport(excludeAFK: excludeAFK) else {
                return CategoryEntry(date: now, snapshot: .placeholder, focus: nil)
            }
            report = cached
        } else {
            do {
                report = try await store.report(excludeAFK: excludeAFK, maxAge: refreshInterval)
            } catch {
                report = await store.cachedReport(excludeAFK: excludeAFK)
                errorMessage = report == nil ? "Start ActivityWatch" : "Offline · Cached"
            }
        }

        var snapshot: CategorySnapshot
        let roots = report?.roots ?? []
        let lastFocus = selection.lastFocus.flatMap { roots.contains($0) ? $0 : nil }
        let target = lastFocus ?? roots.first { $0 == "Work" } ?? roots.first
        if let report, let focus, !report.roots.contains(focus) {
            snapshot = .empty.withError("Choose a new category")
        } else if let report {
            snapshot = report.snapshot(range: range, focus: focus).withError(errorMessage)
            if focus == nil { snapshot.baseCategory = lastFocus }
        } else {
            snapshot = .empty.withError(errorMessage)
        }
        Logger(subsystem: "com.0xbrayo.aw-widgets.widget", category: "Timeline")
            .notice("Report range=\(snapshot.timeRange.rawValue, privacy: .public) focused=\(focus != nil, privacy: .public) excludeAFK=\(excludeAFK, privacy: .public)")
        return CategoryEntry(date: now, snapshot: snapshot, focus: focus, selectionKey: selection.key, focusTarget: target)
    }
}

// MARK: - Widget

struct CategoryScreentimeWidget: Widget {
    let kind = "CategoryScreentimeWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: CategoryWidgetConfiguration.self,
            provider: CategoryTimelineProvider()
        ) { entry in
            CategoryWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(nsColor: .windowBackgroundColor)
                }
        }
        .configurationDisplayName("AW Categories")
        .description("Screen time on this Mac. Click ↻ on the widget to refresh categories and colors.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Views

struct CategoryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CategoryEntry

    var body: some View {
        let snapshot = entry.snapshot
        if let error = snapshot.errorMessage, snapshot.fetchedAt == .distantPast {
            HStack {
                Label(error, systemImage: "exclamationmark.circle").font(.caption)
                RefreshCategoriesButton()
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                if let error = snapshot.errorMessage {
                    Text(error).font(.caption2).foregroundStyle(.secondary)
                }
                FocusView(family: family, root: entry.focus, snapshot: snapshot,
                          selectionKey: entry.selectionKey, focusTarget: entry.focusTarget)
            }
        }
    }
}

struct WidgetCategoryRow: View {
    let category: CategoryDuration
    let total: Double

    private var pct: Int {
        guard total > 0 else { return 0 }
        return Int((category.seconds / total * 100).rounded())
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(category.color)
                .frame(width: 7, height: 7)
            Text(category.label)
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text("\(pct)%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 28, alignment: .trailing)
            Text(DurationFormat.compact(category.seconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }
}

// MARK: - Placeholder data

extension CategorySnapshot {
    static let placeholder: CategorySnapshot = {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        let samples: [[String: Double]] = [
            ["Work": 2400, "Comms": 600], ["Work": 3000],
            ["Work": 1500, "Media": 1200], ["Media": 900, "Comms": 600],
        ]
        var segments = Array(repeating: [String: Double](), count: 24)
        var totals: [String: Double] = [:]
        for (index, sample) in samples.enumerated() {
            segments[9 + index] = sample
            for (root, seconds) in sample { totals[root, default: 0] += seconds }
        }
        let categories = totals.map { CategoryDuration(path: [$0.key], seconds: $0.value, colorHex: nil) }
        return CategorySnapshot(
            fetchedAt: now, timeRange: .today, periodStart: start, periodEnd: now,
            totalSeconds: totals.values.reduce(0, +), categories: categories.sorted { $0.seconds > $1.seconds },
            serverHostname: "Mac", errorMessage: nil,
            hourly: segments.map { $0.values.reduce(0, +) }, segments: segments
        )
    }()
}
