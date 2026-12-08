# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/),
and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.10] - 2026-12-09

### Added

- The Usage tab shows limits for the other agents the desktop reads them for, Antigravity among them: a
  bar per model pool, then the month and week, and the desktop's reason when it couldn't read them.

## [0.1.9] - 2026-12-08

### Added

- The + menu lists every agent the desktop finds for the workspace, its default first, instead of only
  Claude and Codex. Agents other than those two start through the desktop, which opens a chat where it can
  run one.

### Fixed

- DeepSeek Harness, Antigravity and other agents drawn from a logo showed no icon in the menu or on
  their tabs.
- Words an agent wrote between two commands could stay hidden until the chat was reopened.
- Starting an agent from the phone (the + menu, or fixing checks in source control) was refused by the
  desktop with "Malformed launch operation id".

## [0.1.8] - 2026-12-04

### Changed

- The terminal is presented as iGhostVT presents one. It fills the tab down to the keyboard, a tap raises
  or lowers the keyboard, and the grid follows what is left above it. The resting key row, the Live input
  field and its image and dictation buttons are gone.
- The app is named Orca iOS on the Home Screen.

### Added

- Settings › Terminal › Accessory Keys: choose, reorder and add the keys on the bar above the keyboard.
- Find in a terminal, from its long-press menu.
- Copy as One Line, Open Link and Find Selection for selected text in a terminal.
- Dropping a picture on a terminal uploads it to the desktop and types its path, as pasting one does.

### Fixed

- A terminal opened in a new tab showed scaled down to the desktop's width until something resized it.
- The Dynamic Island cut the status light's glow off in a straight line on its right.

## [0.1.7] - 2026-12-03

### Fixed

- A tab on a workspace that hadn't connected couldn't be closed. A tab now leaves the strip as soon as
  it is closed, and the desktop is told then or when it is next reachable.
- A close the desktop refused did nothing. The tab stays and the app says it couldn't be closed.

## [0.1.6] - 2026-12-03

### Fixed

- A message sent after a shorter one could leave a tall empty gap under its bubble, most of a screen
  for one with an image. New in 0.1.5.
- A message that hadn't gone out when the app left for the background stayed dimmed in the chat until
  the app was restarted. It is sent again when the chat reconnects; one that still doesn't go says
  "Message not sent", and tapping it offers Retry or Delete.

## [0.1.5] - 2026-12-03

### Changed

- The two-line Picture in Picture is now the mini status bar: its rows move and rotate more smoothly, a
  single agent's row grows into two as it has more to show, and the skip and pause controls step through
  agents by hand.

### Fixed

- The chat jumped up and down while a long reply streamed in, and sometimes on a fast scroll up. Rows are
  measured before they show, and what you are reading stays in place when something above it changes.
- Following a reply as it arrives glides to each new line instead of stepping.
- Titles kept the old appearance's colors after switching between light and dark.

## [0.1.4] - 2026-11-25

### Added

- Codex's speeds in the model menu: Fast mode when Fast is its only tier, a Speed menu when there are more.
- The two-line Picture in Picture shows one row per agent with its working subagents' marks, pins a
  group that needs you at the top, and names the desktop when the same title runs on more than one.

### Fixed

- An image Codex viewed or made showed as the words "Viewed image" without the picture.

## [0.1.3] - 2026-11-24

### Added

- Delete a workspace from its long-press menu; a folder workspace leaves Orca and stays on disk.
- Child worktrees show under their parent, folding and unfolding from a count on the parent row.
- The two-line Picture in Picture scrolls one row at a time when three or more agents work, and shows
  each agent's total tokens.

### Fixed

- Scrolling up a chat jumped and showed blank screens.
- A project's workspace count didn't drop after one was deleted.

## [0.1.2] - 2026-11-24

### Fixed

- A crash, and blank gaps in a chat, when a reply grew while its row was still being prepared.
- The chat flickering while rows kept re-measuring each other.
- Stopped subagents and workers stayed in the toolbar above the composer.

## [0.1.1] - 2026-11-24

### Added

- Subagents and Orca workers in chat, grouped under their parent in workspace and agent lists.
- An optional two-line Picture in Picture that cycles through working agents on every paired desktop.
- Terminal agent sessions open as a read-only chat.

### Fixed

- A reply that arrived whole could stop halfway on screen until the chat was reopened.
- A notification about the workspace on screen still showed, and tapping it opened the workspace again.
- A desktop could stay on loading after its connection dropped mid-refresh.
- Picture in Picture opens on leaving only for the chat's own turn, not for a subagent left running.

## [0.1.0] - 2026-11-24

### Added

- Native Swift and UIKit client for Orca on iOS 26: pairing, Feed, Bots, Agents, Usage, Automations,
  workspaces and tabs, a Ghostty terminal, source control and pull requests, Tasks, browser tabs and settings.
- Live Activities and the Dynamic Island, Picture in Picture for chats and terminals.
- Push notifications through a community gateway on Cloudflare Workers.
- Chat: quote, `/btw` side questions, send-or-queue, streaming thoughts and replies, tool calls that expand in
  place, a context usage ring, tappable file paths.
- Composer: paste and drop attachments, photos and videos picked in place, `/` commands and `@` file mentions.
- Settings › Orca iOS: sending, tips, hidden tabs, Picture in Picture and Live Activities.
