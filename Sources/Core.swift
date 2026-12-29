import Foundation

// MARK: - Settings

enum Settings {
    static let appName = "Token Counter Friends"
    static let claudeDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude")
    /// Everything this app saves, other than its preferences.
    static let supportDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/TokenCounterFriends")

    /// The value dashboard is served here, on 127.0.0.1 only.
    static let dashboardPort: UInt16 = 7438

    /// Your "Buy me a coffee" page. The menu item only shows once this is set, for example
    /// "https://buymeacoffee.com/yourname".
    static let donateLink = ""
}

// MARK: - The Claude week

enum ClaudeWeek {
    /// The week containing `date`. `reset` is any one of the account's weekly reset times, past or
    /// future; every account has its own. Until Claude Code has reported it, weeks run from
    /// Monday to Monday. Calendar-based, so the local reset time survives a clock change.
    static func bounds(containing date: Date, reset: Date?, calendar: Calendar = .current) -> (start: Date, end: Date) {
        guard let reset else {
            let monday = DateComponents(hour: 0, minute: 0, second: 0, weekday: 2)
            let end = calendar.nextDate(after: date, matching: monday, matchingPolicy: .nextTime)!
            // Searching back from `end`, not `date`: at the exact reset instant, `date` is the start.
            return (calendar.nextDate(after: end, matching: monday, matchingPolicy: .nextTime, direction: .backward)!, end)
        }
        func week(_ count: Int) -> Date { calendar.date(byAdding: .day, value: 7 * count, to: reset)! }
        // Close enough, then stepped into place, since a week with a clock change isn't 168 hours.
        var index = Int((date.timeIntervalSince(reset) / (7 * 86_400)).rounded(.down))
        while week(index) > date { index -= 1 }
        while week(index + 1) <= date { index += 1 }
        return (week(index), week(index + 1))
    }
}

// MARK: - Totals

struct TokenTotals: Equatable, Codable {
    var input = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0
    /// What these calls would have cost billed as Claude API usage, in US dollars, at list prices.
    /// Zero for calls whose model isn't in `APIPricing`.
    var apiCost: Double = 0

    var total: Int { input + output + cacheWrite + cacheRead }
    /// Everything except cache reads. Cache reads re-count the same context on every turn.
    var excludingCacheReads: Int { input + output + cacheWrite }

    static func += (left: inout TokenTotals, right: TokenTotals) {
        left.input += right.input
        left.output += right.output
        left.cacheWrite += right.cacheWrite
        left.cacheRead += right.cacheRead
        left.apiCost += right.apiCost
    }
}

/// Claude's 5-hour usage window. It opens at the first call after the previous window ended
/// and closes exactly five hours later, however much or little was used in it.
struct SessionWindow: Equatable {
    static let length: TimeInterval = 5 * 3600

    var start: Date
    var end: Date
    var totals = TokenTotals()
    var apiCalls = 0

    init(start: Date) {
        self.start = start
        self.end = start.addingTimeInterval(Self.length)
    }
}

struct WeekSnapshot: Equatable {
    var totals = TokenTotals()
    /// Models used this week that have no price, so the dollar figures leave them out.
    var unpricedModels: [String] = []
    var apiCalls = 0
    var weekStart: Date
    var weekEnd: Date
    /// Nil when no window is running, which means the next message opens one.
    var session: SessionWindow?
    /// False until Claude Code has reported this account's weekly reset, so the week is Monday to Monday.
    var weekKnown = false
    /// Percent of the plan limit used, from Claude. Nil when Claude's numbers aren't available.
    var sessionPercent: Double?
    var weekPercent: Double?
    /// When Claude gave each percent. Pace is worked out as of then.
    var sessionPercentAt: Date?
    var weekPercentAt: Date?
    var openSessions = 0
    var workingSessions = 0
    /// One per running Claude Code terminal, most tokens first.
    var liveSessions: [LiveSession] = []
}

/// A running Claude Code terminal and what its conversation has used so far.
struct LiveSession: Equatable, Identifiable {
    var id: String
    /// The `claude` process, used to find the terminal it runs in.
    var pid: Int32
    /// Claude Code's own title for the conversation. Nil until it has written one.
    var title: String?
    var folder: String
    var working: Bool
    /// Waiting on you: a question or a permission prompt. Claude Code's "waiting" and "blocked".
    var needsYou = false
    var startedAt: Date?
    /// Started from an SSH login rather than a Terminal window on this Mac, so there's no tab to raise.
    var overSSH = false
    /// A Remote Control conversation, started from the Claude app and run by `claude
    /// remote-control`. It has no Terminal tab either.
    var remote = false
    /// For an SSH session, the machine it came from: its Tailscale name, or the address when
    /// it isn't on the tailnet. Nil when not over SSH or the address couldn't be read.
    var sshFrom: String?
    /// Every call logged under this conversation, subagents included, from its first message.
    var totals = TokenTotals()
    var apiCalls = 0
}

// MARK: - Plan usage from Claude

/// Claude's own numbers for the plan limits. Claude Code hands them to its status line command,
/// a documented feature, and `StatusLine` saves them here. This app never touches a login.
struct PlanUsage: Equatable, Codable {
    struct Limit: Equatable, Codable {
        var percent: Double
        var resetsAt: Date
        /// When this percent was reported.
        var seenAt: Date

        func isCurrent(at now: Date) -> Bool { resetsAt > now }
    }

    /// Red from here on.
    static let warningPercent = 80.0

    var session: Limit?
    /// Kept after it ends, because its reset time still says when this account's weeks start.
    var week: Limit?

    /// Reads the JSON Claude Code gives a status line command. Nil when it carries no limits, as
    /// before a session's first reply or on a plan without them.
    static func parse(statusLine data: Data, now: Date = Date()) -> PlanUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = object["rate_limits"] as? [String: Any] else { return nil }
        func limit(_ name: String) -> Limit? {
            guard let fields = limits[name] as? [String: Any],
                  let percent = (fields["used_percentage"] as? NSNumber)?.doubleValue,
                  let resets = (fields["resets_at"] as? NSNumber)?.doubleValue else { return nil }
            return Limit(percent: percent, resetsAt: Date(timeIntervalSince1970: resets), seenAt: now)
        }
        let usage = PlanUsage(session: limit("five_hour"), week: limit("seven_day"))
        return usage.session == nil && usage.week == nil ? nil : usage
    }

    /// Every open Claude Code session reports what it heard with its own last reply, so an idle one
    /// can repeat old numbers. A later window always wins. Within one window use only goes up.
    func merged(with new: PlanUsage) -> PlanUsage {
        func newer(_ old: Limit?, _ new: Limit?) -> Limit? {
            guard let old, let new else { return new ?? old }
            let shift = new.resetsAt.timeIntervalSince(old.resetsAt)
            if shift > 3600 { return new }
            if shift < -3600 || new.percent <= old.percent { return old }
            // The same window. Its reset time stays put, so a wobble can't look like a new week.
            return Limit(percent: new.percent, resetsAt: old.resetsAt, seenAt: new.seenAt)
        }
        return PlanUsage(session: newer(session, new.session), week: newer(week, new.week))
    }

    static let defaultFile = Settings.supportDirectory.appendingPathComponent("limits.json")

    static func load(from file: URL = defaultFile) -> PlanUsage? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(PlanUsage.self, from: $0) }
    }

    func save(to file: URL = defaultFile) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}

/// Where a limit is heading if the rest of its window goes like the part so far.
enum Pace: Equatable {
    /// Too little of the window has passed to say.
    case early
    case lasts(finalPercent: Int)
    case runsOut(at: Date)
    case reached

    /// `minimum` is how much of the window has to pass first: a few calls in the first minutes
    /// would otherwise project to silly numbers.
    static func of(percent: Double, start: Date, end: Date, at time: Date, minimum: Double) -> Pace {
        if percent >= 100 { return .reached }
        let elapsed = time.timeIntervalSince(start)
        guard elapsed >= minimum * end.timeIntervalSince(start), elapsed > 0 else { return .early }
        let final = percent * end.timeIntervalSince(start) / elapsed
        if final < 100 { return .lasts(finalPercent: min(99, Int(final.rounded()))) }
        return .runsOut(at: start.addingTimeInterval(elapsed * 100 / percent))
    }

    func text(now: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .early: return "Too early to tell your pace"
        case .lasts(let percent): return "On pace to finish at \(percent)%"
        case .reached: return "Limit reached"
        case .runsOut(let date):
            if date <= now { return "At this pace, runs out any minute" }
            return "At this pace, runs out \(Format.moment(date, now: now, calendar: calendar))"
        }
    }
}

extension WeekSnapshot {
    /// Nil without Claude's own percent.
    var sessionPace: Pace? {
        guard let percent = sessionPercent, let time = sessionPercentAt, let session else { return nil }
        return .of(percent: percent, start: session.start, end: session.end, at: time, minimum: 0.1)
    }

    var weekPace: Pace? {
        guard let percent = weekPercent, let time = weekPercentAt else { return nil }
        return .of(percent: percent, start: weekStart, end: weekEnd, at: time, minimum: 0.05)
    }
}

// MARK: - Claude Code's status line

/// Gets the plan limits from Claude Code. It runs a "status line" command after each reply and
/// hands it JSON that includes them, see https://code.claude.com/docs/en/statusline. Turning this
/// on makes this app that command. A status line that was already there keeps working: it's run
/// with the same input, and its output is what shows.
struct StatusLine {
    var settingsFile = Settings.claudeDirectory.appendingPathComponent("settings.json")
    var supportDirectory = Settings.supportDirectory
    var executable = Bundle.main.executablePath ?? ""

    private static let flag = "--statusline"
    /// The `statusLine` setting this one replaced, put back when turned off.
    private var previousFile: URL { supportDirectory.appendingPathComponent("previous-statusline.json") }
    private var backupFile: URL { supportDirectory.appendingPathComponent("claude-settings-backup.json") }

    struct Problem: LocalizedError {
        var errorDescription: String?
    }

    var command: String { "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "' " + Self.flag }

    var isOn: Bool {
        guard let settings = try? readSettings() else { return false }
        return isOurs(settings["statusLine"])
    }

    private func isOurs(_ value: Any?) -> Bool {
        (value as? [String: Any])?["command"] as? String == command
    }

    func turnOn() throws {
        var settings = try readSettings()
        guard !isOurs(settings["statusLine"]) else { return }
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: settingsFile.path) {
            try Data(contentsOf: settingsFile).write(to: backupFile, options: .atomic)
        }
        // Other fields, such as padding, belong to the status line that shows, so they stay.
        var line = settings["statusLine"] as? [String: Any] ?? [:]
        if line.isEmpty {
            try? FileManager.default.removeItem(at: previousFile)
        } else {
            try JSONSerialization.data(withJSONObject: line).write(to: previousFile, options: .atomic)
        }
        line["type"] = "command"
        line["command"] = command
        settings["statusLine"] = line
        try writeSettings(settings)
    }

    /// Changes nothing if something else has since taken over the status line.
    func turnOff() throws {
        var settings = try readSettings()
        guard isOurs(settings["statusLine"]) else { return }
        settings["statusLine"] = previous
        try writeSettings(settings)
        try? FileManager.default.removeItem(at: previousFile)
    }

    private var previous: [String: Any]? {
        (try? Data(contentsOf: previousFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Throws rather than guess when the file is there but unreadable, so it's never overwritten.
    private func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsFile.path) else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile)) as? [String: Any] else {
            throw Problem(errorDescription: "\(settingsFile.path) isn't valid JSON, so it was left alone.")
        }
        return object
    }

    private func writeSettings(_ settings: [String: Any]) throws {
        // Some people keep this file elsewhere and link to it. Write through the link.
        let file = settingsFile.resolvingSymlinksInPath()
        let permissions = try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data + Data("\n".utf8)).write(to: file, options: .atomic)
        if let permissions { try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path) }
    }

    // MARK: Being the status line

    static func run() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        FileHandle.standardOutput.write(StatusLine().respond(to: input))
    }

    /// Saves the limits in `input` and returns the text to show.
    func respond(to input: Data, now: Date = Date()) -> Data {
        let file = supportDirectory.appendingPathComponent("limits.json")
        let saved = PlanUsage.load(from: file)
        var usage = saved
        if let new = PlanUsage.parse(statusLine: input, now: now) {
            usage = saved?.merged(with: new) ?? new
            if usage != saved { usage?.save(to: file) }
        }
        if let command = previous?["command"] as? String { return Self.output(of: command, input: input) }
        var parts: [String] = []
        if let limit = usage?.session, limit.isCurrent(at: now) { parts.append("Session \(Int(limit.percent.rounded()))%") }
        if let limit = usage?.week, limit.isCurrent(at: now) { parts.append("Week \(Int(limit.percent.rounded()))%") }
        return Data(parts.joined(separator: " · ").utf8)
    }

    private static func output(of command: String, input: Data) -> Data {
        // A command that doesn't read its input would otherwise kill this process.
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        guard (try? process.run()) != nil else { return Data() }
        DispatchQueue.global().async {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return output
    }
}

// MARK: - API prices

/// Claude API list prices, to show what Claude Code usage would have cost billed per token.
/// From https://platform.claude.com/docs/en/about-claude/pricing (checked 2026-12-27). Prices
/// change with new models: add a row here when the logs show a model that isn't listed.
enum APIPricing {
    struct Rates {
        /// Dollars per million tokens.
        var input: Double
        var output: Double
        /// Cache reads as a fraction of input: 0.1 on most models, less on the newest.
        var cacheReadMultiplier: Double = 0.1
        /// Fast mode's input and output prices, where the model has it.
        var fast: (input: Double, output: Double)?
        /// Claude Haiku 5.5 charges more for a whole request once its prompt passes 100K tokens.
        var longPrompt: (over: Int, input: Double, output: Double)?
    }

    /// Matched by exact id, with or without a release date on the end. A model that isn't here costs
    /// $0 and the widget names it, rather than quietly borrowing an older model's price.
    static let table: [(id: String, rates: Rates)] = [
        ("claude-fable-5-2", Rates(input: 8, output: 40, cacheReadMultiplier: 0.025, fast: (16, 80))),
        ("claude-mythos-5-2", Rates(input: 8, output: 40, cacheReadMultiplier: 0.025, fast: (16, 80))),
        ("claude-fable-5-1", Rates(input: 10, output: 50, cacheReadMultiplier: 0.025)),
        ("claude-mythos-5-1", Rates(input: 10, output: 50, cacheReadMultiplier: 0.025)),
        ("claude-fable-5", Rates(input: 10, output: 50)),
        ("claude-mythos-5", Rates(input: 10, output: 50)),
        ("claude-opus-5-6", Rates(input: 4, output: 20, cacheReadMultiplier: 0.05, fast: (8, 40))),
        ("claude-opus-5-5", Rates(input: 4, output: 20, cacheReadMultiplier: 0.05, fast: (8, 40))),
        ("claude-opus-5", Rates(input: 5, output: 25, fast: (10, 50))),
        ("claude-opus-4-8", Rates(input: 5, output: 25)),
        ("claude-opus-4-7", Rates(input: 5, output: 25)),
        ("claude-opus-4-6", Rates(input: 5, output: 25)),
        ("claude-opus-4-5", Rates(input: 5, output: 25)),
        ("claude-opus-4-1", Rates(input: 15, output: 75)),
        ("claude-opus-4", Rates(input: 15, output: 75)),
        ("claude-sonnet-5-6", Rates(input: 2, output: 10, cacheReadMultiplier: 0.05)),
        ("claude-sonnet-5-5", Rates(input: 2, output: 10, cacheReadMultiplier: 0.05)),
        ("claude-sonnet-5", Rates(input: 2, output: 10)),
        ("claude-sonnet-4-6", Rates(input: 3, output: 15)),
        ("claude-sonnet-4-5", Rates(input: 3, output: 15)),
        ("claude-sonnet-4", Rates(input: 3, output: 15)),
        ("claude-haiku-5-5", Rates(input: 0.10, output: 0.50, longPrompt: (100_000, 0.50, 2.50))),
        ("claude-haiku-4-5", Rates(input: 1, output: 5)),
    ]

    /// Web search is billed per search on top of tokens: $10 per 1,000.
    static let webSearchCost = 0.01

    /// `claude-haiku-4-5-20251001` without its date.
    private static func undated(_ model: String) -> String {
        model.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
    }

    /// "Opus 5.6" for `claude-opus-5-6`.
    static func displayName(_ model: String) -> String {
        let parts = undated(model).split(separator: "-").filter { $0 != "claude" }
        let words = parts.filter { Int($0) == nil }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let version = parts.filter { Int($0) != nil }.joined(separator: ".")
        return (words + (version.isEmpty ? [] : [version])).joined(separator: " ")
    }

    static func rates(for model: String) -> Rates? {
        let id = undated(model)
        return table.first { $0.id == id }?.rates
    }

    /// One API call's cost in dollars. Cache writes are 1.25x input for the 5-minute cache and
    /// 2x for the 1-hour one; `cacheWrite` is both together. US-only inference adds 10%.
    static func cost(model: String?, input: Int, output: Int, cacheWrite: Int, cacheWrite1h: Int,
                     cacheRead: Int, webSearches: Int = 0, fast: Bool = false, usOnly: Bool = false) -> Double {
        parts(model: model, input: input, output: output, cacheWrite: cacheWrite, cacheWrite1h: cacheWrite1h,
              cacheRead: cacheRead, webSearches: webSearches, fast: fast, usOnly: usOnly).total
    }

    /// The same cost split by what it paid for, plus what it would have been with no prompt cache.
    static func parts(model: String?, input: Int, output: Int, cacheWrite: Int, cacheWrite1h: Int,
                      cacheRead: Int, webSearches: Int = 0, fast: Bool = false, usOnly: Bool = false) -> CostParts {
        guard let model, let rates = rates(for: model) else { return CostParts() }
        var inputPrice = rates.input
        var outputPrice = rates.output
        if fast, let prices = rates.fast {
            (inputPrice, outputPrice) = prices
        } else if let long = rates.longPrompt, input + cacheWrite + cacheRead > long.over {
            (inputPrice, outputPrice) = (long.input, long.output)
        }
        let scale = (usOnly ? 1.1 : 1) / 1_000_000
        let longWrites = min(cacheWrite1h, cacheWrite)
        var parts = CostParts()
        parts.input = Double(input) * inputPrice * scale
        parts.cacheWrite = (Double(cacheWrite - longWrites) * 1.25 + Double(longWrites) * 2) * inputPrice * scale
        parts.cacheRead = Double(cacheRead) * inputPrice * rates.cacheReadMultiplier * scale
        parts.output = Double(output) * outputPrice * scale
        parts.webSearch = Double(webSearches) * webSearchCost
        // Without caching, every prompt token is billed as plain input.
        parts.withoutCache = Double(input + cacheWrite + cacheRead) * inputPrice * scale + parts.output + parts.webSearch
        return parts
    }
}

/// Dollars, split by what they paid for.
struct CostParts: Equatable, Codable {
    var input = 0.0
    var output = 0.0
    var cacheWrite = 0.0
    var cacheRead = 0.0
    var webSearch = 0.0
    /// What the same calls would have cost with no prompt cache. Not part of `total`.
    var withoutCache = 0.0

    var total: Double { input + output + cacheWrite + cacheRead + webSearch }

    static func += (left: inout CostParts, right: CostParts) {
        left.input += right.input
        left.output += right.output
        left.cacheWrite += right.cacheWrite
        left.cacheRead += right.cacheRead
        left.webSearch += right.webSearch
        left.withoutCache += right.withoutCache
    }
}

// MARK: - History

/// One local calendar day of Claude Code use.
struct DayUsage: Codable, Equatable {
    var day: String
    var tokens = TokenTotals()
    var cost = CostParts()
    var calls = 0
    /// By model id, as the logs name it.
    var models: [String: ModelUsage] = [:]
    /// API value by hour of the day, 0 to 23.
    var hours = [Double](repeating: 0, count: 24)
    /// The conversations that made a call this day.
    var sessions: [String] = []

    init(day: String) { self.day = day }

    mutating func add(_ totals: TokenTotals, cost: CostParts, model: String?, hour: Int) {
        tokens += totals
        self.cost += cost
        calls += 1
        let name = model ?? "unknown"
        models[name, default: ModelUsage()].tokens += totals.total
        models[name]!.cost += cost.total
        models[name]!.calls += 1
        if hours.indices.contains(hour) { hours[hour] += cost.total }
    }
}

struct ModelUsage: Codable, Equatable {
    var tokens = 0
    var cost = 0.0
    var calls = 0
}

/// Everything one conversation has used, subagents included.
struct SessionRecord: Codable, Equatable {
    var id: String
    var title: String?
    var folder: String?
    /// A Remote Control conversation. Optional so history saved before it existed still loads.
    var remote: Bool?
    var first: Date
    var last: Date
    var tokens = TokenTotals()
    var cost = CostParts()
    var calls = 0
}

/// The saved history, so the numbers outlive Claude Code's logs. Kept as JSON in Application
/// Support. Read and written from several queues, so it's locked.
final class UsageLedger {
    struct Contents: Codable {
        var days: [String: DayUsage] = [:]
        var sessions: [String: SessionRecord] = [:]
        /// What the Claude plan costs a month, set from the dashboard. Nil until set.
        var planMonthly: Double?
        /// The day of the month the plan renews, 1 to 31. Nil until set, and months are then calendar ones.
        var renewalDay: Int?
    }

    static let defaultFile = Settings.supportDirectory.appendingPathComponent("history.json")

    private let file: URL
    private let lock = NSLock()
    private var contents = Contents()
    private var dirty = false

    init(file: URL = UsageLedger.defaultFile) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder.ledger.decode(Contents.self, from: data) {
            contents = saved
        }
    }

    /// Adds what a scanner has read. A day or conversation is replaced only when the new count
    /// has at least as many calls, so logs Claude Code has since deleted never shrink it.
    func merge(days: [String: DayUsage], sessions: [String: SessionRecord]) {
        lock.lock(); defer { lock.unlock() }
        for (key, day) in days where day.calls >= (contents.days[key]?.calls ?? 0) && day != contents.days[key] {
            contents.days[key] = day
            dirty = true
        }
        for (id, var record) in sessions where record.calls >= (contents.sessions[id]?.calls ?? 0) {
            record.title = record.title ?? contents.sessions[id]?.title
            record.folder = record.folder ?? contents.sessions[id]?.folder
            record.remote = record.remote ?? contents.sessions[id]?.remote
            if record != contents.sessions[id] {
                contents.sessions[id] = record
                dirty = true
            }
        }
    }

    var planMonthly: Double? {
        get { lock.lock(); defer { lock.unlock() }; return contents.planMonthly }
        set { lock.lock(); contents.planMonthly = newValue; dirty = true; lock.unlock() }
    }

    var renewalDay: Int? {
        get { lock.lock(); defer { lock.unlock() }; return contents.renewalDay }
        set { lock.lock(); contents.renewalDay = newValue; dirty = true; lock.unlock() }
    }

    var current: Contents {
        lock.lock(); defer { lock.unlock() }
        return contents
    }

    /// Writes the file if anything changed since the last save.
    func save() {
        lock.lock()
        guard dirty else { return lock.unlock() }
        let snapshot = contents
        dirty = false
        lock.unlock()
        guard let data = try? JSONEncoder.ledger.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

extension JSONEncoder {
    static var ledger: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}

extension JSONDecoder {
    static var ledger: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

// MARK: - Log scanner

/// Reads Claude Code's session logs (~/.claude/projects/**/*.jsonl), including subagent logs.
///
/// Claude Code writes several lines per API call while it streams, and a resumed session can
/// copy earlier messages into another file. So lines are never summed directly: each API call
/// is keyed on message id + request id and counted once.
///
/// Files are read incrementally. Only bytes added since the last scan are parsed, which keeps
/// a scan every couple of seconds cheap against hundreds of MB of logs.
final class UsageScanner {
    private struct Call {
        var timestamp: Date
        var totals: TokenTotals
        /// The conversations whose logs hold this call. Usually one; a resumed one copies calls.
        var sessions: [String] = []
        /// What `APIPricing` needs beyond the four counts.
        var model: String?
        var cacheWrite1h = 0
        var webSearches = 0
        var fast = false
        var usOnly = false
        var cost = CostParts()
    }

    private let claudeDirectory: URL
    private let calendar: Calendar
    private var offsets: [String: UInt64] = [:]
    private var calls: [String: Call] = [:]
    private var aiTitles: [String: String] = [:]
    private var customTitles: [String: String] = [:]
    /// Each conversation's working folder, from its log lines.
    private var folders: [String: String] = [:]
    /// The first thing typed in each conversation, its title when Claude Code wrote none.
    private var firstPrompts: [String: String] = [:]
    /// Conversations run by Remote Control, whose logs say `"entrypoint":"sdk-cli"`.
    private var remoteSessions: Set<String> = []
    /// Whether each live `claude` pid came in over SSH, and from where. A process's parents and
    /// environment don't change, so it's worked out once per pid.
    private var sshLogins: [Int32: SSHLogin] = [:]
    private var weekStart: Date?
    private let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(claudeDirectory: URL = Settings.claudeDirectory, calendar: Calendar = .current) {
        self.claudeDirectory = claudeDirectory
        self.calendar = calendar
    }

    /// Reads every log there is, however old, for the history. The live scan only reads the
    /// current week's. Use a scanner for one or the other: this one never forgets old calls.
    func readAllLogs() {
        for file in logFiles() {
            let offset = offsets[file.path] ?? 0
            if file.size > offset { offsets[file.path] = ingest(file.path, from: offset) }
        }
    }

    /// The calls this scanner has read, totalled by local day and by conversation.
    func history() -> (days: [String: DayUsage], sessions: [String: SessionRecord]) {
        var days: [String: DayUsage] = [:]
        var sessions: [String: SessionRecord] = [:]
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        for call in calls.values where call.totals.total > 0 {
            let key = dayFormatter.string(from: call.timestamp)
            var day = days[key] ?? DayUsage(day: key)
            day.add(call.totals, cost: call.cost, model: call.model,
                    hour: calendar.component(.hour, from: call.timestamp))
            for id in call.sessions where !day.sessions.contains(id) { day.sessions.append(id) }
            days[key] = day
            for id in call.sessions {
                var record = sessions[id] ?? SessionRecord(id: id, first: call.timestamp, last: call.timestamp)
                record.tokens += call.totals
                record.cost += call.cost
                record.calls += 1
                record.first = min(record.first, call.timestamp)
                record.last = max(record.last, call.timestamp)
                sessions[id] = record
            }
        }
        for key in days.keys { days[key]!.sessions.sort() }
        for id in sessions.keys {
            sessions[id]!.title = title(for: id)
            sessions[id]!.folder = folders[id]
            sessions[id]!.remote = remoteSessions.contains(id)
        }
        return (days, sessions)
    }

    /// `plan` is Claude's own usage, when Claude Code has reported it. It sets the windows exactly.
    func scan(now: Date = Date(), plan: PlanUsage? = nil) -> WeekSnapshot {
        let week = ClaudeWeek.bounds(containing: now, reset: plan?.week?.resetsAt, calendar: calendar)
        if week.start != weekStart {
            forgetEverything()
            weekStart = week.start
        }

        // A day before the week starts, so a window running across the reset is still found.
        let oldestRelevant = week.start.addingTimeInterval(-86_400)
        for file in logFiles() where file.modified >= oldestRelevant {
            let offset = offsets[file.path] ?? 0
            if file.size < offset {
                // A log shrank, so its offset and past counts can't be trusted. Start over.
                forgetEverything()
                return scan(now: now, plan: plan)
            }
            if file.size > offset {
                offsets[file.path] = ingest(file.path, from: offset)
            }
        }

        var snapshot = WeekSnapshot(weekStart: week.start, weekEnd: week.end)
        var models: Set<String> = []
        for call in calls.values where call.timestamp >= week.start && call.timestamp < week.end {
            snapshot.totals += call.totals
            snapshot.apiCalls += 1
            if call.totals.total > 0, let model = call.model { models.insert(model) }
        }
        snapshot.unpricedModels = models.filter { APIPricing.rates(for: $0) == nil }.sorted()
        snapshot.weekKnown = plan?.week != nil
        if let limit = plan?.week, limit.isCurrent(at: now) {
            snapshot.weekPercent = limit.percent
            snapshot.weekPercentAt = limit.seenAt
        }
        if let limit = plan?.session, limit.isCurrent(at: now) {
            snapshot.session = window(endingAt: limit.resetsAt, now: now)
            snapshot.sessionPercent = limit.percent
            snapshot.sessionPercentAt = limit.seenAt
        } else {
            snapshot.session = currentSession(now: now)
        }
        snapshot.liveSessions = liveSessions()
        snapshot.openSessions = snapshot.liveSessions.count
        snapshot.workingSessions = snapshot.liveSessions.filter(\.working).count
        return snapshot
    }

    /// The window Claude reports, filled with the logged calls that fall inside it.
    private func window(endingAt end: Date, now: Date) -> SessionWindow {
        var window = SessionWindow(start: end.addingTimeInterval(-SessionWindow.length))
        for call in calls.values where call.totals.total > 0 && call.timestamp >= window.start && call.timestamp <= now {
            window.totals += call.totals
            window.apiCalls += 1
        }
        return window
    }

    /// Replays calls in order to find where each window opened, since a window's start depends
    /// on when the one before it ended.
    private func currentSession(now: Date) -> SessionWindow? {
        var window: SessionWindow?
        let realCalls = calls.values.filter { $0.totals.total > 0 && $0.timestamp <= now }
        for call in realCalls.sorted(by: { $0.timestamp < $1.timestamp }) {
            if window == nil || call.timestamp >= window!.end {
                window = SessionWindow(start: call.timestamp)
            }
            window!.totals += call.totals
            window!.apiCalls += 1
        }
        guard let window, window.end > now else { return nil }
        return window
    }

    private func forgetEverything() {
        offsets = [:]
        calls = [:]
        aiTitles = [:]
        customTitles = [:]
        folders = [:]
        firstPrompts = [:]
        remoteSessions = []
    }

    /// The name to show: one set with /rename, then Claude Code's own, then the first prompt.
    /// Claude Code writes no title for Remote Control conversations, so they get the prompt.
    private func title(for id: String) -> String? {
        customTitles[id] ?? aiTitles[id] ?? firstPrompts[id]
    }

    /// The conversation a log belongs to. Its own log is `<session id>.jsonl`, and its subagents
    /// log to `<session id>/subagents/*.jsonl`.
    static func sessionID(forLog path: String) -> String {
        let parts = path.split(separator: "/")
        if parts.count >= 3, parts[parts.count - 2] == "subagents" {
            return String(parts[parts.count - 3])
        }
        return ((parts.last.map(String.init) ?? "") as NSString).deletingPathExtension
    }

    private func logFiles() -> [(path: String, size: UInt64, modified: Date)] {
        let projects = claudeDirectory.appendingPathComponent("projects")
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: keys) else {
            return []
        }
        var files: [(path: String, size: UInt64, modified: Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize, let modified = values.contentModificationDate else { continue }
            files.append((url.path, UInt64(size), modified))
        }
        return files
    }

    /// Parses complete lines from `offset` on and returns the offset to resume from. A line
    /// Claude Code is halfway through writing has no newline yet, so it waits for the next scan.
    private func ingest(_ path: String, from offset: UInt64) -> UInt64 {
        guard let handle = FileHandle(forReadingAtPath: path) else { return offset }
        let source = LogSource(session: Self.sessionID(forLog: path), isSubagent: path.contains("/subagents/"))
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return offset }

        var resumeAt = offset
        var pending = Data()
        var finished = false
        while !finished {
            // Each read is autoreleased. Without draining here, a first scan holds every byte it read.
            autoreleasepool {
                guard let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty else {
                    finished = true
                    return
                }
                pending.append(chunk)
                let used = consumeLines(in: pending, from: source)
                resumeAt += UInt64(used)
                pending = Data(pending.dropFirst(used))
            }
        }
        return resumeAt
    }

    private struct LogSource {
        let session: String
        let isSubagent: Bool
    }

    /// Returns how many bytes of `data` made up complete lines.
    private func consumeLines(in data: Data, from source: LogSource) -> Int {
        // Quotes inside a logged string are escaped, so these only match real keys.
        let marker = Array("\"usage\":{".utf8)
        let titleMarker = Array("Title\":\"".utf8) // "aiTitle":" and "customTitle":"
        let userMarker = Array("\"type\":\"user\"".utf8)
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            guard let base = bytes.baseAddress else { return 0 }
            var position = 0
            while position < bytes.count, let newline = memchr(base + position, 0x0A, bytes.count - position) {
                let start = base + position
                let length = start.distance(to: UnsafeRawPointer(newline))
                if memmem(start, length, marker, marker.count) != nil {
                    record(line: Data(bytes: start, count: length), from: source)
                } else if !source.isSubagent, memmem(start, length, titleMarker, titleMarker.count) != nil {
                    recordTitle(line: Data(bytes: start, count: length), session: source.session)
                } else if !source.isSubagent, firstPrompts[source.session] == nil,
                          memmem(start, length, userMarker, userMarker.count) != nil {
                    // Only until a conversation's first prompt is found: later user lines are
                    // mostly tool results, some of them large.
                    recordPrompt(line: Data(bytes: start, count: length), session: source.session)
                }
                position += length + 1
            }
            return position
        }
    }

    private func record(line: Data, from source: LogSource) {
        guard let entry = try? JSONDecoder().decode(LogLine.self, from: line),
              entry.type == "assistant",
              let messageID = entry.message?.id,
              let usage = entry.message?.usage,
              let stamp = entry.timestamp,
              let timestamp = timestampFormatter.date(from: stamp) else { return }

        let key = "\(messageID)|\(entry.requestId ?? "")"
        var call = calls[key] ?? Call(timestamp: timestamp, totals: TokenTotals())
        // Streaming lines report a growing count for the same call, so keep the largest.
        call.totals.input = max(call.totals.input, usage.input_tokens ?? 0)
        call.totals.output = max(call.totals.output, usage.output_tokens ?? 0)
        call.totals.cacheWrite = max(call.totals.cacheWrite, usage.cache_creation_input_tokens ?? 0)
        call.totals.cacheRead = max(call.totals.cacheRead, usage.cache_read_input_tokens ?? 0)
        call.timestamp = min(call.timestamp, timestamp)
        if let model = entry.message?.model { call.model = model }
        call.cacheWrite1h = max(call.cacheWrite1h, usage.cache_creation?.ephemeral_1h_input_tokens ?? 0)
        call.webSearches = max(call.webSearches, usage.server_tool_use?.web_search_requests ?? 0)
        if usage.speed == "fast" { call.fast = true }
        if usage.inference_geo == "us" { call.usOnly = true }
        call.cost = APIPricing.parts(
            model: call.model, input: call.totals.input, output: call.totals.output,
            cacheWrite: call.totals.cacheWrite, cacheWrite1h: call.cacheWrite1h, cacheRead: call.totals.cacheRead,
            webSearches: call.webSearches, fast: call.fast, usOnly: call.usOnly)
        call.totals.apiCost = call.cost.total
        if let cwd = entry.cwd, !source.isSubagent { folders[source.session] = cwd }
        if entry.entrypoint == "sdk-cli" { remoteSessions.insert(source.session) }
        if !call.sessions.contains(source.session) { call.sessions.append(source.session) }
        calls[key] = call
    }

    private func recordPrompt(line: Data, session: String) {
        guard let entry = try? JSONDecoder().decode(UserLine.self, from: line),
              entry.type == "user", entry.isMeta != true,
              let text = entry.message?.content?.text,
              let title = Self.promptTitle(text) else { return }
        firstPrompts[session] = title
    }

    /// A prompt as a one-line title. A slash command shows as the command and its arguments.
    /// Nil for text Claude Code adds itself, such as command output, so the next prompt is used.
    static func promptTitle(_ text: String) -> String? {
        func tag(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"),
                  let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound])
        }
        var title: String
        if let command = tag("command-name") {
            title = command + " " + (tag("command-args") ?? "")
        } else if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            return nil
        } else {
            title = text
        }
        title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !title.isEmpty else { return nil }
        return title.count > 100 ? String(title.prefix(99)) + "…" : title
    }

    /// Claude Code rewrites its title for a conversation as it goes, so the last one wins.
    /// A title the user set with /rename beats the generated one.
    private func recordTitle(line: Data, session: String) {
        guard let entry = try? JSONDecoder().decode(TitleLine.self, from: line) else { return }
        if entry.type == "custom-title", let title = entry.customTitle, !title.isEmpty {
            customTitles[session] = title
        } else if entry.type == "ai-title", let title = entry.aiTitle, !title.isEmpty {
            aiTitles[session] = title
        }
    }

    /// Running Claude Code terminals, from the per-process files in ~/.claude/sessions, each
    /// with the tokens its conversation has used.
    private func liveSessions() -> [LiveSession] {
        let directory = claudeDirectory.appendingPathComponent("sessions")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var live: [String: LiveSession] = [:]
        for name in names.sorted() where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let file = try? JSONDecoder().decode(SessionFile.self, from: data),
                  file.kind == "interactive",
                  kill(file.pid, 0) == 0 || errno == EPERM else { continue }
            let id = file.sessionId ?? name
            live[id] = LiveSession(
                id: id,
                pid: file.pid,
                title: title(for: id),
                folder: file.cwd ?? "",
                working: file.status == "busy",
                needsYou: file.status == "waiting" || file.status == "blocked",
                startedAt: file.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) })
            if sshLogins[file.pid] == nil { sshLogins[file.pid] = SSHLogin(pid: file.pid) }
            live[id]!.overSSH = sshLogins[file.pid]!.overSSH
            live[id]!.sshFrom = sshLogins[file.pid]!.from
            live[id]!.remote = file.bridgeSessionId != nil || file.entrypoint == "sdk-cli"
        }
        let livePIDs = Set(live.values.map(\.pid))
        sshLogins = sshLogins.filter { livePIDs.contains($0.key) }
        if !live.isEmpty {
            for call in calls.values {
                for id in call.sessions where live[id] != nil {
                    live[id]!.totals += call.totals
                    live[id]!.apiCalls += 1
                }
            }
        }
        return live.values.sorted {
            $0.totals.total != $1.totals.total ? $0.totals.total > $1.totals.total : $0.id < $1.id
        }
    }
}

private struct LogLine: Decodable {
    struct Message: Decodable {
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?
            struct CacheCreation: Decodable {
                let ephemeral_1h_input_tokens: Int?
            }
            struct ServerTools: Decodable {
                let web_search_requests: Int?
            }
            let cache_creation: CacheCreation?
            let server_tool_use: ServerTools?
            let speed: String?
            let inference_geo: String?
        }
        let id: String?
        let model: String?
        let usage: Usage?
    }
    let type: String?
    let timestamp: String?
    let requestId: String?
    let cwd: String?
    let entrypoint: String?
    let message: Message?
}

/// A user line, read for a conversation's first prompt. `content` is a string for typed text
/// and a list of blocks otherwise.
private struct UserLine: Decodable {
    struct Message: Decodable {
        struct Content: Decodable {
            let text: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let string = try? container.decode(String.self) {
                    text = string
                } else if let blocks = try? container.decode([Block].self) {
                    text = blocks.first { $0.type == "text" }?.text
                } else {
                    text = nil
                }
            }
        }
        struct Block: Decodable {
            let type: String?
            let text: String?
        }
        let content: Content?
    }
    let type: String?
    let isMeta: Bool?
    let message: Message?
}

private struct TitleLine: Decodable {
    let type: String?
    let aiTitle: String?
    let customTitle: String?
}

private struct SessionFile: Decodable {
    let pid: Int32
    let sessionId: String?
    let cwd: String?
    let kind: String?
    let status: String?
    let startedAt: Double?
    let entrypoint: String?
    /// Set for a Remote Control conversation.
    let bridgeSessionId: String?
}

// MARK: - Terminals

enum ProcessTerminal {
    /// The terminal device a process is attached to, such as `/dev/ttys002`. Nil when it has
    /// none or has exited.
    static func tty(ofProcess pid: Int32) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let device = info.kp_eproc.e_tdev
        guard device != -1, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// True when one of the process's parents is the SSH server (`sshd`, or `sshd-session` on
    /// macOS 15 and later), which means it was started from an SSH login.
    static func isOverSSH(pid: Int32) -> Bool {
        var current = pid
        for _ in 0..<32 {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name.hasPrefix("sshd") { return true }
            let parent = info.kp_eproc.e_ppid
            if parent <= 1 || parent == current { return false }
            current = parent
        }
        return false
    }
}

/// Whether a process was started from an SSH login, and the machine that logged in.
struct SSHLogin {
    var overSSH = false
    var from: String?

    init(overSSH: Bool, from: String?) {
        self.overSSH = overSSH
        self.from = from
    }

    init(pid: Int32) {
        guard ProcessTerminal.isOverSSH(pid: pid) else { return }
        overSSH = true
        if let address = ProcessTerminal.sshClientAddress(pid: pid) {
            from = Tailnet.machineName(of: address) ?? address
        }
    }
}

extension ProcessTerminal {
    /// The address an SSH login came from, the first field of `SSH_CONNECTION` (or the older
    /// `SSH_CLIENT`) in the process's environment. Readable for processes of the same user.
    static func sshClientAddress(pid: Int32) -> String? {
        guard let args = processArguments(pid: pid) else { return nil }
        let environment = environment(fromProcArgs: args)
        guard let value = environment["SSH_CONNECTION"] ?? environment["SSH_CLIENT"],
              let address = value.split(separator: " ").first else { return nil }
        return String(address)
    }

    /// The raw `KERN_PROCARGS2` block: argc, the executable path, the arguments, then the
    /// environment, each string NUL-terminated.
    static func processArguments(pid: Int32) -> Data? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return Data(buffer.prefix(size))
    }

    /// The environment variables in a `KERN_PROCARGS2` block.
    static func environment(fromProcArgs data: Data) -> [String: String] {
        let bytes = [UInt8](data)
        guard bytes.count > 4 else { return [:] }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        func skipString() { while index < bytes.count, bytes[index] != 0 { index += 1 } }
        func skipNULs() { while index < bytes.count, bytes[index] == 0 { index += 1 } }
        skipString()  // The executable path, padded with NULs.
        skipNULs()
        for _ in 0..<max(0, argc) {
            skipString()
            index += 1
        }
        var environment: [String: String] = [:]
        while index < bytes.count, bytes[index] != 0 {
            let start = index
            skipString()
            let entry = String(decoding: bytes[start..<index], as: UTF8.self)
            index += 1
            if let equals = entry.firstIndex(of: "=") {
                environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
            }
        }
        return environment
    }
}

/// Names tailnet machines by address through the Tailscale app's command line.
enum Tailnet {
    static let cli = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

    private static let lock = NSLock()
    private static var names: [String: String] = [:]

    /// The tailnet's short name for the machine at `address`, such as "my-laptop". Nil when
    /// Tailscale isn't installed, is off, or doesn't know the address. Found names are kept.
    static func machineName(of address: String) -> String? {
        lock.lock()
        let known = names[address]
        lock.unlock()
        if let known { return known }
        guard FileManager.default.isExecutableFile(atPath: cli) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["whois", "--json", address]
        // Without TERM (or SHLVL) the app's binary thinks it was opened as the app and tries to
        // start its window, failing with "The Tailscale GUI failed to start". launchd, which
        // runs Token Counter at login, sets neither.
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = environment["TERM"] ?? "dumb"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let name = machineName(fromWhois: data) else { return nil }
        lock.lock()
        names[address] = name
        lock.unlock()
        return name
    }

    /// The short name in `tailscale whois --json` output: Node.ComputedName, or the first part
    /// of Node.Name ("my-laptop.example.ts.net.").
    static func machineName(fromWhois data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let node = json["Node"] as? [String: Any] else { return nil }
        if let computed = node["ComputedName"] as? String, !computed.isEmpty { return computed }
        if let name = node["Name"] as? String, let first = name.split(separator: ".").first {
            return String(first)
        }
        return nil
    }
}

// MARK: - Formatting

enum Format {
    static func tokens(_ count: Int) -> String {
        switch count {
        case 999_950_000...: return String(format: "%.2fB", Double(count) / 1_000_000_000)
        case 999_950...: return String(format: "%.1fM", Double(count) / 1_000_000)
        case 1_000...: return String(format: "%.1fK", Double(count) / 1_000)
        default: return String(count)
        }
    }

    /// Dollars: "$0.42", "$38.10", "$1,204".
    static func dollars(_ amount: Double) -> String {
        if amount >= 999.5 {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return "$" + (formatter.string(from: NSNumber(value: amount.rounded())) ?? String(Int(amount.rounded())))
        }
        return String(format: "$%.2f", amount)
    }

    /// A time to come: "2:40 PM" today, "Sun 2:40 PM" on another day.
    static func moment(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "h:mm a" : "EEE h:mm a"
        return formatter.string(from: date)
    }

    /// How long ago, in the largest whole unit: "45s", "12m", "3h", "2d".
    static func age(seconds: Int) -> String {
        let elapsed = max(0, seconds)
        switch elapsed {
        case 86_400...: return "\(elapsed / 86_400)d"
        case 3_600...: return "\(elapsed / 3_600)h"
        case 60...: return "\(elapsed / 60)m"
        default: return "\(elapsed)s"
        }
    }

    static func countdown(seconds: Int) -> String {
        let remaining = max(0, seconds)
        let (days, hours, minutes) = (remaining / 86_400, remaining % 86_400 / 3_600, remaining % 3_600 / 60)
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m \(remaining % 60)s"
    }
}
