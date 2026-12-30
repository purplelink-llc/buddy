# Buddy

Buddy is a small companion for Claude Code that lives in your MacBook notch. It shows what each Claude Code session is doing, and it opens when a session needs you.

![Buddy's list: one session needs your OK, one finished with the start of its answer, one editing a file](design/demo/list.png)

Buddy is an independent open-source project by Purplelink LLC. It is not made by, affiliated with, or endorsed by Anthropic. Claude and Claude Code are trademarks of Anthropic.

## What it does

- **Working:** a purple dog sits beside the notch and does what Claude does: reads, types, searches or watches a terminal. A blue dot (and a count) shows how many sessions are busy, and each row shows its steps and helpers.
- **Needs you:** when a session asks for permission, asks a question, or has a plan for you to review, an orange light runs around the notch, the dog taps the edge, and Buddy plays a sound and opens for 20 seconds. After that an orange badge stays until you answer, and the dog taps again after 1, 5 and 15 minutes.
- **Questions:** when Claude asks you to choose, the choices appear in the list. Click one, press its number, or write your own answer. The same question stays open in the chat, and the first answer counts.
- **Permission requests (optional, terminal chats only):** turn on **Review permission requests from terminal chats** in Settings, and a request gets a **Review…** button. It shows the whole command and its folder, then **Deny** or **Allow once**. Buddy never allows anything for later. A request too long to show whole can only be allowed in the terminal. The prompt stays open there too, and the first answer counts.
- **Finished:** Buddy smiles, plays a chime, says how long the turn took ("Finished in 3m 12s"), and shows the start of the answer. A green check stays until you hover the notch.
- **Jump to it:** click a session to open that exact chat in the Claude app, that exact Terminal or iTerm2 tab, or that project's VS Code or Cursor window. Click or swipe a row to clear it.
- **Keyboard:** Control-Shift-Command-B opens the chat that has waited longest. Change it in Settings.
- **Quiet and private:** right-click for an hour of quiet or to mute one chat. Settings can also keep Buddy quiet while the microphone is in use, and hide chat names, commands and answers while you share your screen.
- **Usage:** beside the character, Buddy always shows how much of your 5-hour session window you have used; just right of the notch, a countdown shows how long until it resets (estimated from your chats on this Mac, or exact from Anthropic if you opt in). The top of the list adds a meter, plus your weekly usage when exact.
- **Updates:** Buddy checks for a new version once a day and installs it for you (signed and notarized, through Sparkle). Turn it off in Settings.
- **Usage limits:** when a limit pauses your chats, Buddy counts down to the reset and lists the paused chats (including ones paused before Buddy was running). **Continue now** types "continue" into each of them, and **Auto-continue** does it for you about a minute after each chat's own limit resets (trying again up to three times if a chat is still paused). Buddy brings the Claude app forward for a few seconds to type, only into that chat's own message box, then puts you back where you were; it leaves alone any chat with unsent text in its box. Buddy can't type into a locked Mac, so it tries again the moment you unlock; **Keep the Mac awake until they continue** in Settings keeps it from idle-locking while chats wait.
- **Dropped connections:** when a chat stops because the network dropped or the Mac went to sleep, Buddy retries it on its own once you are back online. It presses the chat's **Try again** button (or types "continue"), at most three times.

![The usage-limit banner: a countdown, two paused chats, and Auto-continue turned on](design/demo/limit.png)

![Buddy beside the notch: session usage on the left, the countdown to the reset and two working chats on the right](design/demo/collapsed-usage.png)

Buddy has no Dock icon and no account. Until it knows your usage, it hides completely when nothing is happening.

![A question from Claude with three choices and a field for your own answer](design/demo/list-question.png)

![A permission request from a terminal chat: the whole command, its folder, and the Deny and Allow once buttons](design/demo/list-review.png)

## Install

You need a Mac with Apple silicon, macOS 14 or later, and Claude Code (the `claude` command or the Code tab of the Claude app).

1. Download `Buddy.zip` from the [latest release](../../releases/latest) and move `Buddy.app` to Applications.
2. Open Buddy. It appears in the notch with a **Connect Buddy to Claude Code** banner.
3. Click **Connect**. Buddy adds its hook to `~/.claude/settings.json` (a backup is kept next to it) and copies a small program to `~/.claude/hooks/buddy-hook`. One of the entries lets you answer Claude's questions from Buddy; you can turn it off in Settings.

Sessions that start after you connect appear in Buddy. Hover over the notch and click **Settings** for sounds, open at login, the shortcut, Auto-continue, connection retries, and checking for updates.

To use **Continue now** and **Auto-continue** with the Claude app, allow Buddy in System Settings > Privacy & Security > Accessibility. Buddy asks the first time you use them.

## What Buddy can access

Buddy asks for more than most small apps, so here is all of it.

- **Your Claude Code events.** Claude Code runs `buddy-hook` at each step of a session (a prompt, a tool call, a question, a finish). The hook writes the event to a folder that exists only while Buddy is running. The finish event includes Claude's last answer. Buddy shows the start of it and keeps it only in memory. The hook adds about 4 to 5 ms per event on an M-series Mac. When Buddy is closed, the hook does nothing. With **Answer questions from Buddy** on, one more copy of the hook waits while a question is open and passes your answer to Claude Code. That entry answers only questions. With **Review permission requests from terminal chats** on (it is off until you turn it on), another copy waits in the same way while a terminal chat asks for permission, and passes on only the button you pressed: allow this once, or deny.
- **The ends of your session transcripts.** Buddy reads the end of a transcript in three cases. The first is to notice that you pressed Esc (Claude Code sends no event for that). The second is to find chats a usage limit paused. For these two it reads the last 64 KB. The third is while a chat waits for your permission, to see whether you have already answered. For this it reads the last 256 KB of the chat's transcript, or of the helper's own transcript when a helper asked. Buddy never sends them anywhere.
- **The Claude app's chat list.** Buddy reads the first 16 KB of each chat file in `~/Library/Application Support/Claude`. It uses them to show chat titles instead of folder names and to find paused chats.
- **Accessibility (optional).** Buddy uses it only to type "continue" into paused Claude app chats, or to press **Try again** in a chat a dropped connection stopped. It waits until the screen is unlocked (and, for **Auto-continue**, until you stop typing), then puts you back in the app you were using.
- **Whether the microphone is on (optional).** With "Quiet while the microphone is in use" turned on, Buddy checks one macOS flag when a chat needs you or finishes. It never listens, so macOS asks for nothing.
- **One keyboard shortcut.** macOS tells Buddy when that one combination is pressed. Buddy sees no other keys.
- **Automation (optional).** macOS asks once before Buddy brings a Terminal or iTerm2 tab forward or sends "continue" to it.

Buddy keeps a small log of what it does (chat titles included) in `~/Library/Logs/Buddy/buddy.log`, capped at about 1 MB.

- **Token counts in your transcripts** (for the usage row). Buddy adds up the tokens your chats on this Mac used in the current 5-hour window and compares that with what your recent session limits took. It shows the result with "≈".
- **Your Claude Code sign-in (optional, off by default).** If you turn on **Exact usage from Anthropic** in Settings, Buddy reads Claude Code's sign-in from your keychain with `/usr/bin/security`, the same tool Claude Code stores it with, so there is no password prompt, and asks Anthropic's usage service every few minutes for your exact session and weekly usage. The sign-in is used only for that request and is never stored or logged. Claude Code's sign-in lasts about eight hours and only the `claude` command renews it, so when it has expired Buddy runs `claude doctor` (a one-second health check) to renew it. If Claude Code isn't signed in yet, **Sign In…** in Settings opens Terminal with `claude auth login`, which finishes in your browser. Settings also shows which account it is, with **Switch Account…** and **Sign Out…**; signing out there signs Claude Code out on that Mac.

Buddy uses the network for two things only: the daily update check (it fetches `appcast.xml` from this repository on GitHub, and the update itself from GitHub Releases), and exact usage if you turn it on. Both can be turned off in Settings. Everything else stays on your Mac.

## Known limits

Claude Code's hook events are documented. However, three Buddy features depend on parts of the Claude app that Anthropic does not document. An app update can break them without notice:

1. **Chat titles and paused-chat detection**, which read the Claude app's chat files.
2. **Jumping to a chat**, which uses the app's `claude://code/continue` link.
3. **Continue now and Auto-continue**, which type into the app's message box.

When one of these breaks, Buddy says so where it can:

- If the chat files exist but none can be read, Settings says chat titles are unavailable and the list shows folder names. A file counts as readable when it parses as a JSON object, with or without a title; only files that fail to parse, or are not an object, trip the notice. A file must also end with a closing `}`, at any size, so a file cut off mid-write counts as unreadable even if its title appears early. Files over 4 MB are not parsed; they count as readable if they start with `{` and end with `}`, and Buddy looks for their top-level title with a streaming scan. Buddy checks once at launch, so Settings and the log report it before Settings is opened.
- If the `claude://` link cannot open a chat, an orange line says so for 5 seconds. Jumping also brings the Claude app forward when the link fails and Claude is running. Continue now and Auto-continue show the same line, write it to the log, and type nothing; Auto-continue skips that chat and tries again later, and the skipped try does not count against its three.
- If Auto-continue or Continue now is on without Accessibility, the open list shows an orange line with an Open Privacy Settings button. Buddy checks the permission at launch and every time the list opens, whether by hover, for a waiting session or for the setup banner. While the list stays open it re-reads the permission every 2 seconds, so granting or revoking it updates the line without reopening the list.
- If the hook entry or `~/.claude/hooks/buddy-hook` is missing or out of date, Buddy shows the Connect or Update banner. After a Buddy update, an older hook is refreshed without a banner.

**Settings > Status** lists the hook, the last event, Accessibility and exact usage, and **Copy Diagnostics** copies the same lines as plain text, including the macOS version and ending with a "Last Continue:" line (outcome word and time only), with no paths, transcripts or chat titles, for an issue report.

Some limits remain. The Continue status line wraps to two lines and has a tooltip with the full text, but a very long reason can still be cut off in a narrow notch. A chat title is found past the first 16 KB in files of any size. For files up to 4 MB Buddy parses the file; for larger ones it scans for the top-level title and ignores nested "title" keys, but it gives up after 32 MB, so a title beyond that is not shown. When a title is in the first 16 KB, Buddy finds it with a pattern match that can still pick a nested title there. A chat file changed in the last 3 seconds that fails the check is looked at once more after 1 second, so a file caught mid-save does not count as unreadable; the notice appears only when every file still fails. Buddy cannot tell when a link opens the wrong chat. Because these features rely on parts of the Claude app that Anthropic does not document, an update can still break one in a way Buddy does not detect. Please open an issue when that happens.

A custom `CLAUDE_CONFIG_DIR` is not supported. Buddy always uses `~/.claude`. Connect adds the hook to `~/.claude/settings.json`, so a Claude Code that takes its settings from another folder does not run it, and those sessions do not appear, even though Buddy shows the hook as connected. The usage estimate counts only chats saved under `~/.claude/projects`.

## Build from source

```bash
./build.sh test        # logic tests, run in a throwaway home folder
./build.sh --install   # build, copy to /Applications, relaunch
./build.sh demo        # render the README images from made-up sessions
```

`build.sh` signs with the first Developer ID Application identity in your keychain, or ad hoc when there is none (set `BUDDY_SIGN_ID` to choose). An ad hoc build loses its Accessibility permission each time you rebuild it.

## Uninstall

Hover over the notch, click **Settings**, open **Status** and click **Disconnect** next to Hook. Then quit Buddy and delete `/Applications/Buddy.app`. Disconnecting removes Buddy's hook entries and `~/.claude/hooks/buddy-hook`, and it leaves your other hooks alone.

## License

MIT. See [LICENSE](LICENSE).
