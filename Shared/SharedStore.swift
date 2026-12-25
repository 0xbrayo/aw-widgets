import Foundation

/// One report per AFK mode. Range and category selections belong to each widget.
actor SharedStore {
    static let shared = SharedStore()
    private let settingsURL: URL
    private let fetchSettings: @Sendable () async throws -> AWUserSettings
    private let fetchReport: @Sendable (Bool, AWUserSettings, Date) async throws -> CategoryReport
    private let clock: @Sendable () -> Date
    private var pendingSettings: (id: UUID, forced: Bool, task: Task<AWUserSettings, Error>)?
    private var pending: [Bool: (key: ReportKey, task: Task<CategoryReport, Error>)] = [:]

    private struct ReportKey: Equatable {
        let revision: UUID
        let day: Date

        init(_ settings: AWUserSettings, at now: Date) {
            revision = settings.revision
            day = TimeRange.today.period(now: now, daySettings: settings.daySettings).start
        }

        func matches(_ report: CategoryReport) -> Bool {
            report.settingsRevision == revision && report.days.last?.interval.start == day
        }
    }

    init(
        settingsURL: URL = SharedStore.directory.appendingPathComponent("settings.json"),
        clock: @escaping @Sendable () -> Date = { Date() },
        fetchReport: @escaping @Sendable (Bool, AWUserSettings, Date) async throws -> CategoryReport = {
            try await AWClient().fetchReport(excludeAFK: $0, settings: $1, now: $2)
        },
        fetchSettings: @escaping @Sendable () async throws -> AWUserSettings = { try await AWClient().fetchSettings() }
    ) {
        self.settingsURL = settingsURL
        self.clock = clock
        self.fetchReport = fetchReport
        self.fetchSettings = fetchSettings
    }

    private func savedSettings() -> AWUserSettings? {
        guard let data = try? Data(contentsOf: settingsURL) else { return nil }
        return try? JSONDecoder().decode(AWUserSettings.self, from: data)
    }

    /// The picker and both AFK modes share one persistent copy of the AW rules.
    func settings(forceRefresh: Bool = false) async throws -> AWUserSettings {
        if let request = pendingSettings, !forceRefresh || request.forced {
            return try await request.task.value
        }
        let saved = savedSettings()
        if !forceRefresh, let saved, saved.classesMissing != true { return saved }
        let id = UUID()
        let task = Task {
            let fresh = try await fetchSettings()
            // A manual refresh supersedes a background lookup. Only the owner may write.
            guard pendingSettings?.id == id else {
                if let newer = pendingSettings { return try await newer.task.value }
                guard let current = savedSettings() else { throw CancellationError() }
                return current
            }
            // Recheck omitted rules without invalidating concurrent reports on every lookup.
            if !forceRefresh, fresh.classesMissing == true, let saved,
               saved.classesMissing == true, saved.daySettings == fresh.daySettings {
                return saved
            }
            try JSONEncoder().encode(fresh).write(to: settingsURL, options: .atomic)
            return fresh
        }
        pendingSettings = (id, forceRefresh, task)
        defer {
            if pendingSettings?.id == id { pendingSettings = nil }
        }
        return try await task.value
    }

    func categoryNames() async throws -> [String] {
        do {
            return try await settings().rootNames
        } catch {
            // A failed refresh can still leave a usable settings file.
            guard let saved = savedSettings() else { throw error }
            return saved.rootNames
        }
    }

    func report(excludeAFK: Bool, maxAge: TimeInterval) async throws -> CategoryReport {
        // Retry once if settings changed or the ActivityWatch day rolled over during a fetch.
        for _ in 0..<2 {
            let settings = try await settings()
            let now = clock()
            let key = ReportKey(settings, at: now)
            if let saved = load(excludeAFK: excludeAFK, key: key, now: now),
               now.timeIntervalSince(saved.fetchedAt) < maxAge {
                // Another settings task may have committed before this caller resumed.
                guard savedSettings()?.revision == key.revision else { continue }
                return saved
            }

            let task: Task<CategoryReport, Error>
            if let request = pending[excludeAFK], request.key == key {
                task = request.task
            } else {
                task = Task { try await fetchReport(excludeAFK, settings, now) }
                pending[excludeAFK] = (key, task)
            }
            defer {
                if pending[excludeAFK]?.task == task { pending[excludeAFK] = nil }
            }
            let report = try await task.value
            // Every waiter must revalidate, including callers sharing an existing task.
            guard let current = savedSettings(), ReportKey(current, at: clock()) == key,
                  key.matches(report) else { continue }
            if pending[excludeAFK]?.task == task, let data = try? JSONEncoder().encode(report) {
                try? data.write(to: reportURL(excludeAFK: excludeAFK), options: .atomic)
            }
            return report
        }
        throw CancellationError()
    }

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("aw-widgets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private func reportURL(excludeAFK: Bool) -> URL {
        settingsURL.deletingLastPathComponent().appendingPathComponent(excludeAFK ? "active-days.json" : "all-days.json")
    }

    /// Offline reads relax age only. Never relabel a different day or settings revision.
    func cachedReport(excludeAFK: Bool) -> CategoryReport? {
        guard let settings = savedSettings() else { return nil }
        let now = clock()
        return load(excludeAFK: excludeAFK, key: ReportKey(settings, at: now), now: now)
    }

    private func load(excludeAFK: Bool, key: ReportKey, now: Date) -> CategoryReport? {
        guard let data = try? Data(contentsOf: reportURL(excludeAFK: excludeAFK)),
              let report = try? JSONDecoder().decode(CategoryReport.self, from: data),
              report.fetchedAt <= now, key.matches(report)
        else { return nil }
        return report
    }
}
