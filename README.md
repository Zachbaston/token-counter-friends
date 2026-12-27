# Token Counter Friends

A small floating Mac widget that shows how much you're using Claude Code: tokens, what they would
have cost at API prices, how close you are to your plan's limits, and every session you have open.

It's a personal project, not made by or affiliated with Anthropic.

## Install

You need macOS 14 or later, [Claude Code](https://code.claude.com), and Apple's free command line tools:

```
xcode-select --install
```

Then, in this folder:

```
./build.sh
```

The first build takes a few minutes. It installs the app to `~/Applications` and starts it. To
update later, run `git pull && ./build.sh`.

## Using it

- **Click the widget** to switch between this week and the current 5-hour session. Drag it anywhere.
- **Click "Click to show your usage limits"** to fill in the Used bar. See below.
- **Click "open · working"** to list your open Claude Code sessions. Click one to bring its Terminal
  window to the front. macOS asks for permission the first time.
- **＋ New session** opens a Terminal window with Claude Code running in your home folder, and
  answers Yes to its "trust this folder" question.
- **Click the dollar line** for the value dashboard: cost by day, model, month and session.
- **Right-click** for Keep on Top, Open at Login and Quit.

Opening sessions works with Apple's Terminal only, not iTerm2, Ghostty or editor terminals. Those
sessions are still counted.

## Usage limits

Claude Code can hand your session and week limits to a "status line" command. Turning on **Show
Usage Limits** makes this app that command, by changing `statusLine` in `~/.claude/settings.json`.
You'll see a short line like `Session 24% · Week 41%` at the bottom of Claude Code. If you already
have a status line, yours keeps showing.

- It needs a Claude subscription. The numbers arrive after Claude Code's next reply.
- They only update while you use Claude Code on this Mac, so use elsewhere shows up later.
- Until the first numbers arrive, the widget counts weeks from Monday, because it doesn't know your
  reset time yet.
- Uncheck it to put your old settings back. A copy of the file from before is kept in
  `~/Library/Application Support/TokenCounterFriends`.

## What the numbers mean

- **Big number:** every token in the week or session, including cache reads.
- **new:** the same without cache reads, which re-count your existing context on every turn.
- **at API prices:** what those tokens would cost on the Claude API. Your plan doesn't bill this way,
  so it's a comparison, not a charge.
- **Used / Time:** how much of the limit is gone, against how much of the week or session is gone.

Only Claude Code on this Mac is counted, not claude.ai or other computers.

## When a new Claude model comes out

The dollar line turns red and says something like `no price for Opus 5.7`. Tokens and limits still
work, but the dollars leave that model out. Update the app to get the new price, and past use is
corrected too:

```
git pull && ./build.sh
```

## Privacy

Everything stays on your Mac. The app reads Claude Code's logs in `~/.claude`, never your Claude
login, and sends nothing anywhere. For SSH sessions it may ask the Tailscale app, if you have it, for the
other computer's name.

## Uninstall

1. Right-click the widget and uncheck **Show Usage Limits** and **Open at Login**.
2. Quit it, then delete `~/Applications/Token Counter Friends.app` and
   `~/Library/Application Support/TokenCounterFriends`.
