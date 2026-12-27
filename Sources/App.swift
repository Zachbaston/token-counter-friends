import AppKit
import Combine
import SwiftUI
import WebKit

@main
enum Main {
    static func main() {
        // Claude Code runs the app this way, many times over, once Usage Limits is on.
        if CommandLine.arguments.contains("--statusline") {
            StatusLine.run()
            return
        }
        if CommandLine.arguments.contains("--once") {
            printOnce()
            return
        }
        // One widget at a time. Exiting 0 tells launchd this wasn't a crash, so it won't relaunch.
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != me }) {
            exit(0)
        }
        EventLog.write("started")
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// Prints the current count and exits, for scripts and for checking the widget's number.
    private static func printOnce() {
        let plan = PlanUsage.load()
        print("usage_limits=\(StatusLine().isOn ? "on" : "off")")

        let snapshot = UsageScanner().scan(plan: plan)
        print("week_start=\(snapshot.weekStart.ISO8601Format()) known=\(snapshot.weekKnown)")
        if let percent = snapshot.weekPercent { print("week_percent=\(percent)") }
        if let percent = snapshot.sessionPercent { print("session_percent=\(percent)") }
        let totals = snapshot.totals
        let lines: [(String, Int)] = [
            ("total", totals.total), ("input", totals.input), ("output", totals.output),
            ("cache_write", totals.cacheWrite), ("cache_read", totals.cacheRead),
            ("api_calls", snapshot.apiCalls), ("open_sessions", snapshot.openSessions),
            ("working_sessions", snapshot.workingSessions), ("unpriced_models", snapshot.unpricedModels.count),
        ]
        lines.forEach { print("\($0.0)=\($0.1)") }
        print("api_cost=\(String(format: "%.2f", totals.apiCost))")
        print("week_start=\(snapshot.weekStart.ISO8601Format())")
        print("week_end=\(snapshot.weekEnd.ISO8601Format())")
        if let session = snapshot.session {
            print("session_total=\(session.totals.total)")
            print("session_api_calls=\(session.apiCalls)")
            print("session_api_cost=\(String(format: "%.2f", session.totals.apiCost))")
            print("session_start=\(session.start.ISO8601Format())")
            print("session_end=\(session.end.ISO8601Format())")
        }
        for live in snapshot.liveSessions {
            let fields = [
                "id=\(live.id)", "status=\(live.working ? "working" : "idle")",
                "total=\(live.totals.total)", "new=\(live.totals.excludingCacheReads)",
                "api_cost=\(String(format: "%.2f", live.totals.apiCost))",
                "api_calls=\(live.apiCalls)", "pid=\(live.pid)",
                "tty=\(ProcessTerminal.tty(ofProcess: live.pid) ?? "none")", "ssh=\(live.overSSH)", "remote=\(live.remote)",
                "from=\(live.sshFrom ?? "")",
                "folder=\(live.folder)", "title=\(live.title ?? "")",
            ]
            print("open_session " + fields.joined(separator: " "))
        }
    }
}

// MARK: - Live data

enum WidgetMode: String {
    case week, session
}

final class WidgetModel: ObservableObject {
    @Published var snapshot: WeekSnapshot?
    @Published var mode = WidgetMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .week {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    /// The per-session list under the widget, opened by clicking "open · working".
    @Published var showSessions = UserDefaults.standard.bool(forKey: "showSessions") {
        didSet { UserDefaults.standard.set(showSessions, forKey: "showSessions") }
    }
    /// Where the "open · working" label sits, top-left origin. Set by the view, read on click.
    var sessionsLabelFrame: CGRect = .zero
    /// Where the "at API prices" line sits. Clicking it opens the dashboard.
    var valueLineFrame: CGRect = .zero
    @Published var hoveringValueLine = false
    /// Opens the dashboard window. Set by the app delegate.
    var onOpenDashboard: (() -> Void)?
    /// Where each row of the session list sits, by session id. Set by the view, read on click.
    var sessionRowFrames: [String: CGRect] = [:]
    /// The row under the pointer, highlighted to show it can be clicked.
    @Published var hoveredSession: String?
    /// Whether Claude Code is passing on the plan limits.
    @Published var limitsOn = StatusLine().isOn
    /// Where the bars sit. While the limits are off, clicking them offers to turn them on.
    var limitsFrame: CGRect = .zero
    @Published var hoveringLimits = false
    /// Asks about turning the limits on. Set by the app delegate.
    var onSetUpLimits: (() -> Void)?

    /// The saved day-by-day history behind the dashboard.
    let ledger = UsageLedger()
    lazy var server = DashboardServer(ledger: ledger)
    /// Scans since the history was last saved. Only touched on `queue`.
    private var scansSinceHistory = 0
    /// Told the widget's laid-out size whenever it changes, so the window can match it.
    var onContentSize: ((CGSize) -> Void)?

    private let scanner = UsageScanner()
    private let queue = DispatchQueue(label: "token-counter.scan", qos: .utility)
    private var timer: DispatchSourceTimer?

    func start() {
        server.start()

        // Reads every log once, however old, so the history holds everything still on disk.
        // From then on the live scan keeps it current.
        let ledger = self.ledger
        DispatchQueue.global(qos: .utility).async {
            let reader = UsageScanner()
            reader.readAllLogs()
            let history = reader.history()
            ledger.merge(days: history.days, sessions: history.sessions)
            ledger.save()
            EventLog.write("history: read \(history.days.count) days, \(history.sessions.count) sessions")
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let limitsOn = StatusLine().isOn
            var latest = self.scanner.scan(plan: PlanUsage.load())
            // Once turned off, the saved percents go stale. The reset times stay right.
            if !limitsOn {
                latest.sessionPercent = nil
                latest.weekPercent = nil
            }
            self.server.publish(latest)
            // Every scan while a dashboard is open, so it moves with the widget. Otherwise every
            // 15th, which is also how often it's written to disk.
            self.scansSinceHistory += 1
            let saveDue = self.scansSinceHistory >= 15
            if saveDue || self.server.dashboardOpen {
                let history = self.scanner.history()
                self.ledger.merge(days: history.days, sessions: history.sessions)
            }
            if saveDue {
                self.scansSinceHistory = 0
                self.ledger.save()
            }
            DispatchQueue.main.async { [latest] in
                if limitsOn != self.limitsOn { self.limitsOn = limitsOn }
                if latest != self.snapshot {
                    withAnimation(.snappy) { self.snapshot = latest }
                }
            }
        }
        timer.resume()
        self.timer = timer
    }

    func toggleMode() {
        withAnimation(.snappy) { mode = mode == .week ? .session : .week }
    }

    /// A click on the "open · working" label opens or closes the list, a click on a session
    /// brings its terminal to the front, and anywhere else toggles the mode.
    func click(at point: CGPoint) {
        if sessionsLabelFrame.insetBy(dx: -8, dy: -8).contains(point) {
            withAnimation(.smooth(duration: sessionSlide)) { showSessions.toggle() }
        } else if valueLineFrame.insetBy(dx: -6, dy: -4).contains(point) {
            onOpenDashboard?()
        } else if sessionRowFrames[newSessionRow]?.insetBy(dx: -6, dy: -5).contains(point) == true {
            TerminalFocus.newSession()
        } else if !limitsOn, limitsFrame.insetBy(dx: -6, dy: -4).contains(point) {
            onSetUpLimits?()
        } else if let session = session(at: point) {
            // An SSH session has no Terminal tab here to raise.
            // Nor does a Remote Control one, which runs inside `claude remote-control`.
            if !session.overSSH && !session.remote { TerminalFocus.bringToFront(pid: session.pid) }
        } else {
            toggleMode()
        }
    }

    /// Nil when the pointer has left the widget.
    func hover(at point: CGPoint?) {
        let id = point.flatMap { point in
            sessionRowFrames[newSessionRow]?.insetBy(dx: -6, dy: -5).contains(point) == true
                ? newSessionRow : session(at: point)?.id
        }
        if id != hoveredSession { hoveredSession = id }
        let overValue = point.map { valueLineFrame.insetBy(dx: -6, dy: -4).contains($0) } ?? false
        if overValue != hoveringValueLine { hoveringValueLine = overValue }
        let overLimits = !limitsOn && point.map { limitsFrame.insetBy(dx: -6, dy: -4).contains($0) } ?? false
        if overLimits != hoveringLimits { hoveringLimits = overLimits }
    }

    private func session(at point: CGPoint) -> LiveSession? {
        guard showSessions, let sessions = snapshot?.liveSessions else { return nil }
        // Rows sit 10 apart; widen each by half the gap so a click between two still lands.
        return sessions.first { sessionRowFrames[$0.id]?.insetBy(dx: -6, dy: -5).contains(point) == true }
    }
}

/// The key the "New session" row reports its frame and hover under, beside the session ids.
let newSessionRow = "new-session"

/// How long the session list takes to open or close, with "New session" sliding below it.
let sessionSlide: TimeInterval = 0.3

// MARK: - Window

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = WidgetModel()
    private var panel: NSPanel!
    /// The resize waiting for the session list to finish moving.
    private var pendingFit: DispatchWorkItem?
    private let contextMenu = NSMenu()
    private var limitsWatch: AnyCancellable?
    private lazy var topItem = NSMenuItem(title: "Keep on Top", action: #selector(toggleOnTop), keyEquivalent: "")
    private lazy var loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private lazy var newSessionItem = NSMenuItem(title: "New Claude Session", action: #selector(openNewSession), keyEquivalent: "")
    private lazy var limitsItem = NSMenuItem(title: "Show Usage Limits", action: #selector(toggleLimits), keyEquivalent: "")
    private lazy var donateItem = NSMenuItem(title: "Buy Me a Coffee…", action: #selector(openDonate), keyEquivalent: "")
    private lazy var dashboardItem = NSMenuItem(title: "Value Dashboard…", action: #selector(openDashboard), keyEquivalent: "")
    private lazy var dashboard = DashboardWindow(url: model.server.dashboardURL)

    private var keepOnTop: Bool {
        get { UserDefaults.standard.object(forKey: "keepOnTop") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepOnTop") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if others.contains(where: { $0 != .current }) {
            NSApp.terminate(nil)
            return
        }
        buildMenu()
        buildPanel()
        model.onSetUpLimits = { [weak self] in self?.toggleLimits() }
        model.onOpenDashboard = { [weak self] in self?.openDashboard() }
        model.start()
    }

    private func buildMenu() {
        for item in [dashboardItem, newSessionItem] {
            item.target = self
            contextMenu.addItem(item)
        }
        contextMenu.addItem(.separator())
        for item in [limitsItem, topItem, loginItem] {
            item.target = self
            contextMenu.addItem(item)
        }
        contextMenu.addItem(.separator())
        if !Settings.donateLink.isEmpty {
            donateItem.target = self
            contextMenu.addItem(donateItem)
            contextMenu.addItem(.separator())
        }
        contextMenu.addItem(withTitle: "Quit \(Settings.appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        topItem.state = keepOnTop ? .on : .off
        loginItem.state = LoginItem.isEnabled ? .on : .off
        // Also follows changes made in Claude Code's settings by hand.
        limitsWatch = model.$limitsOn.sink { [limitsItem] on in limitsItem.state = on ? .on : .off }
    }

    private func buildPanel() {
        let host = WidgetHostingView(rootView: WidgetView(model: model))
        host.contextMenu = contextMenu
        host.onClick = { [model] point in model.click(at: point) }
        host.onHover = { [model] point in model.hover(at: point) }
        host.frame.size = host.fittingSize
        // The window follows the size the view reports (fit(to:)), never Auto Layout, which
        // would resize it from the bottom corner and move it around.
        host.sizingOptions = []

        panel = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        applyLevel()

        let hasSavedPosition = panel.setFrameUsingName("widget")
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame) }
        if !hasSavedPosition || !onScreen, let screen = NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - panel.frame.width - 20, y: area.maxY - 20))
        }
        panel.setFrameAutosaveName("widget")
        panel.orderFrontRegardless()

        model.onContentSize = { [weak self] size in
            DispatchQueue.main.async { self?.contentSizeChanged(to: size) }
        }
    }

    /// Grow at once, so there's room for the list to slide open. Shrink only after it has slid
    /// shut, or the window would cut off the moving "New session" row.
    private func contentSizeChanged(to size: CGSize) {
        pendingFit?.cancel()
        if size.height >= panel.frame.height { fit(to: size) }
        let settle = DispatchWorkItem { [weak self] in
            self?.fit(to: size)
            // The shadow is traced from the card, which has only now stopped moving.
            self?.panel.invalidateShadow()
        }
        pendingFit = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + sessionSlide + 0.05, execute: settle)
    }

    /// The list changes the widget's height. Grow and shrink from the top edge, so the widget
    /// stays where it was dragged.
    private func fit(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        var frame = panel.frame
        guard abs(size.height - frame.height) > 0.5 || abs(size.width - frame.width) > 0.5 else { return }
        frame.origin.y += frame.height - size.height
        frame.size = size
        panel.setFrame(frame, display: true)
    }

    private func applyLevel() {
        panel.level = keepOnTop
            ? .floating
            : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    @objc private func toggleOnTop() {
        keepOnTop.toggle()
        topItem.state = keepOnTop ? .on : .off
        applyLevel()
    }

    @objc private func openDashboard() {
        dashboard.show()
    }

    /// Turning it on changes Claude Code's settings, so it asks first.
    @objc private func toggleLimits() {
        let statusLine = StatusLine()
        do {
            if statusLine.isOn {
                try statusLine.turnOff()
            } else {
                let alert = NSAlert()
                alert.messageText = "Show your Claude usage limits?"
                alert.informativeText = """
                    This adds a status line to Claude Code that passes your session and week limits to \
                    this widget. It appears as a short line at the bottom of Claude Code. If you already \
                    have a status line, it stays as it is.

                    Your Claude login is never read. Uncheck Show Usage Limits in the right-click menu to undo it.
                    """
                alert.addButton(withTitle: "Turn On")
                alert.addButton(withTitle: "Not Now")
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try statusLine.turnOn()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn't change Claude Code's settings"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        model.limitsOn = statusLine.isOn
    }

    @objc private func openDonate() {
        if let url = URL(string: Settings.donateLink) { NSWorkspace.shared.open(url) }
    }

    @objc private func openNewSession() {
        TerminalFocus.newSession()
    }

    @objc private func toggleLogin() {
        LoginItem.setEnabled(!LoginItem.isEnabled)
        loginItem.state = LoginItem.isEnabled ? .on : .off
    }
}

/// Handles the mouse itself so one surface can do three jobs: click toggles, drag moves the
/// widget, right-click opens the menu. Nothing inside the widget needs clicks of its own.
final class WidgetHostingView<Content: View>: NSHostingView<Content> {
    var contextMenu: NSMenu?
    /// Gets the click's position from the top-left corner, as SwiftUI measures it.
    var onClick: ((CGPoint) -> Void)?
    /// Gets the pointer's position the same way, or nil when it leaves.
    var onHover: ((CGPoint?) -> Void)?

    private let dragThreshold: CGFloat = 3

    /// The panel never becomes key, so hover needs a tracking area that works when inactive.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onHover?(topLeftPoint(of: event)) }
    override func mouseEntered(with event: NSEvent) { onHover?(topLeftPoint(of: event)) }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    private func topLeftPoint(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                onClick?(topLeftPoint(of: event))
                return
            }
            let moved = hypot(next.locationInWindow.x - event.locationInWindow.x,
                              next.locationInWindow.y - event.locationInWindow.y)
            if moved > dragThreshold {
                window?.performDrag(with: event)
                return
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let contextMenu { NSMenu.popUpContextMenu(contextMenu, with: event, for: self) }
    }
}

/// Brings the Terminal tab a Claude Code session runs in to the front, ready to type in.
/// Terminal's tabs report their tty, which is matched to the `claude` process's own.
enum TerminalFocus {
    private static let queue = DispatchQueue(label: "token-counter.focus", qos: .userInitiated)

    /// Three steps, because Terminal is usually in the background when the click comes:
    /// 1. pick the tab and raise its window, which also checks the session is in Terminal at all;
    /// 2. bring Terminal forward;
    /// 3. raise the window again once Terminal is in front. Coming forward, Terminal puts back
    ///    the window you last typed in, which undoes step 1's raise.
    static func bringToFront(pid: Int32) {
        queue.async {
            // No tty means it isn't running in a terminal on this Mac (or has just exited).
            guard let tty = ProcessTerminal.tty(ofProcess: pid), focusTab(tty: tty, waitForTerminal: false) else {
                DispatchQueue.main.async { NSSound.beep() }
                return
            }
            DispatchQueue.main.async {
                activateTerminal {
                    queue.async { _ = focusTab(tty: tty, waitForTerminal: true) }
                }
            }
        }
    }

    /// Opens a Terminal window running `claude` in the home folder and answers Claude Code's trust
    /// prompt with Yes. That prompt comes back there every launch, since Claude Code never saves
    /// the answer for the home folder.
    static func newSession() {
        DispatchQueue.main.async {
            activateTerminal {
                newSessionQueue.async { openAndTrust() }
            }
        }
    }

    private static let newSessionQueue = DispatchQueue(label: "token-counter.new-session", qos: .userInitiated)

    /// Waits up to 15 seconds for the prompt. Its default is "No, exit", so Enter alone would quit;
    /// Down then the newline `do script` adds picks "Yes, I trust this folder". If the prompt never
    /// shows (the folder became trusted, say), nothing is typed.
    private static func openAndTrust() {
        let source = """
        tell application "Terminal"
            repeat 20 times
                if frontmost then exit repeat
                delay 0.05
            end repeat
            set t to do script "claude"
            repeat 75 times
                delay 0.2
                set screenText to history of t
                if screenText contains "Yes, I trust this folder" and screenText contains "Enter to confirm" then
                    delay 0.3
                    do script ((ASCII character 27) & "[B") in t
                    return true
                end if
            end repeat
        end tell
        return false
        """
        var error: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("Token Counter Friends: couldn't open a new session: \(error)") }
    }

    /// The script's `activate` is often ignored, because macOS 14 and later block a background app
    /// from bringing another forward. Opening the app through Launch Services isn't blocked, and
    /// with windows open Terminal just comes forward.
    private static func activateTerminal(then done: @escaping () -> Void) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in done() }
    }

    /// Selects the tab, raises its window above Terminal's others and asks Terminal to come
    /// forward. With `waitForTerminal`, first waits up to a second for Terminal to be in front,
    /// so the raise sticks. The first time, macOS asks to let the app control Terminal.
    private static func focusTab(tty: String, waitForTerminal: Bool) -> Bool {
        let wait = waitForTerminal ? """
                repeat 20 times
                    if frontmost then exit repeat
                    delay 0.05
                end repeat
        """ : ""
        let source = """
        tell application "Terminal"
        \(wait)
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        if miniaturized of w then set miniaturized of w to false
                        set selected of t to true
                        set index of w to 1
                        activate
                        return true
                    end if
                end repeat
            end repeat
        end tell
        return false
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("Token Counter Friends: couldn't focus \(tty): \(error)") }
        return result?.booleanValue == true
    }
}

/// A LaunchAgent rather than SMAppService, which is unreliable for an app rebuilt and
/// re-signed locally. launchd reads it at the next login, so there's nothing to load now.
///
/// It also restarts the app if it crashes: `KeepAlive` with `SuccessfulExit: false` relaunches
/// after any exit that isn't a clean one, and Quit exits cleanly, so Quit still sticks. That only
/// covers a copy launchd started; build.sh restarts the app through launchd when the agent is loaded.
enum LoginItem {
    private static let label = "com.local.token-counter-friends"
    private static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func setEnabled(_ enabled: Bool) {
        guard enabled else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [Bundle.main.executablePath ?? ""],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file)
    }
}

// MARK: - Widget

private let accent = Color(red: 0.85, green: 0.47, blue: 0.34)
/// A limit that's nearly gone, or on pace to run out.
private let warning = Color(red: 0.95, green: 0.36, blue: 0.36)

struct WidgetView: View {
    @ObservedObject var model: WidgetModel

    var body: some View {
        card
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: WidgetSize.self, value: proxy.size)
            })
            .onPreferenceChange(WidgetSize.self) { model.onContentSize?($0) }
            // While the window catches up, keep the card pinned to its top edge. Without the zero
            // minimums a card taller than the window gets centered, and jumps as the list opens.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 8)
                if let snapshot = model.snapshot {
                    SessionsLabel(snapshot: snapshot, expanded: model.showSessions)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: SessionsLabelFrame.self, value: proxy.frame(in: .named("widget")))
                        })
                }
            }

            Text(shownTotals.map { Format.tokens($0.total) } ?? "…")
                .font(.system(size: 42, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .padding(.top, 8)

            Text(breakdown)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.top, 1)

            HStack(spacing: 4) {
                Text(shownTotals.map { "\(Format.dollars($0.apiCost)) \(priceNote)" } ?? " ")
                    .monospacedDigit()
                    .lineLimit(1)
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(!unpriced.isEmpty ? AnyShapeStyle(warning)
                : model.hoveringValueLine ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
            .fixedSize()
            .background(GeometryReader { proxy in
                Color.clear.preference(key: ValueLineFrame.self, value: proxy.frame(in: .named("widget")))
            })
            .padding(.top, 2)

            if let snapshot = model.snapshot {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    ResetRow(countdown: countdown(for: snapshot), percent: shownPercent,
                             pace: model.mode == .week ? snapshot.weekPace : snapshot.sessionPace,
                             limitsOn: model.limitsOn, hovered: model.hoveringLimits,
                             resetKnown: model.mode == .session || snapshot.weekKnown, now: context.date)
                }
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: LimitsFrame.self, value: proxy.frame(in: .named("widget")))
                })
                .padding(.top, 14)
            }

            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                .padding(.top, 14)

            // Clipped, so rows are uncovered as "New session" slides down instead of showing through
            // it. The padding inside the clip leaves room for the rows' hover highlight.
            VStack(spacing: 0) {
                if model.showSessions, let snapshot = model.snapshot {
                    SessionList(sessions: snapshot.liveSessions, hovered: model.hoveredSession)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 6)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
            .padding(.horizontal, -6)
            .padding(.top, 5)

            // Always the last row. Opening the list above it slides it down.
            NewSessionRow(hovered: model.hoveredSession == newSessionRow)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: SessionRowFrames.self,
                                           value: [newSessionRow: proxy.frame(in: .named("widget"))])
                })
                .padding(.top, 5)
        }
        .padding(16)
        .frame(width: 268, alignment: .leading)
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        )
        .coordinateSpace(name: "widget")
        .onPreferenceChange(SessionsLabelFrame.self) { model.sessionsLabelFrame = $0 }
        .onPreferenceChange(ValueLineFrame.self) { model.valueLineFrame = $0 }
        .onPreferenceChange(SessionRowFrames.self) { model.sessionRowFrames = $0 }
        .onPreferenceChange(LimitsFrame.self) { model.limitsFrame = $0 }
    }

    private var title: String {
        model.mode == .week ? "Claude Week" : "Claude Session"
    }

    private var shownTotals: TokenTotals? {
        guard let snapshot = model.snapshot else { return nil }
        return model.mode == .week ? snapshot.totals : snapshot.session?.totals ?? TokenTotals()
    }

    private var unpriced: [String] { model.snapshot?.unpricedModels ?? [] }

    /// Names a model whose price is missing, since the dollars leave it out until it's added.
    private var priceNote: String {
        guard let first = unpriced.first else { return "at API prices" }
        return unpriced.count == 1 ? "· no price for \(APIPricing.displayName(first))" : "· \(unpriced.count) models have no price"
    }

    private var shownPercent: Double? {
        model.mode == .week ? model.snapshot?.weekPercent : model.snapshot?.sessionPercent
    }

    private var breakdown: String {
        guard let totals = shownTotals else { return "Reading your logs" }
        return "\(Format.tokens(totals.excludingCacheReads)) new · \(Format.tokens(totals.cacheRead)) cache reads"
    }

    private func countdown(for snapshot: WeekSnapshot) -> Countdown? {
        switch model.mode {
        case .week:
            return Countdown(start: snapshot.weekStart, end: snapshot.weekEnd,
                             endLabel: Countdown.dayAndTime.string(from: snapshot.weekEnd))
        case .session:
            return snapshot.session.map {
                Countdown(start: $0.start, end: $0.end, endLabel: Countdown.time.string(from: $0.end))
            }
        }
    }
}

private struct Countdown {
    let start: Date
    let end: Date
    let endLabel: String

    static let dayAndTime = formatter("EEE h:mm a")
    static let time = formatter("h:mm a")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
    }
}

private struct WidgetSize: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct SessionsLabelFrame: PreferenceKey {
    static var defaultValue: CGRect = .zero
    /// Siblings that don't report a frame hand in `.zero`, which mustn't wipe the real one.
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// The "at API prices" line, which opens the dashboard. Zero-safe, like `SessionsLabelFrame`.
private struct ValueLineFrame: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Each session row's frame, by id. Rows merge into one dictionary; the closed list
/// reports none, leaving only "New session".
private struct SessionRowFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The usage bars, clickable while the limits are off. Zero-safe, like `SessionsLabelFrame`.
private struct LimitsFrame: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct SessionsLabel: View {
    let snapshot: WeekSnapshot
    let expanded: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(snapshot.workingSessions > 0 ? accent : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
            Text("\(snapshot.openSessions) open · \(snapshot.workingSessions) working")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(.tertiary)
        }
    }
}

/// One row per open terminal: its title, whether it's working, and what it has used.
private struct SessionList: View {
    let sessions: [LiveSession]
    let hovered: String?

    /// Past this many the widget gets taller than most screens want.
    private let maxRows = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if sessions.isEmpty {
                Text("No Claude Code sessions open")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            ForEach(sessions.prefix(maxRows)) { session in
                SessionRow(session: session, hovered: session.id == hovered)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: SessionRowFrames.self,
                                               value: [session.id: proxy.frame(in: .named("widget"))])
                    })
            }
            if sessions.count > maxRows {
                Text("+\(sessions.count - maxRows) more")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SessionRow: View {
    let session: LiveSession
    let hovered: Bool
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    private var detail: String {
        var parts = ["\(Format.tokens(session.totals.excludingCacheReads)) new", Format.dollars(session.totals.apiCost)]
        if let started = session.startedAt {
            parts.append("open \(Format.age(seconds: Int(Date().timeIntervalSince(started))))")
        }
        // Quiet on purpose: the SSH tag says it's remote, this says from where.
        if let from = session.sshFrom { parts.insert("from \(from)", at: 0) }
        let folder = (session.folder as NSString).lastPathComponent
        if !session.folder.isEmpty, session.folder != Self.home {
            parts.insert(folder, at: 0)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle()
                .fill(session.working ? accent : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.title ?? "New session")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(session.title == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if session.overSSH { SessionTag(text: "SSH", color: sshColor) }
                    if session.remote { SessionTag(text: "RC", color: remoteColor) }
                    Spacer(minLength: 6)
                    Text(Format.tokens(session.totals.total))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .fixedSize()
                }
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        // Drawn outside the row's own frame so highlighting never moves the layout.
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.white.opacity(hovered ? 0.09 : 0))
                .padding(.horizontal, -6)
                .padding(.vertical, -4)
        )
    }
}

/// Marks a session started from an SSH login.
private struct SessionTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.18)))
            .fixedSize()
            .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] }
    }
}

let sshColor = Color(red: 0.43, green: 0.66, blue: 0.95)
/// Remote Control sessions, started from the Claude app.
let remoteColor = Color(red: 0.60, green: 0.53, blue: 0.94)

/// Opens a new Terminal window with Claude Code running in it.
private struct NewSessionRow: View {
    let hovered: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "plus")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 6)
            Text("New session")
                .font(.system(size: 12, weight: .medium))
            Spacer()
        }
        .foregroundStyle(hovered ? .primary : .secondary)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.white.opacity(hovered ? 0.09 : 0))
                .padding(.horizontal, -6)
                .padding(.vertical, -4)
        )
    }
}

private struct ResetRow: View {
    let countdown: Countdown?
    /// Percent of the limit used. Nil when Claude's numbers aren't available.
    let percent: Double?
    let pace: Pace?
    let limitsOn: Bool
    let hovered: Bool
    /// False while the weekly reset is still a guess.
    let resetKnown: Bool
    let now: Date

    private var elapsed: Double {
        guard let countdown else { return 0 }
        let length = countdown.end.timeIntervalSince(countdown.start)
        return min(1, max(0, now.timeIntervalSince(countdown.start) / length))
    }

    private var paceText: String {
        if let pace { return pace.text(now: now) }
        if !limitsOn { return "Click to show your usage limits" }
        return countdown == nil ? "Your next message starts one" : "Updates when Claude Code next replies"
    }

    private var runningOut: Bool {
        switch pace {
        case .runsOut, .reached: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                if let countdown {
                    Text("\(resetKnown ? "Resets" : "New week") in \(Format.countdown(seconds: Int(countdown.end.timeIntervalSince(now))))")
                        .fontWeight(.medium)
                        .monospacedDigit()
                    Spacer()
                    Text(countdown.endLabel)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No active session")
                        .fontWeight(.medium)
                    Spacer()
                }
            }
            .font(.system(size: 12))

            // Used longer than Time means the limit is going faster than the clock.
            LabeledBar(label: "Used", fraction: percent.map { $0 / 100 },
                       color: (percent ?? 0) >= PlanUsage.warningPercent ? warning : accent)
            LabeledBar(label: "Time", fraction: countdown == nil ? nil : elapsed, color: .white.opacity(0.5))

            Text(paceText)
                .font(.system(size: 11, weight: runningOut ? .semibold : .regular))
                .foregroundStyle(runningOut ? AnyShapeStyle(warning) : hovered ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

private struct LabeledBar: View {
    let label: String
    let fraction: Double?
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule().fill(color).frame(width: proxy.size.width * min(1, max(0, fraction ?? 0)))
                }
            }
            .frame(height: 5)
            Text(fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                .monospacedDigit()
                .frame(width: 32, alignment: .trailing)
        }
        .font(.system(size: 11))
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// MARK: - Dashboard window

/// The value dashboard in its own ordinary window, so it stays off the widget. It shows the
/// page `DashboardServer` serves at `/<key>/dashboard`.
final class DashboardWindow: NSObject, NSWindowDelegate {
    private let url: URL
    private var window: NSWindow?

    init(url: URL) {
        self.url = url
    }

    func show() {
        if window == nil {
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 760))
            web.setValue(false, forKey: "drawsBackground")
            web.load(URLRequest(url: url))
            let window = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Claude Value"
            window.contentView = web
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(red: 0x16 / 255, green: 0x16 / 255, blue: 0x16 / 255, alpha: 1)
            window.titlebarAppearsTransparent = true
            window.minSize = NSSize(width: 420, height: 480)
            window.isReleasedWhenClosed = false
            window.delegate = self
            if !window.setFrameUsingName("dashboard") { window.center() }
            window.setFrameAutosaveName("dashboard")
            self.window = window
        } else if let web = window?.contentView as? WKWebView {
            web.reload()
        }
        // The app has no Dock icon, so it has to bring itself forward for the window to show on top.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Closing drops the page, so it isn't polling in the background.
    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}
