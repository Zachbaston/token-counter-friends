# Developing Token Counter Friends

Swift, compiled with `swiftc`. No Xcode project, packages or outside server.

```
./build.sh    # compile, install to ~/Applications, restart the widget
./test.sh     # check the counting, limits and settings logic
~/Applications/"Token Counter Friends.app"/Contents/MacOS/TokenFriends --once    # print the numbers
```

| File | What it does |
|---|---|
| `Sources/Core.swift` | Settings, weeks, `PlanUsage`, `StatusLine`, prices, history, `UsageScanner`. No UI, so tests cover it |
| `Sources/App.swift` | The widget, its window, clicks, menu, Terminal control, Open at Login |
| `Sources/DashboardServer.swift` | Serves the dashboard on 127.0.0.1, and the log |
| `Sources/Dashboard.swift` | The dashboard page |

## Set the donate link

Put your page's address in `Settings.donateLink`, at the top of `Core.swift`. **Buy Me a Coffee…**
appears in the right-click menu once it's set.

## Add a model's price

A model missing from `APIPricing.table` costs $0, and the widget's dollar line names it in red. Add
a row from https://platform.claude.com/docs/en/about-claude/pricing, then run `./test.sh && ./build.sh`
and push. Everyone else gets it by following Update in the README.

## Things to know

- **Never sum log lines.** Claude Code writes several per API call. `record(line:)` counts each call once.
- **Limits come from the status line.** Claude Code runs the app with `--statusline` and JSON on
  stdin. `StatusLine.respond` saves the limits to `limits.json`, which the widget reads every scan.
  Don't use Claude Code's saved login instead: Anthropic doesn't allow it in other apps.
- **Idle sessions repeat old limits.** `PlanUsage.merged` keeps the highest percent in a window. If
  Claude lowers a limit's percent mid-window, the widget shows the old one until the window resets.
- **A project's own `statusLine` setting wins** over the one in `~/.claude`, so sessions there don't
  report limits.
- **The widget has no real buttons.** One view handles click, drag and right-click. To make an area
  clickable, report its frame with a preference key and check it in `WidgetModel.click(at:)`.
- **The window sizes itself from the top.** It grows at once but shrinks only after `sessionSlide`,
  so the closing list isn't cut off.
- **Plan months.** `POST /<key>/plan/<dollars>/<day>` saves the plan price and renewal day (0 clears
  either). `monthOf` and `monthStart` in the dashboard's script turn days into plan months, or
  calendar months without a renewal day.
- **Dollars or tokens.** Tiles made with `flips()` and the daily chart share `unit` in the script.
- **`UsageScanner` isn't thread-safe.** Only touch it from `WidgetModel`'s `queue`.
- **The app is signed ad hoc,** so a rebuild can make macOS ask for Terminal permission again.
- **Log:** `~/Library/Logs/TokenCounterFriends.log`.
