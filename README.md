<p align="center"><img src="docs/icon.png" width="128" alt="Respool icon"></p>

# Respool

A menu bar panel for your Claude Code sessions on macOS: every session from every project in
one list, searchable, one keystroke from where it runs, with the time you spent on each project.

Not affiliated with Anthropic. English and Turkish.

<p align="center">
  <img src="docs/panel.png" width="300" alt="The panel: to-dos, notes, pinned and recent chats">
  <img src="docs/detail.png" width="300" alt="The detail card: context, tokens and activity">
</p>
<p align="center">
  <img src="docs/time.png" width="300" alt="Time: the week by day, and each project's share">
  <img src="docs/search.png" width="300" alt="Searching inside chats">
</p>

<p align="center"><sub>Screenshots show made-up data.</sub></p>

## Features

- **Three tabs.** Today (chats waiting for you, to-dos, notes), Chats (pinned, recent, projects)
  and Time.
- **Search** titles and whole conversations; jump to the prompt that matched.
- **Quick switcher** (`⌥⇧O`): type a few letters, open the chat or project.
- **Opens chats where they live.** Claude app, Terminal, iTerm (new tab), VS Code, Cursor or Zed,
  remembered per chat and settable per project.
- **Projects** grouped by git remote, with a page each: time, tasks, chats, folders.
- **Time tracking.** Every project with a chat at work is timed on its own and stops after a
  quiet delay of 5, 15 or 20 minutes. A manual timer too. Day, week and month charts, any past
  day hour by hour with the chats behind it, and an evening summary you can copy.
- **To-dos and notes** on a calendar, linked to chats or projects.
- **Pins, tags, local names** for chats, without touching transcripts.
- **Live status and notifications** when a chat finishes or waits for you.
- **Answer permissions** from the notification or the panel, without going back to the terminal.
  Off until you turn it on in Settings; allows once, never for good.
- **Deletion warning** before Claude Code removes old transcripts, with one-click backup.
- **Detail card** on hover: context, tokens, activity.

## Install

macOS 14+ and the Xcode command line tools:

```bash
git clone https://github.com/ademhatay/respool.git
cd respool
./scripts/install.sh
```

Update with `git pull` and the same script. A Windows preview is in [`windows/`](windows/README.md).

## Keys

| Key | Action |
|---|---|
| `⌥⇧Space` | Show or hide the panel |
| `⌥⇧O` | Quick switcher |
| `⌥⇧T` / `⌥⇧N` | New to-do / note |
| `↑` `↓` `↩` | Pick and open a chat |
| `⌘1`–`⌘9` | Open a pinned chat |
| `esc` | Clear the search, then close |

Shortcuts, position, theme, language and sections are in Settings. The panel can be dragged,
resized, and pinned open (the pin in the search bar).

## Privacy

Respool only reads Claude Code's files (`~/.claude`), with one exception you turn on yourself:
answering permissions adds a hook to `~/.claude/settings.json`, and turning it off removes it.
Nothing leaves your Mac except an optional update check against GitHub. Its own data is in
`~/Library/Application Support/Respool`.

## Development

```bash
RESPOOL_DB=/tmp/test.db .build/release/Respool --selftest   # self-test
RESPOOL_DB=/tmp/demo.db .build/release/Respool --snapshot panel.png --demo   # screenshot, made-up data
```

`scripts/release.sh` signs and notarizes a build for other Macs.

## License

MIT. See [LICENSE](LICENSE).
