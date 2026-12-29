import Foundation

// Checks the counting logic against small fixture logs. Run with ./test.sh

var failures = 0

func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    if actual == expected {
        print("ok    \(label)")
    } else {
        failures += 1
        print("FAIL  \(label): got \(actual), expected \(expected)")
    }
}

var denver = Calendar(identifier: .gregorian)
denver.timeZone = TimeZone(identifier: "America/Denver")!

func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

func usageLine(id: String, request: String = "req", at time: String, input: Int = 0, output: Int = 0,
               cacheWrite: Int = 0, cacheRead: Int = 0, type: String = "assistant") -> String {
    """
    {"type":"\(type)","timestamp":"\(time)","requestId":"\(request)","message":{"id":"\(id)","usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_creation_input_tokens":\(cacheWrite),"cache_read_input_tokens":\(cacheRead)}}}

    """
}

/// A throwaway ~/.claude holding one project directory.
final class Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var project: URL { root.appendingPathComponent("projects/demo") }
    lazy var scanner = UsageScanner(claudeDirectory: root, calendar: denver)

    init() { try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, _ text: String) {
        let file = project.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: file, atomically: false, encoding: .utf8)
    }

    func append(_ name: String, _ text: String) {
        let handle = try! FileHandle(forWritingTo: project.appendingPathComponent(name))
        handle.seekToEndOfFile()
        handle.write(text.data(using: .utf8)!)
        try! handle.close()
    }
}

let midWeek = date("2026-10-29T18:00:00Z")
let inWeek = "2026-10-29T17:00:00.000Z"

/// This account's week resets Tuesday 5am in Denver.
let reset = date("2026-10-27T11:00:00Z")
func planAt(_ week: Double = 0) -> PlanUsage {
    PlanUsage(session: nil, week: .init(percent: week, resetsAt: reset, seenAt: reset))
}

// Week boundaries in Denver. Clocks went back on Sunday 2026-11-01.
let current = ClaudeWeek.bounds(containing: date("2026-11-02T15:39:00Z"), reset: reset, calendar: denver)
expect(current.start, date("2026-10-27T11:00:00Z"), "week starts Tuesday 5am MDT")
expect(current.end, date("2026-11-03T12:00:00Z"), "week ends Tuesday 5am MST")
expect(current.end.timeIntervalSince(current.start), 169 * 3600, "the clock-change week is 169 hours")
let atReset = ClaudeWeek.bounds(containing: date("2026-11-03T12:00:00Z"), reset: reset, calendar: denver)
expect(atReset.start, date("2026-11-03T12:00:00Z"), "the reset instant belongs to the new week")
expect(atReset.end, date("2026-11-10T12:00:00Z"), "and that week ends a week later")
let beforeReset = ClaudeWeek.bounds(containing: date("2026-11-03T11:59:59Z"), reset: reset, calendar: denver)
expect(beforeReset.end, date("2026-11-03T12:00:00Z"), "one second before reset is the old week")
let fromLater = ClaudeWeek.bounds(containing: midWeek, reset: date("2026-11-17T12:00:00Z"), calendar: denver)
expect(fromLater.start, date("2026-10-27T11:00:00Z"), "a later reset time gives the same weeks")
let unknown = ClaudeWeek.bounds(containing: midWeek, reset: nil, calendar: denver)
expect(unknown.start, date("2026-10-26T06:00:00Z"), "with no reset time known, weeks start Monday at midnight")
expect(unknown.end, date("2026-11-02T07:00:00Z"), "and end the next Monday")

// Streaming writes the same call on several lines with growing counts.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "m1", at: inWeek, input: 5, output: 10, cacheRead: 100)
        + usageLine(id: "m1", at: "2026-10-29T17:00:01.000Z", input: 5, output: 40, cacheRead: 100)
        + usageLine(id: "m1", at: "2026-10-29T17:00:02.000Z", input: 5, output: 90, cacheRead: 100))
    let s = f.scanner.scan(now: midWeek, plan: planAt())
    expect(s.apiCalls, 1, "streamed lines count as one call")
    expect(s.totals, TokenTotals(input: 5, output: 90, cacheWrite: 0, cacheRead: 100), "the largest count wins")
    expect(s.totals.total, 195, "total adds all four kinds")
    expect(s.totals.excludingCacheReads, 95, "excluding cache reads")
}

// A resumed session copies messages into another file, and subagents log to subfolders.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "m1", at: inWeek, output: 10))
    f.write("b.jsonl", usageLine(id: "m1", at: inWeek, output: 10) + usageLine(id: "m2", at: inWeek, output: 7))
    f.write("a/subagents/agent.jsonl", usageLine(id: "m3", at: inWeek, output: 3))
    let s = f.scanner.scan(now: midWeek, plan: planAt())
    expect(s.apiCalls, 3, "copied messages count once and subagent logs are included")
    expect(s.totals.output, 20, "output across files")
}

// Claude Code can be mid-write when a scan lands.
do {
    let f = Fixture()
    let line = usageLine(id: "m1", at: inWeek, output: 10)
    let cut = line.index(line.startIndex, offsetBy: 60)
    f.write("a.jsonl", String(line[..<cut]))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).apiCalls, 0, "a half-written line is not counted yet")
    f.append("a.jsonl", String(line[cut...]))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 10, "it counts once finished")
    f.append("a.jsonl", usageLine(id: "m2", at: inWeek, output: 5))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 15, "appended lines are picked up")
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 15, "and an unchanged file adds nothing")
}

// Lines that look like usage but aren't.
do {
    let f = Fixture()
    f.write("a.jsonl", "not json \"usage\":{\n"
        + usageLine(id: "m1", at: inWeek, output: 999, type: "user")
        + #"{"type":"assistant","timestamp":"2026-10-29T17:00:00.000Z","message":{"id":"m2","content":"the \"usage\":{ text"}}"# + "\n"
        + usageLine(id: "m3", at: inWeek, output: 4))
    let s = f.scanner.scan(now: midWeek, plan: planAt())
    expect(s.apiCalls, 1, "junk lines are skipped without losing the good one")
    expect(s.totals.output, 4, "only real usage counts")
}

// Week edges: 2026-10-27T11:00Z is the reset that opened this week.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "before", at: "2026-10-27T10:59:59.999Z", output: 1000)
        + usageLine(id: "first", at: "2026-10-27T11:00:00.000Z", output: 1))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 1, "last week's tokens are excluded")
}

// The counter carries on running past the reset.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "old", at: inWeek, output: 50))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 50, "before the reset")
    f.append("a.jsonl", usageLine(id: "new", at: "2026-11-03T13:00:00.000Z", output: 8))
    try! FileManager.default.setAttributes([.modificationDate: date("2026-11-03T13:00:00Z")],
                                           ofItemAtPath: f.project.appendingPathComponent("a.jsonl").path)
    let next = f.scanner.scan(now: date("2026-11-03T14:00:00Z"), plan: planAt())
    expect(next.totals.output, 8, "after the reset only the new week counts")
    expect(next.weekEnd, date("2026-11-10T12:00:00Z"), "and the countdown moves on")
}

// A log that gets shorter invalidates the saved position.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "m1", at: inWeek, output: 50) + usageLine(id: "m2", at: inWeek, output: 60))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 110, "before truncation")
    f.write("a.jsonl", usageLine(id: "m3", at: inWeek, output: 7))
    expect(f.scanner.scan(now: midWeek, plan: planAt()).totals.output, 7, "a shrunken log is re-read from the start")
}

// Running sessions, from the per-process files.
do {
    let f = Fixture()
    let sessions = f.root.appendingPathComponent("sessions")
    try! FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    let me = ProcessInfo.processInfo.processIdentifier
    let files = [
        "1.json": #"{"pid":\#(me),"kind":"interactive","status":"busy"}"#,
        "2.json": #"{"pid":\#(me),"kind":"interactive","status":"idle"}"#,
        "3.json": #"{"pid":\#(me),"kind":"background","status":"busy"}"#,
        "4.json": #"{"pid":999999,"kind":"interactive","status":"busy"}"#,
    ]
    for (name, text) in files {
        try! text.write(to: sessions.appendingPathComponent(name), atomically: false, encoding: .utf8)
    }
    let s = f.scanner.scan(now: midWeek, plan: planAt())
    expect(s.openSessions, 2, "open counts live interactive sessions only")
    expect(s.workingSessions, 1, "working counts busy ones")
}

// Each open terminal gets its own conversation's tokens and title.
do {
    let f = Fixture()
    let sessions = f.root.appendingPathComponent("sessions")
    try! FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    let me = ProcessInfo.processInfo.processIdentifier
    let files = [
        "1.json": #"{"pid":\#(me),"sessionId":"s-one","cwd":"/tmp/site","kind":"interactive","status":"busy","startedAt":1793300000000}"#,
        "2.json": #"{"pid":\#(me),"sessionId":"s-two","cwd":"/tmp","kind":"interactive","status":"idle"}"#,
        "3.json": #"{"pid":999999,"sessionId":"s-gone","kind":"interactive","status":"idle"}"#,
    ]
    for (name, text) in files {
        try! text.write(to: sessions.appendingPathComponent(name), atomically: false, encoding: .utf8)
    }
    f.write("s-one.jsonl", usageLine(id: "m1", at: inWeek, output: 10, cacheRead: 100)
        + #"{"type":"ai-title","aiTitle":"First guess","sessionId":"s-one"}"# + "\n"
        + #"{"type":"ai-title","aiTitle":"Fix the header","sessionId":"s-one"}"# + "\n")
    f.write("s-one/subagents/agent-a.jsonl", usageLine(id: "m2", at: inWeek, output: 5)
        + #"{"type":"ai-title","aiTitle":"Subagent title","sessionId":"s-one"}"# + "\n")
    f.write("s-two.jsonl", usageLine(id: "m1", at: inWeek, output: 10, cacheRead: 100)
        + usageLine(id: "m3", at: inWeek, output: 1)
        + #"{"type":"ai-title","aiTitle":"Generated","sessionId":"s-two"}"# + "\n"
        + #"{"type":"custom-title","customTitle":"My name","sessionId":"s-two"}"# + "\n")
    f.write("s-gone.jsonl", usageLine(id: "m9", at: inWeek, output: 500))

    let s = f.scanner.scan(now: midWeek, plan: planAt())
    expect(s.liveSessions.map(\.id), ["s-one", "s-two"], "closed terminals are left out, biggest first")
    expect(s.liveSessions.first?.totals.total, 115, "a session includes its subagents")
    expect(s.liveSessions.first?.apiCalls, 2, "and counts each call once")
    expect(s.liveSessions.first?.title, "Fix the header", "the latest title wins, subagent titles ignored")
    expect(s.liveSessions.first?.working, true, "busy means working")
    expect(s.liveSessions.first?.folder, "/tmp/site", "the folder it runs in")
    expect(s.liveSessions.first?.startedAt, Date(timeIntervalSince1970: 1_793_300_000), "start time from milliseconds")
    expect(s.liveSessions.last?.totals.total, 111, "a resumed copy of a call counts for both conversations")
    expect(s.liveSessions.last?.title, "My name", "a /rename title beats the generated one")
    expect(s.totals.total, 616, "the week still counts the shared call once")
    expect(UsageScanner.sessionID(forLog: "/x/projects/p/abc.jsonl"), "abc", "session id from a log name")
    expect(UsageScanner.sessionID(forLog: "/x/projects/p/abc/subagents/agent-1.jsonl"), "abc", "and from a subagent log")
}

// The 5-hour window opens at the first call and closes five hours later.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "m1", at: "2026-10-29T10:00:00.000Z", output: 100)
        + usageLine(id: "m2", at: "2026-10-29T14:59:59.000Z", output: 10)
        + usageLine(id: "m3", at: "2026-10-29T15:00:00.000Z", output: 5))
    f.write("b.jsonl", usageLine(id: "m4", at: "2026-10-29T17:00:00.000Z", output: 7))

    let first = f.scanner.scan(now: date("2026-10-29T14:00:00Z"), plan: planAt()).session
    expect(first?.start, date("2026-10-29T10:00:00Z"), "a window starts at its first call, not on the hour")
    expect(first?.end, date("2026-10-29T15:00:00Z"), "and ends five hours later")
    expect(first?.totals.output, 100, "calls after `now` aren't in it yet")

    let inFirst = f.scanner.scan(now: date("2026-10-29T14:59:59Z"), plan: planAt()).session
    expect(inFirst?.totals.output, 110, "a call just before the end is in that window")

    let second = f.scanner.scan(now: date("2026-10-29T18:00:00Z"), plan: planAt())
    expect(second.session?.start, date("2026-10-29T15:00:00Z"), "a call at the end opens the next window")
    expect(second.session?.end, date("2026-10-29T20:00:00Z"), "which runs five hours from then")
    expect(second.session?.totals.output, 12, "only that window's calls count, across all files")
    expect(second.session?.apiCalls, 2, "each call once")
    expect(second.totals.output, 122, "the week total is unaffected")

    let ended = f.scanner.scan(now: date("2026-10-29T20:00:00Z"), plan: planAt())
    expect(ended.session, nil, "no window once five hours are up")
    expect(ended.totals.output, 122, "and the week total stays")
}

// A logged line with no tokens, such as a local error, isn't a message to Claude.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "synthetic", at: "2026-10-29T10:00:00.000Z")
        + usageLine(id: "m1", at: "2026-10-29T12:00:00.000Z", output: 9))
    let s = f.scanner.scan(now: date("2026-10-29T13:00:00Z"), plan: planAt())
    expect(s.session?.start, date("2026-10-29T12:00:00Z"), "empty calls don't open a window")
}

// A window can straddle the weekly reset. Its log may also predate the week.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "m1", at: "2026-10-27T09:00:00.000Z", output: 30))
    f.write("b.jsonl", usageLine(id: "m2", at: "2026-10-27T12:00:00.000Z", output: 4))
    try! FileManager.default.setAttributes([.modificationDate: date("2026-10-27T09:00:00Z")],
                                           ofItemAtPath: f.project.appendingPathComponent("a.jsonl").path)
    let s = f.scanner.scan(now: date("2026-10-27T13:00:00Z"), plan: planAt())
    expect(s.session?.start, date("2026-10-27T09:00:00Z"), "the window opened before the weekly reset")
    expect(s.session?.totals.output, 34, "so it counts tokens from both weeks")
    expect(s.totals.output, 4, "while the week counts only its own")
}

// The limits Claude Code hands its status line, in the documented shape.
func statusJSON(session: String?, week: String?) -> Data {
    let limits = [session.map { "\"five_hour\":\($0)" }, week.map { "\"seven_day\":\($0)" }].compactMap { $0 }
    return Data("{\"model\":{\"id\":\"x\"},\"rate_limits\":{\(limits.joined(separator: ","))}}".utf8)
}
func limitJSON(_ percent: Double, _ resets: String) -> String {
    "{\"used_percentage\":\(percent),\"resets_at\":\(Int(date(resets).timeIntervalSince1970))}"
}
let sessionEnd = "2026-10-29T15:50:00Z", weekEnd = "2026-11-03T12:00:00Z"
let plan = PlanUsage.parse(statusLine: statusJSON(session: limitJSON(7, sessionEnd), week: limitJSON(44, weekEnd)),
                           now: date("2026-10-29T13:00:00Z"))!
expect(plan.session?.percent, 7, "session percent")
expect(plan.week?.resetsAt, date(weekEnd), "week reset time")
expect(PlanUsage.parse(statusLine: Data("{\"model\":{}}".utf8)), nil, "no limits before the first reply")
expect(PlanUsage.parse(statusLine: Data("nonsense".utf8)), nil, "or from bad input")
expect(PlanUsage.parse(statusLine: statusJSON(session: nil, week: limitJSON(3, weekEnd)))?.session, nil, "either limit can be missing")

// Several sessions report at once, some with old numbers.
do {
    let now = date("2026-10-29T13:05:00Z")
    func report(_ percent: Double, _ resets: String) -> PlanUsage {
        PlanUsage(session: .init(percent: percent, resetsAt: date(resets), seenAt: now), week: nil)
    }
    expect(plan.merged(with: report(9, sessionEnd)).session?.percent, 9, "a higher percent is newer")
    expect(plan.merged(with: report(5, sessionEnd)), plan, "a lower one is an idle session repeating itself")
    expect(plan.merged(with: report(1, "2026-10-29T20:50:00Z")).session?.percent, 1, "a later window replaces the old one")
    expect(plan.merged(with: report(90, "2026-10-29T10:50:00Z")), plan, "an earlier window is ignored")
    expect(plan.merged(with: report(9, "2026-10-29T15:50:02Z")).session?.resetsAt, date(sessionEnd), "a wobble doesn't move the window")
    expect(plan.merged(with: report(9, sessionEnd)).week, plan.week, "a missing week keeps the saved one")
}

// Claude's reset time overrides the window guessed from the logs.
do {
    let f = Fixture()
    f.write("a.jsonl", usageLine(id: "m1", at: "2026-10-29T09:00:00.000Z", output: 100)
        + usageLine(id: "m2", at: "2026-10-29T11:00:00.000Z", output: 10)
        + usageLine(id: "m3", at: "2026-10-29T12:30:00.000Z", output: 5))
    let now = date("2026-10-29T13:00:00Z")
    let guess = f.scanner.scan(now: now)
    expect(guess.session?.start, date("2026-10-29T09:00:00Z"), "the logs guess 9:00")
    expect(guess.weekKnown, false, "and the week is a guess too")

    let s = f.scanner.scan(now: now, plan: plan)
    expect(s.session?.end, plan.session!.resetsAt, "Claude's reset time is the window's end")
    expect(s.session?.start, plan.session!.resetsAt.addingTimeInterval(-5 * 3600), "and it started five hours earlier")
    expect(s.session?.totals.output, 15, "only calls inside Claude's window count")
    expect(s.sessionPercent, 7, "with Claude's percent")
    expect(s.weekPercent, 44, "and the week's")
    expect(s.weekKnown, true, "and the week is known")
    expect(s.weekEnd, date(weekEnd), "ending when Claude says")
    expect(s.totals.output, 115, "the week total still comes from the logs")

    let later = f.scanner.scan(now: date("2026-10-29T16:00:00Z"), plan: plan)
    expect(later.sessionPercent, nil, "a window that has since ended shows no percent")
    expect(later.weekPercent, 44, "while the week keeps its own")

    let nextWeek = f.scanner.scan(now: date("2026-11-04T12:00:00Z"), plan: plan)
    expect(nextWeek.weekPercent, nil, "nor does a week that has ended")
    expect(nextWeek.weekStart, date(weekEnd), "but it still says when the next one began")
}

// Taking over Claude Code's status line, and giving it back.
do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = root.appendingPathComponent("settings.json")
    let line = StatusLine(settingsFile: settings, supportDirectory: root.appendingPathComponent("support"),
                          executable: "/Apps/It's Here.app/x")
    func json() -> NSDictionary { try! JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! NSDictionary }
    func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
    let input = statusJSON(session: limitJSON(23.5, sessionEnd), week: limitJSON(41.2, weekEnd))
    let now = date("2026-10-29T13:00:00Z")

    expect(line.command, #"'/Apps/It'\''s Here.app/x' --statusline"#, "the command is quoted for the shell")
    try! line.turnOn()
    expect(line.isOn, true, "turns on with no settings file")
    expect(text(line.respond(to: input, now: now)), "Session 24% · Week 41%", "and shows the limits")
    expect(PlanUsage.load(from: root.appendingPathComponent("support/limits.json"))?.session?.percent, 23.5, "which are saved")
    expect(text(line.respond(to: Data("{}".utf8), now: now)), "Session 24% · Week 41%", "a session with none yet shows the saved ones")
    try! line.turnOff()
    expect(json(), [:], "turning off takes the setting out")

    let theirs = #"{"model":"opus","statusLine":{"type":"command","command":"cat | wc -c | tr -d ' '","padding":2},"n":3650}"#
    try! theirs.write(to: settings, atomically: true, encoding: .utf8)
    let before = json()
    try! line.turnOn()
    try! line.turnOn()
    expect((json()["statusLine"] as? NSDictionary)?["padding"] as? Int, 2, "keeps an existing status line's padding")
    expect(json()["model"] as? String, "opus", "and every other setting")
    expect(text(line.respond(to: input, now: now)), "\(input.count)\n", "runs the existing status line with the same input")
    try! line.turnOff()
    expect(json(), before, "and puts it all back")

    try! line.turnOn()
    try! #"{"statusLine":{"type":"command","command":"other"}}"#.write(to: settings, atomically: true, encoding: .utf8)
    try! line.turnOff()
    expect((json()["statusLine"] as? NSDictionary)?["command"] as? String, "other", "leaves a newer status line alone")

    try! "{ not json".write(to: settings, atomically: true, encoding: .utf8)
    expect((try? line.turnOn()) == nil, true, "refuses a settings file it can't read")
    expect(try! String(contentsOf: settings, encoding: .utf8), "{ not json", "and doesn't touch it")
}

// Where a limit is heading.
do {
    let start = date("2026-10-29T10:00:00Z"), end = date("2026-10-29T15:00:00Z")
    func pace(_ percent: Double, _ at: String) -> Pace {
        Pace.of(percent: percent, start: start, end: end, at: date(at), minimum: 0.1)
    }
    expect(pace(20, "2026-10-29T12:30:00Z"), .lasts(finalPercent: 40), "20% at halfway finishes at 40%")
    expect(pace(80, "2026-10-29T12:00:00Z"), .runsOut(at: date("2026-10-29T12:30:00Z")), "80% in two hours runs out in 2.5")
    expect(pace(5, "2026-10-29T10:10:00Z"), .early, "ten minutes in is too early")
    expect(pace(0, "2026-10-29T12:00:00Z"), .lasts(finalPercent: 0), "no use finishes at 0%")
    expect(pace(100, "2026-10-29T10:10:00Z"), .reached, "a full limit is reached, however early")
    expect(pace(80, "2026-10-29T12:00:00Z").text(now: date("2026-10-29T12:01:00Z"), calendar: denver),
           "At this pace, runs out 6:30 AM", "and says when, in local time")
    expect(Pace.runsOut(at: date("2026-11-01T20:00:00Z")).text(now: start, calendar: denver),
           "At this pace, runs out Sun 1:00 PM", "with the day when it isn't today")
}

// Finding a session's terminal.
expect(ProcessTerminal.tty(ofProcess: 1), nil, "launchd has no terminal")
expect(ProcessTerminal.tty(ofProcess: 999_999), nil, "a process that doesn't exist has none")

// Where an SSH session came from.
do {
    func procArgs(argc: Int32, strings: [String], padding: Int = 3) -> Data {
        var data = withUnsafeBytes(of: argc) { Data($0) }
        for (index, string) in strings.enumerated() {
            data += Data(string.utf8) + Data([0])
            if index == 0 { data += Data(repeating: 0, count: padding) }  // after the exec path
        }
        return data + Data([0, 0])
    }
    let block = procArgs(argc: 2, strings: ["/usr/bin/claude", "claude", "--resume",
                                            "HOME=/Users/z", "SSH_CONNECTION=192.0.2.10 53596 192.0.2.20 22", "A=b=c"])
    let environment = ProcessTerminal.environment(fromProcArgs: block)
    expect(environment["SSH_CONNECTION"], "192.0.2.10 53596 192.0.2.20 22", "reads the environment after the arguments")
    expect(environment["A"], "b=c", "splits each variable at its first =")
    expect(environment["claude"], nil, "arguments aren't taken for variables")
    expect(ProcessTerminal.environment(fromProcArgs: Data([1, 0])), [:], "a short block reads as empty")
    expect(ProcessTerminal.sshClientAddress(pid: 999_999), nil, "a process that doesn't exist has no address")

    let whois = #"{"Node":{"Name":"my-laptop.example.ts.net.","ComputedName":"my-laptop"}}"#
    expect(Tailnet.machineName(fromWhois: Data(whois.utf8)), "my-laptop", "names the machine from whois")
    let noComputed = #"{"Node":{"Name":"big-desktop.example.ts.net."}}"#
    expect(Tailnet.machineName(fromWhois: Data(noComputed.utf8)), "big-desktop", "falls back to the DNS name's first part")
    expect(Tailnet.machineName(fromWhois: Data("peer not found".utf8)), nil, "no name from an error")
    expect(SSHLogin(pid: 999_999).overSSH, false, "a process that doesn't exist isn't over SSH")
}

// The newest models must not fall through to an older model's price.
expect(APIPricing.rates(for: "claude-opus-5-6")?.input, 4, "Opus 5.6 has its own price")
expect(APIPricing.rates(for: "claude-sonnet-5-6")?.cacheReadMultiplier, 0.05, "and so does Sonnet 5.6")

// A model with no price is named, never given another model's.
expect(APIPricing.rates(for: "claude-haiku-4-5-20251001")?.input, 1, "a dated id finds its price")
expect(APIPricing.rates(for: "claude-opus-5-99") == nil, true, "an unknown version doesn't borrow an older price")
expect(APIPricing.displayName("claude-opus-5-99-20270101"), "Opus 5.99", "readable model names")
do {
    let f = Fixture()
    func line(_ id: String, _ model: String, _ output: Int) -> String {
        usageLine(id: id, at: inWeek, output: output).replacingOccurrences(of: "\"usage\"", with: "\"model\":\"\(model)\",\"usage\"")
    }
    f.write("a.jsonl", line("m1", "claude-opus-5-6", 1_000_000) + line("m2", "claude-opus-5-99", 1_000_000)
        + line("m3", "<synthetic>", 0))
    let s = f.scanner.scan(now: midWeek)
    expect(s.unpricedModels, ["claude-opus-5-99"], "the scan names models with no price, ignoring empty calls")
    expect(s.totals.apiCost, 20, "and leaves them out of the dollars")
    expect(s.totals.output, 2_000_000, "but not out of the tokens")
}

// Display strings.
expect(Format.tokens(999), "999", "small counts stay exact")
expect(Format.tokens(950_200), "950.2K", "thousands")
expect(Format.tokens(999_960), "1.0M", "K rounds up into M")
expect(Format.tokens(702_408_126), "702.4M", "millions")
expect(Format.tokens(999_960_000), "1.00B", "M rounds up into B")
expect(Format.tokens(1_633_149_891), "1.63B", "billions")
expect(Format.countdown(seconds: 72_840), "20h 14m", "hours and minutes")
expect(Format.countdown(seconds: 200_000), "2d 7h", "days and hours")
expect(Format.countdown(seconds: 2_530), "42m 10s", "the last hour shows seconds")
expect(Format.countdown(seconds: -5), "0m 0s", "never negative")
expect(Format.age(seconds: 45), "45s", "age in seconds")
expect(Format.age(seconds: 3_599), "59m", "age in minutes")
expect(Format.age(seconds: 7_300), "2h", "age in hours")
expect(Format.age(seconds: 200_000), "2d", "age in days")

// What usage would cost at Claude API list prices.
func cents(_ dollars: Double) -> Int { Int((dollars * 100).rounded()) }
// Opus 5.5: $4 in, $20 out, 5m writes $5, 1h writes $8, reads $0.20 per million.
expect(cents(APIPricing.cost(model: "claude-opus-5-5", input: 1_000_000, output: 1_000_000, cacheWrite: 2_000_000,
                             cacheWrite1h: 1_000_000, cacheRead: 10_000_000)),
       100 * (4 + 20 + 5 + 8 + 2), "Opus 5.5 prices every kind of token")
expect(cents(APIPricing.cost(model: "claude-opus-4-8", input: 0, output: 0, cacheWrite: 0, cacheWrite1h: 0,
                             cacheRead: 1_000_000)), 50, "older models read the cache at 0.1x")
expect(cents(APIPricing.cost(model: "claude-opus-5-5", input: 0, output: 1_000_000, cacheWrite: 0, cacheWrite1h: 0,
                             cacheRead: 0, fast: true)), 4_000, "fast mode output is $40")
expect(cents(APIPricing.cost(model: "claude-opus-5-5", input: 1_000_000, output: 0, cacheWrite: 0, cacheWrite1h: 0,
                             cacheRead: 0, webSearches: 3, usOnly: true)), 443, "US-only adds 10%, searches are 1 cent")
expect(cents(APIPricing.cost(model: "claude-haiku-5-5", input: 50_000, output: 1_000_000, cacheWrite: 0,
                             cacheWrite1h: 0, cacheRead: 60_000)), 253, "Haiku 5.5 over 100K pays the higher prices")
expect(APIPricing.cost(model: "claude-sonnet-4-5-20250929", input: 1_000_000, output: 0, cacheWrite: 0,
                       cacheWrite1h: 0, cacheRead: 0), 3, "dated ids match their model")
expect(APIPricing.rates(for: "claude-opus-4-1")?.input, 15, "Opus 4.1 isn't read as Opus 4.x")
expect(APIPricing.cost(model: "<synthetic>", input: 5, output: 5, cacheWrite: 0, cacheWrite1h: 0, cacheRead: 0), 0,
       "unknown models cost nothing")
expect(Format.dollars(0.4), "$0.40", "dollars with cents")
expect(Format.dollars(1234.4), "$1,234", "big dollars without cents")
do {
    let f = Fixture()
    let line = #"{"type":"assistant","timestamp":"2026-10-29T17:00:00.000Z","requestId":"r","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000000,"output_tokens":1000000,"cache_creation_input_tokens":1000000,"cache_read_input_tokens":0,"cache_creation":{"ephemeral_1h_input_tokens":1000000,"ephemeral_5m_input_tokens":0}}}}"#
    f.write("a.jsonl", line + "\n" + line + "\n")
    let s = f.scanner.scan(now: midWeek)
    expect(cents(s.totals.apiCost), 100 * (4 + 20 + 8), "a logged call is priced once, with its 1h writes")
}

// History: calls totalled by local day and by conversation, kept in a ledger that never shrinks.
do {
    let f = Fixture()
    func priced(_ id: String, at time: String, output: Int) -> String {
        #"{"type":"assistant","timestamp":"\#(time)","requestId":"r","cwd":"/tmp/demo","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":\#(output),"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"
    }
    // 05:30 UTC on the 29th is still the 28th in Denver.
    f.write("s1.jsonl", priced("m1", at: "2026-10-29T05:30:00.000Z", output: 1_000_000)
        + priced("m2", at: "2026-10-29T17:00:00.000Z", output: 500_000)
        + #"{"type":"ai-title","aiTitle":"Fix the thing","sessionId":"s1"}"# + "\n")
    f.write("s2.jsonl", priced("m3", at: "2026-10-29T18:00:00.000Z", output: 250_000))
    let reader = UsageScanner(claudeDirectory: f.root, calendar: denver)
    reader.readAllLogs()
    let (days, sessions) = reader.history()
    expect(days.keys.sorted(), ["2026-10-28", "2026-10-29"], "calls land on their local day")
    expect(cents(days["2026-10-29"]!.cost.total), 1_500, "a day adds its calls' value")
    expect(days["2026-10-29"]!.sessions, ["s1", "s2"], "a day lists its conversations")
    expect(days["2026-10-28"]!.hours[23], 20, "value is kept by local hour")
    expect(days["2026-10-29"]!.models["claude-opus-5-5"]?.calls, 2, "and by model")
    expect(cents(sessions["s1"]!.cost.total), 3_000, "a conversation adds all its days")
    expect(sessions["s1"]!.title, "Fix the thing", "conversations keep their title")
    expect(sessions["s1"]!.folder, "/tmp/demo", "and their folder")

    let file = f.root.appendingPathComponent("history.json")
    let ledger = UsageLedger(file: file)
    ledger.merge(days: days, sessions: sessions)
    ledger.planMonthly = 200
    ledger.renewalDay = 14
    ledger.save()
    // Later the logs for the 28th are gone and a scan sees fewer calls: the saved day stays.
    var shrunk = days
    shrunk["2026-10-28"] = DayUsage(day: "2026-10-28")
    let reopened = UsageLedger(file: file)
    reopened.merge(days: shrunk, sessions: [:])
    expect(reopened.current.days["2026-10-28"]?.calls, 1, "the ledger never loses a day to deleted logs")
    expect(reopened.current.sessions["s1"]?.calls, 2, "it keeps conversations from the file")
    expect(reopened.current.planMonthly, 200, "and the plan price")
    expect(reopened.current.renewalDay, 14, "and the day it renews")
    expect(cents(APIPricing.parts(model: "claude-opus-5-5", input: 0, output: 0, cacheWrite: 0, cacheWrite1h: 0,
                                  cacheRead: 1_000_000).withoutCache), 400, "without the cache, reads cost full input")
}

// Titles for conversations Claude Code didn't name, such as Remote Control ones.
expect(UsageScanner.promptTitle("Fix   the\nbuild please"), "Fix the build please", "a prompt becomes a one-line title")
expect(UsageScanner.promptTitle("<command-message>money</command-message>\n<command-name>/money</command-name>\n<command-args></command-args>"),
       "/money", "a slash command shows as the command")
expect(UsageScanner.promptTitle("<command-name>/review</command-name><command-args>PR 12</command-args>"),
       "/review PR 12", "with its arguments")
expect(UsageScanner.promptTitle("<local-command-stdout>ok</local-command-stdout>"), nil, "Claude Code's own text is skipped")
expect(UsageScanner.promptTitle(String(repeating: "a", count: 300))?.count, 100, "long prompts are cut")
do {
    let f = Fixture()
    let meta = #"{"type":"user","isMeta":true,"message":{"role":"user","content":"Caveat: generated by Claude Code"}}"# + "\n"
    let prompt = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Write the launch post"}]}}"# + "\n"
    let later = #"{"type":"user","message":{"role":"user","content":"Something else"}}"# + "\n"
    let call = #"{"type":"assistant","entrypoint":"sdk-cli","timestamp":"2026-10-29T17:00:00.000Z","requestId":"r","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"
    f.write("rc.jsonl", meta + prompt + call + later)
    f.write("named.jsonl", prompt + #"{"type":"ai-title","aiTitle":"Launch post"}"# + "\n"
        + call.replacingOccurrences(of: "sdk-cli", with: "cli").replacingOccurrences(of: "m1", with: "m2"))
    let reader = UsageScanner(claudeDirectory: f.root, calendar: denver)
    reader.readAllLogs()
    let sessions = reader.history().sessions
    expect(sessions["rc"]?.title, "Write the launch post", "an unnamed conversation is titled by its first prompt")
    expect(sessions["named"]?.title, "Launch post", "Claude Code's title still wins")
    expect(sessions["rc"]?.remote, true, "Remote Control conversations are marked")
    expect(sessions["named"]?.remote, false, "terminal ones aren't")
}

print(failures == 0 ? "\nAll checks passed" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
