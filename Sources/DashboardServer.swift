import Foundation
import Network

// MARK: - Log

/// A plain log at ~/Library/Logs/TokenCounterFriends.log. NSLog lines from this app don't reliably reach
/// `log show`.
enum EventLog {
    private static let queue = DispatchQueue(label: "token-counter.log")
    private static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/TokenCounterFriends.log")

    static func write(_ message: String) {
        let line = "\(Date().ISO8601Format()) \(message)\n"
        queue.async {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
               (attributes[.size] as? Int ?? 0) > 1_000_000 {
                try? FileManager.default.removeItem(at: file)
            }
            guard let handle = try? FileHandle(forWritingTo: file) else {
                try? Data(line.utf8).write(to: file)
                return
            }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        }
    }
}

// MARK: - Server

/// Serves the value dashboard to the app's own window, on 127.0.0.1 only. Every address starts
/// with a random key, so other programs and web pages can't read your session titles.
final class DashboardServer {
    let ledger: UsageLedger

    private let queue = DispatchQueue(label: "token-counter.dashboard", qos: .utility)
    private var listener: NWListener?
    private let lock = NSLock()
    private var snapshot: WeekSnapshot?
    /// When a dashboard last asked for the history. Guarded by `lock`.
    private var historyAskedAt = Date.distantPast

    let key: String

    init(ledger: UsageLedger) {
        self.ledger = ledger
        if let saved = UserDefaults.standard.string(forKey: "dashboardKey") {
            key = saved
        } else {
            key = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            UserDefaults.standard.set(key, forKey: "dashboardKey")
        }
    }

    /// Local only, so plain http.
    var dashboardURL: URL { URL(string: "http://127.0.0.1:\(Settings.dashboardPort)/\(key)/dashboard")! }

    func start() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Settings.dashboardPort)!)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            EventLog.write("couldn't open port \(Settings.dashboardPort) for the dashboard")
            return
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { EventLog.write("dashboard stopped: \(error)") }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    /// Called after every scan with the latest numbers.
    func publish(_ latest: WeekSnapshot) {
        lock.lock()
        snapshot = latest
        lock.unlock()
    }

    /// Whether a dashboard is on screen. An open one asks every 2 seconds.
    var dashboardOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(historyAskedAt) < 10
    }

    // MARK: Requests

    private struct Request {
        var method: String
        var path: [String]
        var body: Data
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    /// Reads the head, then as much body as Content-Length says (capped, as the page
    /// never sends much).
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                self.respond(connection, to: request)
            } else if done || error != nil || buffer.count > 65_536 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private static func parse(_ buffer: Data) -> Request? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let line = head.first?.split(separator: " ") ?? []
        guard line.count >= 2 else { return Request(method: "", path: [], body: Data()) }
        let length = head.dropFirst()
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = buffer[end.upperBound...]
        guard body.count >= min(length, 16_384) else { return nil }
        let path = line[1].split(separator: "?").first.map(String.init) ?? ""
        return Request(method: String(line[0]), path: path.split(separator: "/").map(String.init), body: Data(body))
    }

    private func respond(_ connection: NWConnection, to request: Request) {
        guard request.path.first == key else { return send(connection, status: "404 Not Found") }
        let route = Array(request.path.dropFirst())

        switch (request.method, route) {
        case ("GET", ["dashboard"]):
            send(connection, type: "text/html; charset=utf-8", body: Data(fill(Dashboard.page).utf8))
        case ("GET", ["history"]):
            send(connection, type: "application/json", body: historyJSON())
        case ("POST", let parts) where parts.count == 2 && parts[0] == "plan":
            let amount = Double(parts[1]) ?? 0
            ledger.planMonthly = amount > 0 ? amount : nil
            ledger.save()
            send(connection, type: "application/json", body: Data(#"{"ok":true}"#.utf8))
        default:
            send(connection, status: "404 Not Found")
        }
    }

    private func fill(_ template: String) -> String {
        template
            .replacingOccurrences(of: "{{DASH_CSS}}", with: Dashboard.css)
            .replacingOccurrences(of: "{{DASH_MARKUP}}", with: Dashboard.markup)
            .replacingOccurrences(of: "{{DASH_SCRIPT}}", with: Dashboard.script)
            .replacingOccurrences(of: "{{KEY}}", with: key)
    }

    /// Everything the dashboard draws: every day, the biggest sessions, and this week's live
    /// numbers so its week matches the widget's.
    private func historyJSON() -> Data {
        struct Day: Encodable {
            var day: String
            var tokens: TokenTotals
            var cost: CostParts
            var calls: Int
            var models: [String: ModelUsage]
            var hours: [Double]
            var sessions: Int
        }
        struct Session: Encodable {
            var title: String?
            var folder: String?
            var remote: Bool
            var firstDay: String
            var lastDay: String
            var tokens: TokenTotals
            var cost: CostParts
            var calls: Int
        }
        struct Live: Encodable {
            var week: Double
            var weekTokens: Int
        }
        struct Body: Encodable {
            var days: [Day]
            var sessions: [Session]
            var sessionCount: Int
            var planMonthly: Double?
            var today: String
            var home: String
            var live: Live
            var updated: Double
        }
        let contents = ledger.current
        lock.lock()
        historyAskedAt = Date()
        let latest = snapshot
        lock.unlock()
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let days = contents.days.values.sorted { $0.day < $1.day }.map {
            Day(day: $0.day, tokens: $0.tokens, cost: $0.cost, calls: $0.calls, models: $0.models,
                hours: $0.hours, sessions: $0.sessions.count)
        }
        let top = contents.sessions.values.sorted { $0.cost.total > $1.cost.total }.prefix(10).map {
            Session(title: $0.title, folder: $0.folder, remote: $0.remote ?? false, firstDay: dayFormatter.string(from: $0.first),
                    lastDay: dayFormatter.string(from: $0.last), tokens: $0.tokens, cost: $0.cost, calls: $0.calls)
        }
        let body = Body(days: days, sessions: Array(top), sessionCount: contents.sessions.count,
                        planMonthly: contents.planMonthly, today: dayFormatter.string(from: Date()),
                        home: FileManager.default.homeDirectoryForCurrentUser.path,
                        live: Live(week: latest?.totals.apiCost ?? 0, weekTokens: latest?.totals.total ?? 0),
                        updated: Date().timeIntervalSince1970 * 1000)
        return (try? JSONEncoder().encode(body)) ?? Data("{}".utf8)
    }

    private func send(_ connection: NWConnection, status: String = "200 OK", type: String = "text/plain",
                      body: Data = Data()) {
        let head = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(type)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close",
            "", "",
        ].joined(separator: "\r\n")
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
