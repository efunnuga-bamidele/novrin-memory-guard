# Novrin Memory Guard

Keeps a Novrin PC answering when memory runs short. It watches memory pressure, pauses background
work before the desktop stalls, tells you which apps use the most memory (with a way to close one),
and keeps a log so any slowdown can be explained later. It runs as your own user, never as root,
and never closes an app on its own: systemd-oomd stays the last resort.

Current version: 1.1.3 (see `CHANGELOG.md`). The command and the watchdog are described in
`docs/cli.md`, the design in `docs/design.md`.

## Mac

Install it from Novrin Store, or download the `.dmg` from the release page
(`-universal.dmg`, for Apple Silicon and Intel Macs with macOS 14 or later).

The first time you open it, macOS says it can't check the developer. Open System Settings, then
Privacy & Security, and click Open Anyway (on older macOS, right-click the app and choose Open). You
only need to do this once.

The window has a section for each kind of upkeep: Smart Care, Junk Cleanup, Protection, Performance, Applications, My
Clutter, Space Lens and Memory. Nothing is removed until you confirm; personal files and apps go to the Trash. To let it
check the Trash, Mail copies and Safari, turn on Memory Guard under System Settings, Privacy & Security, Full Disk Access.
The safety rules are in `docs/mac-care/design.md`.

It lives in the menu bar and watches macOS's own memory pressure level, plus free memory and swap.
Five tiles show where you stand: memory, apps, swap, safety and history.

It lists the apps using the most memory, grouped by app, with a Quit button that asks you to confirm
first. It never quits anything by itself, never offers terminals or system apps, and never touches
other users' processes. It warns you about low memory, apps that keep growing and apps over the
budget you set, and each warning has a Mute button. The log lives in
`~/Library/Application Support/Novrin Memory Guard/`.

It differs from the Linux version in three ways:

- It does not pause background work. The Linux version freezes indexing and Shield scans; macOS has
  no safe equivalent for a normal app.
- It says "Quit" where Linux says "Close".
- It reads the macOS pressure level instead of PSI.

To build it yourself:

```
cd macos && scripts/test.sh && scripts/build-app.sh --dmg
```

A release: push the tag, wait until GitHub has made the release, then add the signed `.dmg` from the Mac that holds the
signing identity:

```
NOVRIN_SIGN=IDENTITY macos/scripts/attach-to-release.sh
```
