import Foundation

/// One report per AFK mode. Range and category selections belong to each widget.
actor SharedStore {
    static let shared = SharedStore()
    private let settingsURL: URL
    private let fetchSettings: @Sendable () async throws -> AWUserSettings
    private var pendingSettings: Task<AWUserSettings, Error>?
    private var pending: [Bool: (revision: UUID, task: Task<CategoryReport, Error>)] = [:]

    init(
        settingsURL: URL = SharedStore.directory.appendingPathComponent("settings.json"),
        fetchSettings: @escaping @Sendable () async throws -> AWUserSettings = { try await AWClient().fetchSettings() }
    ) {
        self.settingsURL = settingsURL
        self.fetchSettings = fetchSettings
    }

    /// The picker and both AFK modes share one persistent copy of the AW rules.
    func settings(forceRefresh: Bool = false) async throws -> AWUserSettings {
        if let task = pendingSettings { return try await task.value }
        if !forceRefresh, let data = try? Data(contentsOf: settingsURL),
           let saved = try? JSONDecoder().decode(AWUserSettings.self, from: data) {
            return saved
        }
        let task = Task {
            let fresh = try await fetchSettings()
            try JSONEncoder().encode(fresh).write(to: settingsURL, options: .atomic)
            return fresh
        }
        pendingSettings = task
        defer { pendingSettings = nil }
        return try await task.value
    }

    /// A manual settings change also invalidates recent reports in both AFK modes.
    func report(excludeAFK: Bool, now: Date, maxAge: TimeInterval) async throws -> CategoryReport {
        let settings = try await settings()
        if let saved = Self.load(excludeAFK: excludeAFK, now: now),
           saved.settingsRevision == settings.revision, now.timeIntervalSince(saved.fetchedAt) < maxAge {
            return saved
        }
        if let request = pending[excludeAFK], request.revision == settings.revision {
            return try await request.task.value
        }
        let task = Task {
            try await AWClient().fetchReport(excludeAFK: excludeAFK, settings: settings, now: now)
        }
        pending[excludeAFK] = (settings.revision, task)
        defer {
            if pending[excludeAFK]?.revision == settings.revision { pending[excludeAFK] = nil }
        }
        let report = try await task.value
        if pending[excludeAFK]?.revision == settings.revision {
            Self.save(report, excludeAFK: excludeAFK)
        }
        return report
    }

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("aw-widgets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func reportURL(excludeAFK: Bool) -> URL {
        directory.appendingPathComponent(excludeAFK ? "active-days.json" : "all-days.json")
    }

    private static func save(_ report: CategoryReport, excludeAFK: Bool) {
        guard let data = try? JSONEncoder().encode(report) else { return }
        try? data.write(to: reportURL(excludeAFK: excludeAFK), options: .atomic)
    }

    static func load(excludeAFK: Bool, now: Date = Date()) -> CategoryReport? {
        guard let data = try? Data(contentsOf: reportURL(excludeAFK: excludeAFK)),
              let report = try? JSONDecoder().decode(CategoryReport.self, from: data),
              report.fetchedAt <= now,
              report.days.last?.interval.start == TimeRange.today.period(now: now, daySettings: report.settings).start
        else { return nil }
        return report
    }
}
