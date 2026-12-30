# Token Counter Friends

A small floating Mac widget that shows how much you're using Claude Code: tokens, what they would
have cost at API prices, how close you are to your plan's limits, and every session you have open.

It's a personal project, not made by or affiliated with Anthropic.

## Install

You don't need to know how to code. It takes about 10 minutes, mostly waiting.

**Before you start,** you need:

- a Mac on macOS 14 or later (Apple menu > **About This Mac**)
- [Claude Code](https://code.claude.com), already set up and used at least once

### 1. Install Apple's free developer tools

Open the **Terminal** app: press Command-Space, type `Terminal` and press Return. Paste this line
and press Return:

```
xcode-select --install
```

A window pops up. Click **Install** and wait for it to finish. If Terminal says the tools are already
installed, go to step 2.

### 2. Download and build it

Paste these lines into Terminal and press Return:

```
cd ~
git clone https://github.com/Zachbaston/token-counter-friends.git
cd token-counter-friends
./build.sh
```

The first build takes a few minutes and may look stuck. It's done when you see **Installed and
started**, and the widget appears near the top right of your screen.

**Rather not use Git?** Click the green **Code** button at the top of this page, then **Download
ZIP**. Double-click the ZIP in Downloads if it hasn't opened itself, then run:

```
cd ~/Downloads/token-counter-friends-main && bash build.sh
```

If your Mac asks whether Terminal can access Downloads, click **Allow**.

### 3. Turn on the extras

- Click **Click to show your usage limits** on the widget, then **Turn On**.
- Right-click the widget and choose **Open at Login**, so it comes back after a restart.

### If something goes wrong

| What you see | What to do |
|---|---|
| `command line tools are missing` | Do step 1 again, and wait for it to finish |
| `already exists and is not an empty directory` | You've downloaded it before. Follow [Update](#update) instead |
| `No such file or directory` after a ZIP download | The folder isn't in Downloads, or has a different name, such as `token-counter-friends-main 2`. Type `cd` and a space, drag the folder from Finder into Terminal, and press Return. Then run `bash build.sh` |
| `needs macOS 14 or later` | Update macOS in System Settings > General > Software Update |
| The Used bar stays empty | Send Claude Code a message. The number arrives with its reply |
| Clicking a session only beeps | Open System Settings > Privacy & Security > Automation and turn on **Terminal** under Token Counter Friends |

For anything else, open an issue on this page and paste what Terminal says.

## Update

```
cd ~/token-counter-friends
git pull
./build.sh
```

If you used the ZIP, delete the old folder and ZIP from Downloads, then download and build it again.
Your history and settings are kept either way.

## Using it

- **Click the widget** to switch between this week and the current 5-hour session. Drag it anywhere.
- **Click "Click to show your usage limits"** to fill in the Used bar. See below.
- **Click "open · working"** to list your open Claude Code sessions. Click one to bring its Terminal
  window to the front. macOS asks for permission the first time.
- **＋ New session** opens a Terminal window with Claude Code running in your home folder, and
  answers Yes to its "trust this folder" question.
- **Click the dollar line** for the value dashboard: cost and tokens by day, plus cost by model, month and hour,
  and your streak of days in a row.
  Click its big number or a money tile to switch between dollars and tokens. **Set plan price** compares
  your use with what you pay. Add the day your plan renews and months run from renewal to renewal.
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
work, but the dollars leave that model out. [Update the app](#update) to get the new price, and past
use is corrected too.

## Privacy

Everything stays on your Mac. The app reads Claude Code's logs in `~/.claude`, never your Claude
login, and sends nothing anywhere. For SSH sessions it may ask the Tailscale app, if you have it, for the
other computer's name.

## Uninstall

1. Right-click the widget and uncheck **Show Usage Limits** and **Open at Login**.
2. Quit it, then delete `~/Applications/Token Counter Friends.app` and
   `~/Library/Application Support/TokenCounterFriends`. If you used Git, delete
   `~/token-counter-friends` too.

## Contributing

Ideas and fixes are welcome. Fork this repo, make your change on a branch, run `./test.sh`, then open a
pull request. [DEVELOPING.md](DEVELOPING.md) explains how the code is laid out.

## License

[MIT](LICENSE)
