import Foundation

/// ActivityWatch local REST client (aw-server at localhost:5600).
struct AWClient: Sendable {
    var baseURL: URL
    var session: URLSession

    init(host: String = "127.0.0.1", port: Int = 5600, session: URLSession = .shared) {
        self.baseURL = URL(string: "http://\(host):\(port)/api/0")!
        self.session = session
    }

    // MARK: - Public API

    func fetchServerInfo() async throws -> ServerInfo {
        try await get("/info")
    }

    func fetchSettings() async throws -> AWUserSettings {
        let settings: [String: AnyCodableJSON] = try await get("/settings")
        return try AWUserSettings(from: settings)
    }

    /// Query all seven local days in one request. The widget selects a range and root locally.
    func fetchReport(excludeAFK: Bool, settings: AWUserSettings, now: Date = Date()) async throws -> CategoryReport {
        let host = try await fetchServerInfo().hostname
        let days = TimeRange.lastSevenDays(now: now, daySettings: settings.daySettings)
        let groups = days.enumerated().map { index, day in
            CategoryReport.Day.periods(in: day, hourly: index >= days.count - 2)
        }
        let periods = groups.joined().map {
            "\(Self.iso8601.string(from: $0.start))/\(Self.iso8601.string(from: $0.end))"
        }
        let lines = Self.queryLines(host: host, classes: settings.classes, excludeAFK: excludeAFK)
        let body: [String: AnyCodableJSON] = [
            "timeperiods": .array(periods.map { .string($0) }),
            "query": .array(lines.map { .string($0) }),
        ]
        let results: [[QueryEvent]] = try await post("/query/", body: body)
        guard results.count == periods.count else {
            throw AWClientError.decoding("Unexpected number of ActivityWatch periods")
        }

        var offset = 0
        let breakdown = zip(days, groups).map { interval, group in
            let slices = group.map { period in
                let events = results[offset]
                offset += 1
                let categories = events.compactMap { event -> CategoryDuration? in
                    guard let path = event.categoryPath else { return nil }
                    return CategoryDuration(path: path, seconds: event.durationSeconds, colorHex: nil)
                }
                return CategoryReport.Slice(start: period.start, categories: categories)
            }
            return CategoryReport.Day(interval: interval, slices: slices)
        }
        return CategoryReport(
            hostname: host, fetchedAt: now, settings: settings.daySettings,
            roots: settings.rootNames, colors: settings.categoryColors, days: breakdown,
            settingsRevision: settings.revision
        )
    }

    static func queryLines(host: String, classes: [AWCategoryClass], excludeAFK: Bool) -> [String] {
        // Use exact bucket IDs so a similarly named host cannot contribute time.
        let window = jsonEncoded("aw-watcher-window_\(host)") ?? "\"\""
        var lines = ["events = flood(query_bucket(\(window)));"]
        if excludeAFK {
            let afk = jsonEncoded("aw-watcher-afk_\(host)") ?? "\"\""
            lines += [
                "not_afk = flood(query_bucket(\(afk)));",
                "not_afk = filter_keyvals(not_afk, \"status\", [\"not-afk\"]);",
                "events = filter_period_intersect(events, not_afk);",
            ]
        }
        return lines + [
            "events = categorize(events, \(categoriesQueryLiteral(classes)));",
            "RETURN = merge_events_by_keys(events, [\"$category\"]);",
        ]
    }

    // MARK: - Networking

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        // /settings is not under a path component join cleanly when path has leading slash
        let resolved = baseURL.absoluteString + path
        let requestURL = URL(string: resolved) ?? url
        var request = URLRequest(url: requestURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        try Self.throwIfNeeded(response: response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<T: Decodable>(_ path: String, body: [String: AnyCodableJSON]) async throws -> T {
        let resolved = baseURL.absoluteString + path
        guard let requestURL = URL(string: resolved) else {
            throw AWClientError.invalidURL
        }
        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        try Self.throwIfNeeded(response: response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func throwIfNeeded(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw AWClientError.http(http.statusCode, message)
        }
    }

    /// Build `[[name, rule], …]` as a Query2 literal for embedding in query source.
    ///
    /// Names and non-regex rule fields use normal JSON encoding. Regex strings
    /// are JSON-encoded then have `\\` → `\` applied **only on that field**,
    /// matching aw-webui’s `JSON.stringify(...).replace(/\\\\/g, '\\')` intent
    /// without mangling backslashes that appear in category names.
    private static func categoriesQueryLiteral(_ classes: [AWCategoryClass]) -> String {
        let items = classes.map { c -> String in
            let nameJSON = jsonEncoded(c.name) ?? "[]"
            let ruleJSON = ruleQueryLiteral(c.rule)
            return "[\(nameJSON), \(ruleJSON)]"
        }
        return "[\(items.joined(separator: ", "))]"
    }

    private static func ruleQueryLiteral(_ rule: AWRule) -> String {
        var parts: [String] = ["\"type\": \(jsonEncoded(rule.type) ?? "\"none\"")"]
        if let regex = rule.regex {
            // Field-scoped unescape: only the regex string value, not the whole array.
            let encoded = jsonEncoded(regex) ?? "\"\""
            let forQuery = encoded.replacingOccurrences(of: "\\\\", with: "\\")
            parts.append("\"regex\": \(forQuery)")
        }
        if let ignore = rule.ignore_case {
            parts.append("\"ignore_case\": \(ignore ? "true" : "false")")
        }
        return "{\(parts.joined(separator: ", "))}"
    }

    private static func jsonEncoded<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

// MARK: - Response models

struct ServerInfo: Codable, Sendable {
    let hostname: String
    let version: String
    let testing: Bool?
}

/// Subset of AW `/settings` used by the widget (categories + day boundaries).
struct AWUserSettings: Codable, Sendable {
    let revision: UUID
    // Optional so existing settings files still decode. Missing rules need another lookup.
    let classesMissing: Bool?
    let classes: [AWCategoryClass]
    let daySettings: DaySettings

    // Keep only explicit colors. An uncolored child gets its own stable fallback.
    var categoryColors: [String: String] {
        classes.reduce(into: [:]) { colors, category in
            colors[category.name.joined(separator: "/")] = category.colorHex
        }
    }

    var rootNames: [String] {
        classes.filter { $0.name.count == 1 }.compactMap { $0.name.first }
    }

    init(from settings: [String: AnyCodableJSON]) throws {
        revision = UUID()
        classesMissing = settings["classes"] == nil
        if let classesValue = settings["classes"] {
            let data = try JSONEncoder().encode(classesValue)
            classes = try JSONDecoder().decode([AWCategoryClass].self, from: data)
        } else {
            classes = []
        }

        let startOfDay: String
        if case .string(let s) = settings["startOfDay"] {
            startOfDay = s
        } else {
            startOfDay = DaySettings.awDefaults.startOfDay
        }

        let startOfWeek: String
        if case .string(let s) = settings["startOfWeek"] {
            startOfWeek = s
        } else {
            startOfWeek = DaySettings.awDefaults.startOfWeek
        }

        daySettings = DaySettings(startOfDay: startOfDay, startOfWeek: startOfWeek)
    }
}

struct QueryEvent: Codable, Sendable {
    let duration: DurationValue
    let data: QueryEventData
    let timestamp: String?

    var durationSeconds: Double { duration.seconds }
    var categoryPath: [String]? { data.category }
}

struct QueryEventData: Codable, Sendable {
    let category: [String]?

    enum CodingKeys: String, CodingKey {
        case category = "$category"
    }
}

enum DurationValue: Codable, Sendable {
    case seconds(Double)

    var seconds: Double {
        switch self {
        case .seconds(let s): return s
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) {
            self = .seconds(d)
        } else if let i = try? c.decode(Int.self) {
            self = .seconds(Double(i))
        } else if let s = try? c.decode(String.self), let d = Double(s) {
            self = .seconds(d)
        } else {
            self = .seconds(0)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(seconds)
    }
}

enum AWClientError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid ActivityWatch URL"
        case .http(let code, let body): return "ActivityWatch HTTP \(code): \(body)"
        case .decoding(let msg): return "Decode error: \(msg)"
        }
    }
}

// MARK: - Lightweight JSON type

enum AnyCodableJSON: Codable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: AnyCodableJSON])
    case array([AnyCodableJSON])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int.self) {
            self = .number(Double(i))
        } else if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let o = try? c.decode([String: AnyCodableJSON].self) {
            self = .object(o)
        } else if let a = try? c.decode([AnyCodableJSON].self) {
            self = .array(a)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    subscript(key: String) -> AnyCodableJSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}
