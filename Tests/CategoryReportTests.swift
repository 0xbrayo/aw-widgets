import Foundation
import os

/// Run with make test. No live server, user settings or widget container required.
@main
struct CategoryReportTests {
    static func main() async throws {
        await testWidgetSelection()
        let configuration = CategoryWidgetConfiguration()
        let options = try await RangeOptions().results()
        precondition(options.count == TimeRange.allCases.count)
        for (range, option) in zip(TimeRange.allCases, options) {
            configuration.timeRange = range.rawValue
            precondition(configuration.selectedRange == range)
            configuration.timeRange = option
            precondition(configuration.selectedRange == range)
        }
        for label in ["week", "This Week", "Week"] {
            configuration.timeRange = label
            precondition(configuration.selectedRange == .week)
        }
        for label in ["lastSevenDays", "Last 7 Days", "7-days"] {
            configuration.timeRange = label
            precondition(configuration.selectedRange == .lastSevenDays)
        }
        configuration.category = "Work"
        configuration.excludeAFK = false
        precondition(configuration.root == "Work" && !configuration.excludeAFK)
        configuration.category = "All Categories"
        precondition(configuration.root == nil)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let settings = DaySettings(startOfDay: "04:00", startOfWeek: "Monday")
        func date(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour))!
        }

        // Tuesday after the spring clock change. A day starts at 4am local time.
        let now = date(10, 12)
        let intervals = TimeRange.lastSevenDays(now: now, calendar: calendar, daySettings: settings)
        precondition(intervals.count == 7 && intervals[3].duration == 23 * 3600)
        precondition(intervals.first?.start == date(4, 4) && intervals.last?.end == now)
        let early = TimeRange.week.period(now: date(9, 3), calendar: calendar, daySettings: settings)
        precondition(early.start == date(2, 4))
        let sunday = DaySettings(startOfDay: "04:00", startOfWeek: "Sunday")
        precondition(TimeRange.week.period(now: now, calendar: calendar, daySettings: sunday).start == date(8, 4))

        let days = intervals.enumerated().map { index, interval in
            let slice = CategoryReport.Slice(start: interval.start, categories: index == 0 ? [] : [
                CategoryDuration(path: ["Work"], seconds: 10, colorHex: nil),
                CategoryDuration(path: ["Work", "Code"], seconds: Double(index) / 2, colorHex: nil),
                CategoryDuration(path: ["Work", "Code", "Editor"], seconds: Double(index) / 2, colorHex: nil),
                CategoryDuration(path: ["Workout"], seconds: 30, colorHex: nil),
                CategoryDuration(path: ["Media", "Work"], seconds: 20, colorHex: nil),
            ])
            return CategoryReport.Day(interval: interval, slices: [slice])
        }
        let report = CategoryReport(hostname: "test", fetchedAt: now, settings: settings,
                                    roots: ["Work", "Workout", "Media"], colors: ["Work": "#123456", "Work/Code": "#abcdef"], days: days)
        func work(_ range: TimeRange) -> CategorySnapshot {
            report.snapshot(range: range, focus: "Work", calendar: calendar)
        }
        precondition(work(.today).totalSeconds == 16)
        precondition(work(.yesterday).totalSeconds == 15 && work(.yesterday).periodEnd == date(10, 4))
        precondition(work(.week).totalSeconds == 31 && work(.week).categories.count == 2)
        precondition(work(.lastSevenDays).totalSeconds == 81)
        precondition(work(.week).daily.map(\.seconds) == [15, 16, nil, nil, nil, nil, nil])
        precondition(work(.week).daily.first?.date == date(9, 4))
        precondition(work(.week).daily.last?.date == date(15, 4))
        precondition(work(.lastSevenDays).daily.map(\.seconds) == [0, 11, 12, 13, 14, 15, 16])
        precondition(work(.lastSevenDays).daily.last?.date == date(10, 4))
        for range in [TimeRange.week, .lastSevenDays] {
            precondition(work(range).daily.compactMap(\.seconds).reduce(0, +) == work(range).totalSeconds)
        }
        let overview = report.snapshot(range: .today, focus: nil, calendar: calendar)
        precondition(overview.totalSeconds == 66)
        precondition(overview.categories.map(\.label) == ["Workout", "Media", "Work"])
        precondition(overview.stack(at: 0).last?.seconds == 16)
        precondition(overview.stack(at: 0).last?.colorHex == "#123456")
        precondition(work(.today).categories.last?.colorHex == "#abcdef")
        precondition(work(.today).stack(at: 0).map(\.seconds) == [10, 6])
        precondition(work(.week).stack(at: 0).map(\.seconds) == [10, 5])
        precondition(work(.week).stack(at: 1).map(\.seconds) == [10, 6])
        var recolored = report
        recolored.colors["Work/Code"] = "#000000"
        let refreshed = recolored.snapshot(range: .today, focus: "Work", calendar: calendar)
        precondition(refreshed.stack(at: 0).last?.colorHex == "#000000")
        precondition(refreshed.categories.last?.colorHex == "#000000")
        precondition(refreshed.totalSeconds == work(.today).totalSeconds)
        precondition(refreshed.fetchedAt == work(.today).fetchedAt)
        for range in TimeRange.allCases {
            let snapshot = report.snapshot(range: range, focus: nil, calendar: calendar)
            var pinned = snapshot
            pinned.baseCategory = "Work"
            precondition(pinned.withError("Cached").baseCategory == "Work")
            precondition(pinned.categories.first?.label == "Workout")
            for index in snapshot.segments.indices where snapshot.segments[index]["Work"] != nil {
                precondition(pinned.stack(at: index).map(\.label) == ["Work", "Workout", "Media"])
            }
            let bars = range.isSingleDay ? snapshot.hourly : snapshot.daily.map(\.seconds)
            precondition(bars.count == snapshot.segments.count)
            for (index, seconds) in bars.enumerated() {
                precondition(snapshot.stack(at: index).reduce(0) { $0 + $1.seconds } == (seconds ?? 0))
            }
            for root in snapshot.categories {
                precondition(root.path.count == 1)
                precondition(snapshot.segments.reduce(0) { $0 + ($1[root.label] ?? 0) } == root.seconds)
            }
        }

        // Clip the partial hour, keep empty hours, and merge repeated DST slots.
        let partial = DateInterval(start: date(10, 4), duration: 5400)
        let slices = CategoryReport.Day.periods(in: partial, hourly: true)
        precondition(slices.map(\.duration) == [3600, 1800])
        precondition(CategoryReport.Day.periods(in: intervals[3], hourly: true).count == 23)
        // In Los Angeles, 02:00 does not exist on the spring transition day.
        let skipped = DaySettings(startOfDay: "02:00", startOfWeek: "Monday")
        let springDay = DateInterval(start: date(8, 3), end: date(8, 4))
        let activity = CategoryReport.Slice(start: springDay.start, categories: [
            CategoryDuration(path: ["Work"], seconds: 1800, colorHex: nil)
        ])
        let spring = CategoryReport(hostname: "test", fetchedAt: springDay.end, settings: skipped,
                                    roots: ["Work"], colors: [:],
                                    days: [.init(interval: springDay, slices: [activity])])
        let resolved = spring.snapshot(range: .today, focus: nil, calendar: calendar)
        precondition(resolved.periodStart == springDay.start)
        precondition(resolved.hourly[0] == 1800 && resolved.hourly[1] == nil)
        precondition(resolved.stack(at: 0).first?.seconds == 1800)

        let fall = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12))!
        let midnight = DaySettings(startOfDay: "00:00", startOfWeek: "Monday")
        let previous = TimeRange.yesterday.period(now: fall, calendar: calendar, daySettings: midnight)
        let interval = DateInterval(start: previous.start, end: previous.end)
        let repeated = CategoryReport.Day.periods(in: interval, hourly: true)
        precondition(repeated.count == 25)
        let hours = repeated.map { hour in
            CategoryReport.Slice(start: hour.start, categories: [
                CategoryDuration(path: ["Work", "Code"], seconds: 30, colorHex: nil),
                CategoryDuration(path: ["Other"], seconds: 60, colorHex: nil),
            ])
        }
        let fallReport = CategoryReport(hostname: "test", fetchedAt: fall, settings: midnight,
                                        roots: ["Work", "Other"], colors: [:],
                                        days: [.init(interval: interval, slices: hours)])
        let yesterday = fallReport.snapshot(range: .yesterday, focus: "Work", calendar: calendar)
        precondition(yesterday.hourly.count == 24 && yesterday.hourly[1] == 60)
        precondition(yesterday.totalSeconds == 750 && yesterday.categories.count == 1)
        precondition(yesterday.hourly.compactMap { $0 }.reduce(0, +) == yesterday.totalSeconds)
        precondition(work(.today).hourly[0] == 16 && work(.today).hourly[23] == nil)
        precondition(work(.week).hourly.isEmpty)

        let classes = #"[{"name":["Work"],"rule":{"type":"none"}},{"name":["Work","Code"],"rule":{"type":"none"}}]"#
        let value = try JSONDecoder().decode(AnyCodableJSON.self, from: Data(classes.utf8))
        let user = try AWUserSettings(from: ["classes": value])
        precondition(user.rootNames == ["Work"])
        try await testSettingsCache(user)
        try await testMissingClasses(user)
        // Avoid hanging the test runner if a regression joins the blocked request.
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            preconditionFailure("Timed out waiting for concurrent requests")
        }
        defer { timeout.cancel() }
        try await testForcedRefresh()
        try await testPreviewAndFreshCache(user)
        try await testReports(user, rollover: false)
        try await testReports(user, rollover: true)
        let all = AWClient.queryLines(host: "test", classes: user.classes, excludeAFK: false).joined()
        let active = AWClient.queryLines(host: "test", classes: user.classes, excludeAFK: true).joined()
        precondition(all.contains("aw-watcher-window_test") && !all.contains("afk"))
        precondition(active.contains("aw-watcher-afk_test") && active.contains("filter_period_intersect"))
        print("Category report tests passed")
    }

    private static func testWidgetSelection() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = CategoryWidgetConfiguration()
        let b = CategoryWidgetConfiguration()
        for configuration in [a, b] {
            configuration.slot = await WidgetSlotOptions().defaultResult()
            configuration.category = "Work"
            configuration.timeRange = "Week"
        }
        func reload(_ configuration: CategoryWidgetConfiguration) -> WidgetSelection {
            WidgetSelection(configuration, family: .systemLarge, defaults: UserDefaults(suiteName: suite)!)
        }
        let automatic = reload(a)
        a.slot = await WidgetSlotOptions().defaultResult()
        precondition(reload(a).key == automatic.key)
        a.excludeAFK = false
        precondition(reload(a).key != automatic.key)
        a.excludeAFK = true
        a.slot = "Slot 1"
        b.slot = "Slot 2"
        let first = reload(a)
        let second = reload(b)
        precondition(first.key != second.key)
        WidgetSelection.select("all", for: first.key, defaults: defaults)
        WidgetSelection.select("yesterday", for: first.key, defaults: defaults)
        WidgetSelection.select("lastSevenDays", for: second.key, defaults: defaults)
        precondition(reload(a).focus == nil && reload(a).lastFocus == "Work")
        precondition(reload(a).range == .yesterday)
        precondition(reload(b).focus == "Work" && reload(b).range == .lastSevenDays)
        let small = WidgetSelection(a, family: .systemSmall, defaults: defaults)
        precondition(small.focus == "Work" && small.range == .week)
        a.category = "All Categories"
        precondition(reload(a).lastFocus == "Work" && reload(a).range == .yesterday)
        WidgetSelection.select("focus:Work", for: first.key, defaults: defaults)
        a.timeRange = "Today"
        precondition(reload(a).focus == "Work" && reload(a).range == .today)
        a.category = "Media"
        precondition(reload(a).focus == "Media" && reload(a).lastFocus == "Media")
        precondition(TimeRange.allCases.map(\.abbreviation) == ["T", "Y", "W", "7D"])
    }

    private static func testMissingClasses(_ configured: AWUserSettings) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = try AWUserSettings(from: [:])
        let empty = try AWUserSettings(from: ["classes": .array([])])
        precondition(missing.classes.isEmpty && missing.classesMissing == true)
        precondition(empty.classes.isEmpty && empty.classesMissing == false)
        precondition((try? AWUserSettings(from: ["classes": .string("invalid")])) == nil)

        let first = SharedStore(settingsURL: url, fetchSettings: { missing })
        _ = try await first.settings()
        let next = SharedStore(settingsURL: url, fetchSettings: { configured })
        let detected = try await next.settings()
        precondition(detected.rootNames == ["Work"])
        let cleared = try await first.settings(forceRefresh: true)
        precondition(cleared.classes.isEmpty)
        let restored = try await next.settings()
        precondition(restored.rootNames == ["Work"])
    }

    private static func testForcedRefresh() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let saved = try AWUserSettings(from: [:])
        let background = try AWUserSettings(from: [:])
        let refreshed = try AWUserSettings(from: [:])
        try JSONEncoder().encode(saved).write(to: url)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let store = SharedStore(settingsURL: url, fetchSettings: {
            let count = calls.withLock { $0 += 1; return $0 }
            if count == 1 {
                started.continuation.finish()
                for await _ in release.stream {}
                return background
            }
            return refreshed
        })

        let slow = Task { try await store.settings() }
        for await _ in started.stream {}
        let forced = try await store.settings(forceRefresh: true)
        release.continuation.finish()
        let resumed = try await slow.value
        let disk = try JSONDecoder().decode(AWUserSettings.self, from: Data(contentsOf: url))
        precondition(calls.withLock { $0 } == 2)
        precondition(forced.revision == refreshed.revision && resumed.revision == refreshed.revision)
        precondition(disk.revision == refreshed.revision)
    }

    private static func testPreviewAndFreshCache(_ initial: AWUserSettings) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        let now = Date()
        let provider = CategoryTimelineProvider()
        let configuration = CategoryWidgetConfiguration()
        configuration.excludeAFK = true
        let previewStore = SharedStore(settingsURL: url, clock: { now },
            fetchReport: { _, _, _ in preconditionFailure("Preview fetched activity") },
            fetchSettings: { preconditionFailure("Preview fetched settings") })
        let sample = await provider.entry(for: configuration, family: .systemMedium, preview: true, store: previewStore)
        precondition(sample.snapshot.fetchedAt == CategorySnapshot.placeholder.fetchedAt)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        precondition(files.isEmpty)

        let changed = try AWUserSettings(from: ["classes": .array([])])
        let replacement = try JSONEncoder().encode(changed)
        let replace = OSAllocatedUnfairLock(initialState: false)
        let live = SharedStore(settingsURL: url, clock: {
            // The clock is read immediately after awaiting settings, before the cache lookup.
            if replace.withLock({ flag in defer { flag = false }; return flag }) {
                try! replacement.write(to: url, options: .atomic)
            }
            return now
        }, fetchReport: { _, settings, date in
            let days = TimeRange.lastSevenDays(now: date, daySettings: settings.daySettings)
            return CategoryReport(hostname: "cached-host", fetchedAt: date, settings: settings.daySettings,
                                  roots: settings.rootNames, colors: [:],
                                  days: days.map { .init(interval: $0, slices: []) },
                                  settingsRevision: settings.revision)
        }, fetchSettings: { initial })
        let first = try await live.report(excludeAFK: true, maxAge: 300)
        precondition(first.settingsRevision == initial.revision)
        configuration.excludeAFK = false
        let otherMode = await provider.entry(for: configuration, family: .systemMedium, preview: true, store: previewStore)
        precondition(otherMode.snapshot.fetchedAt == CategorySnapshot.placeholder.fetchedAt)
        configuration.excludeAFK = true
        let cached = await provider.entry(for: configuration, family: .systemMedium, preview: true, store: previewStore)
        precondition(cached.snapshot.serverHostname == "cached-host")
        replace.withLock { $0 = true }
        let result = try await live.report(excludeAFK: true, maxAge: 300)
        precondition(result.settingsRevision == changed.revision && result.roots.isEmpty)
    }

    private static func testReports(_ initial: AWUserSettings, rollover: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        try JSONEncoder().encode(initial).write(to: url)
        let changed = try AWUserSettings(from: ["classes": .array([])])
        let boundary = TimeRange.today.period(daySettings: initial.daySettings).start
        let before = boundary.addingTimeInterval(-1)
        let clock = OSAllocatedUnfairLock(initialState: before)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let joining = AsyncStream<Void>.makeStream()
        let watchJoin = OSAllocatedUnfairLock(initialState: false)
        let count = OSAllocatedUnfairLock(initialState: 0)
        let store = SharedStore(settingsURL: url, clock: {
            let now = clock.withLock { $0 }
            if watchJoin.withLock({ $0 }) { joining.continuation.finish() }
            return now
        },
            fetchReport: { excludeAFK, settings, now in
                if excludeAFK && settings.revision == initial.revision && now == before {
                    count.withLock { $0 += 1 }
                    started.continuation.finish()
                    for await _ in release.stream {}
                }
                let days = TimeRange.lastSevenDays(now: now, daySettings: settings.daySettings)
                return CategoryReport(hostname: "test", fetchedAt: now, settings: settings.daySettings,
                                      roots: settings.rootNames, colors: [:],
                                      days: days.map { .init(interval: $0, slices: []) },
                                      settingsRevision: settings.revision)
            }, fetchSettings: { changed })

        // Populate the other AFK mode and verify offline reuse before invalidation.
        _ = try await store.report(excludeAFK: false, maxAge: 300)
        let offline = SharedStore(settingsURL: url, clock: { clock.withLock { $0 } },
            fetchReport: { _, _, _ in throw URLError(.notConnectedToInternet) },
            fetchSettings: { throw URLError(.notConnectedToInternet) })
        do {
            _ = try await offline.report(excludeAFK: false, maxAge: 0)
            preconditionFailure("An expired report must require a live request")
        } catch let error as URLError {
            precondition(error.code == .notConnectedToInternet)
        }
        let cached = await offline.cachedReport(excludeAFK: false)
        let absent = await store.cachedReport(excludeAFK: true)
        precondition(cached?.settingsRevision == initial.revision && absent == nil)

        let slow = Task { try await store.report(excludeAFK: true, maxAge: 300) }
        for await _ in started.stream {}
        // The actor cannot service another call between reading the clock and awaiting
        // the shared task. Use a subsequent actor call as a barrier before invalidation.
        watchJoin.withLock { $0 = true }
        let waiter = Task { try await store.report(excludeAFK: true, maxAge: 300) }
        for await _ in joining.stream {}
        watchJoin.withLock { $0 = false }
        _ = await store.cachedReport(excludeAFK: true)
        if rollover {
            clock.withLock { $0 = boundary }
        } else {
            _ = try await store.settings(forceRefresh: true)
        }
        let invalidated = await offline.cachedReport(excludeAFK: false)
        precondition(invalidated == nil)
        if rollover {
            // This must start a new request even while the old day is still in flight.
            let fresh = try await store.report(excludeAFK: true, maxAge: 300)
            precondition(fresh.fetchedAt == boundary)
        }
        release.continuation.finish()
        let result = try await slow.value
        let joined = try await waiter.value
        precondition(count.withLock { $0 } == 1)
        precondition(joined.settingsRevision == result.settingsRevision && joined.fetchedAt == result.fetchedAt)
        precondition(joined.days.last?.interval.start == result.days.last?.interval.start)
        let saved = await store.cachedReport(excludeAFK: true)
        precondition(result.settingsRevision == (rollover ? initial.revision : changed.revision))
        precondition(result.fetchedAt == (rollover ? boundary : before))
        precondition(saved?.settingsRevision == result.settingsRevision && saved?.fetchedAt == result.fetchedAt)
    }

    private static func testSettingsCache(_ initial: AWUserSettings) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SharedStore(settingsURL: file, fetchSettings: { initial })
        let first = try await store.settings()
        precondition(first.revision == initial.revision)

        let classes = ##"[{"name":["New"],"rule":{"type":"none"},"data":{"color":"#000000"}}]"##
        let value = try JSONDecoder().decode(AnyCodableJSON.self, from: Data(classes.utf8))
        let changed = try AWUserSettings(from: ["classes": value])
        let restarted = SharedStore(settingsURL: file, fetchSettings: { changed })
        let cached = try await restarted.settings()
        precondition(cached.revision == initial.revision && cached.rootNames == ["Work"])
        let refreshed = try await restarted.settings(forceRefresh: true)
        precondition(refreshed.revision == changed.revision && refreshed.rootNames == ["New"])

        let offline = SharedStore(settingsURL: file, fetchSettings: { throw URLError(.notConnectedToInternet) })
        do {
            _ = try await offline.settings(forceRefresh: true)
            preconditionFailure("Offline refresh should fail")
        } catch let error as URLError {
            precondition(error.code == .notConnectedToInternet)
        }
        let retained = try await offline.settings()
        precondition(retained.revision == changed.revision && retained.categoryColors["New"] == "#000000")
    }
}
