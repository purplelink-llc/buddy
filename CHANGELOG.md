# Changelog

## 0.16.1

### Changed
- When Connect, Disconnect or one of the two switches for questions and permission requests fails, Buddy says why and what to do, beside the control. A failed Connect also says so in the banner.
- The permission card writes out more characters that would draw nothing, such as blank filler letters and the empty braille pattern. Accented letters and single emoji read as before. A few variant marks are now written out too.

### Fixed
- **Your other hooks.** Connecting, repairing, disconnecting and the two switches take out only Buddy's own hook. Before, another hook in the same group went with it. Buddy also keeps entries it cannot read, and refuses to connect if that would mean replacing one.
- **Your settings file.** If `~/.claude/settings.json` is a link, Buddy updates the file it points to and the link stays. The file keeps its permission mode. A file that cannot be read, or a link that leads nowhere, is no longer treated as empty.
- If `settings.json` changes while Buddy is saving, Buddy reads it again and applies its change to the newer file. If it keeps changing, Buddy leaves it alone. An edit made in the instant just before the save can still be lost.
- A switch no longer shows as off just because `settings.json` has become unreadable.
- A rate limit on exact usage now says it is a rate limit, without telling you to sign in again. Buddy waits before asking again, and keeps your last exact numbers on screen with their age while they still apply. A server error at Anthropic no longer tells you to sign in either.
- A permission request you answered in the terminal no longer stays in the list after a No with an instruction, a No to a helper or a failed command, or while a command you approved is still running. Clearing can take up to about 20 seconds. If you approve a long command for a helper, the request stays until the command ends. Checked only with the terminal `claude` 2.1.358.

## 0.16.0

### Added
- **Review permission requests from terminal chats.** When a chat in a terminal asks to run something, **Review…** shows the whole command and the folder it runs in, then **Deny** or **Allow once**. Buddy never allows anything for later, and no key presses these buttons. A request longer than 16 lines can be denied here but only allowed in the terminal. Characters that hide or reorder text are written out. This is off until you turn it on under Settings > General. The prompt stays in the terminal too, and the first answer counts.

### Changed
- When you answer in the terminal, the request leaves the list at once.
- With automatic installs on, Buddy puts a downloaded update in place by itself once no chat is working or waiting for you. Before, it waited until you quit Buddy, so some copies stayed several versions behind.

### Fixed
- Clicking a chat opens its exact Terminal or iTerm2 tab again. Recent versions of Claude Code start hooks away from the terminal, so Buddy only brought the app forward.
- A file read finishing beside a permission request no longer hides that the chat is waiting for you.
- VoiceOver can move to the choices inside a chat's row.

## 0.15.0

### Added
- **Answer Claude's questions from the list.** When a chat asks you something, its choices appear under it. Click one, press its number, or write your own answer. The question stays in the chat too, and the first answer counts. If you already use Buddy, turn it on under Settings > General: it adds one entry to `~/.claude/settings.json`, with a backup beside it.
- **A new character.** The notch now has the purple dog from Buddy's icon. He reads, types, searches or watches a terminal along with your most recent chat, brings a small helper when Claude uses one, and falls asleep when nothing has happened for a minute.
- **An orange light** runs once around the notch when a chat needs you, and the dog taps the edge. If you miss it, he taps again after 1, 5 and 15 minutes, without a sound.
- **The answer in the list.** A finished chat shows the first lines of Claude's answer. **Show more** opens up to twelve lines.
- **Steps and helpers.** A working chat shows how far its plan is ("3 of 5 steps") and how many helpers are at work.
- **A keyboard shortcut.** Control-Shift-Command-B opens the chat that has waited longest, or shows its question, ready for the number keys. Change it or turn it off in Settings.
- **Quiet.** Right-click for **Quiet for an Hour** or to mute one chat, or turn on quiet while the microphone is in use. The dog still turns orange.
- **Hide chat details** replaces names, commands and answers with plain words, for when you share your screen.
- **Leave a chat out of Auto-continue** by right-clicking it while it is paused.

### Changed
- "Auto" is now called "Auto-continue".
- The number beside the dog has a thin bar under it instead of a time. The time left is still on the right of the notch.
- Rows stay where they are while you point at the list.
- Buddy uses far less processor time while the dog is on screen. He makes a short move now and then instead of moving all the time.

### Fixed
- A helper working in the background no longer hides that its chat is waiting for you.
- A chat whose window was closed partway no longer looks busy. It says "Closed before it finished".

## 0.14.0

### Added
- **Settings in plain sight.** The open list has a Settings button under it. Before, Settings was only in the right-click menu.
- **A clear button on each chat.** Point at a row and it lights up, with an X that clears it. Swiping still works.
- **VoiceOver.** Buddy reads the notch in words, and each chat is a button you can open or clear.

### Changed
- **Settings has three tabs:** General, Usage and Status. It opens on Status when the hook needs fixing.
- **Forgetting your usual hours asks first.** It was one click in the right-click menu, and learning them again takes about three weeks. It is now under Settings > Usage.
- **Easier to read.** Times and dates in the list are lighter, the reset column says "resets", and finished chats say "5 min ago".
- **One word for a chat.** "Session" now always means the 5-hour usage window.
- **Reduce Motion** stops the character's hops and glances and the opening animation.

### Fixed
- The run-out time in the usage rows was cut off at two-digit hours ("out Sun 10...").

## 0.13.4

### Security
- Updated Sparkle, the component that checks for and installs updates, to version 2.11.1. It includes security fixes for how updates are unpacked and installed. Nothing else in Buddy has changed.

## 0.13.3

### Fixed
- **Continue status line.** The status line now wraps to two lines and shows the full text in a tooltip on hover, so a "Couldn't continue: ..." reason is no longer cut off. The catch-all reason is shortened to 60 characters.
- **Accessibility notice stays current.** While the list is open, Buddy re-reads the Accessibility permission every 2 seconds (and only while it is open), so granting or revoking it updates the orange line without reopening the list.
- **Chat files caught mid-save.** A chat file modified in the last 3 seconds that fails the health check is checked once more after 1 second before it counts as unreadable.
- **Titles in large chat files.** A chat file over 4 MB with no title in its first 16 KB now gets its top-level title from a streaming scan. Nested "title" keys are ignored, the scan stops at 32 MB, and the result is cached by modification time and size.

### Changed
- **Copy Diagnostics.** It now includes the macOS version line, next to the Buddy version and build. It still has no paths, titles or user names.

## 0.13.2

### Fixed
- **Continue when the chat will not open.** If Buddy's second attempt to open the chat fails, it now stops, shows the orange "couldn't open that chat" line and types nothing. Before, the result of that second attempt was ignored, so it could keep looking for a message box in whichever chat was in front.
- **Cut-off chat files.** A chat file now has to end with a closing brace to count as readable, whatever its size and even when its title appears early in the file. A file cut off mid-write no longer passes as healthy.
- **Late chat titles.** A chat title stored after the first 16 KB of a chat file (files up to 4 MB) now shows instead of the folder name. Buddy parses such a file once and remembers the result until the file changes.
- **Continue now says why.** When Continue now sends nothing, the status line says why ("Couldn't continue: ...") instead of only "Continued 0 of N".

### Added
- **Last Continue in Copy Diagnostics.** Copy Diagnostics now ends with a "Last Continue:" line giving the outcome as one word and the time. It never includes chat titles, paths or reasons.

### Tests
- Added a check that focus returns to the previous app, and nothing is typed, when Auto cannot open a chat.

## 0.13.1

### Fixed
- **Accessibility notice.** Buddy reads the permission at launch and each time the list opens (hover, a waiting session, the setup banner), so the orange Open Privacy Settings line is no longer stale when the list opens by itself.
- **Chat titles unavailable.** A chat file that parses as a JSON object now counts as readable even with no title in its first 16 KB. Only files that fail to parse, or are not an object, show the notice. Files of 4 MB or more are not parsed and count as readable if they start with `{`.
- **Chat file check at launch.** Buddy checks the chat files once at launch, off the main thread, so Settings and the log report a problem before Settings is opened.
- **Continue now and Auto when the link fails.** If the `claude://` link cannot open the chat, Buddy shows the orange "couldn't open that chat" line, logs it and types nothing. Before, it could type into whichever chat was in front. Auto skips that chat and tries again later.

## 0.13.0

### Added
- **Hook health.** Buddy now notices when its hook entry is gone from `~/.claude/settings.json`, when `~/.claude/hooks/buddy-hook` is missing, or when the installed hook differs from the one in the app. It checks at launch and about once a minute (only when one of those files changed) and shows the Connect banner again, or an "Update Buddy's hook" banner for the older-hook case. Not now hides a repair banner until Buddy is next opened. After an app update, an older installed hook is refreshed silently (no banner); the Update banner stays for a hook changed by something else, and a removed settings entry is never re-added without asking.
- **Accessibility lost.** When Auto is on, or Continue now is offered, but Accessibility is not granted (for example after rebuilding an ad hoc signed copy), the open list shows an orange line with an Open Privacy Settings button. Buddy checks the permission each time the list opens, not continuously.
- **Chat titles unavailable.** When the Claude app's chat files exist but none of them can be read, Buddy logs it once per launch and Settings says "Chat titles unavailable: the Claude app changed its files". Folder names are shown instead. No notice appears when there are no chat files or at least one is readable.
- **Jump fallback.** When the `claude://code/continue` link cannot open a chat, or the Claude app is not running, the open list shows an orange line for 5 seconds saying so ("Opened Claude; couldn't open that chat" or "Claude isn't running; couldn't open that chat"). Buddy also brings the Claude app forward.
- **Status in Settings.** A Status section at the top of Settings shows the hook (connected, not connected, out of date or needs repair, with the app version), the time of the last hook event this run, Accessibility, and the state of exact usage. Reveal Log shows `~/Library/Logs/Buddy/buddy.log` in Finder.
- **Copy Diagnostics.** A button in Status copies the status lines plus the app, macOS and hardware version as plain text. It contains no paths, transcripts, chat titles or folder names.

### Changed
- The separate Hook status text, Accessibility row and About "Show Log" in Settings are gone; Status covers them. Connect, Disconnect, Update and Repair stay in the Claude Code section.

## 0.12.0

### Added
- **Which account.** The open list shows the Claude app's signed-in account, by the name you gave it with the account switcher (else the start of its email). When Claude Code is signed in to a different account, the line turns orange and says so, because exact usage comes from Claude Code's account, not the app's.
- **Your usual limit times.** Buddy keeps four weeks of the times your 5-hour session limit hit (a small private file, never sent anywhere; the first run reads them from Claude Code's transcripts) and shows the times of day it usually happens, such as "Limit usually ~1:15 PM, 5:20 PM". A time counts only when it comes up on at least three days and on a quarter of the days with any limit, so someone who runs out at all hours sees none. A chat retrying into the same limit, or several chats stopping at once, counts once.
- **Heads-up before a usual limit time (off by default).** At most one notification, up to an hour before a usual time, when the session is already 40% or more used.

## 0.11.0

### Added
- **Weekly usage in the notch.** Right-click the pill and choose Show Weekly Usage in the Notch (or Option-click it) to see the week ("W 41%") instead of the 5-hour session. Needs exact usage from Anthropic.
- **Pace.** Under the percent, "→130%" says where the window ends up by its reset at the rate so far: orange, with a warning sign, when it would run out first. The open list shows each window on one line with a tick on its bar for how much of the window's time has passed, and "out Thu 6 PM" when it would run out before it resets.
- **Your usual hours.** Buddy learns from Claude Code on this Mac when you usually work (a small private file, never sent anywhere), so the weekly forecast stops counting nights you never work, never shows less than your burn rate right now, and learns across weeks how much of your limit this Mac uses. Settings shows how much it has learned and how far off its mid-week forecasts have been; Forget Usage Habits clears it.
- **Days strip and daily budget.** The open list shows the week day by day against your usual day, and how much a day lasts you to the reset at an even pace.
- **Opus week.** When your plan has a separate weekly Opus limit, it gets its own row.
- **Heads-up (off by default).** One notification a week when even the low end of the forecast runs out more than a day before the week resets.

## 0.10.1

### Fixed
- Auto and **Continue now** stop typing the moment the Claude app leaves the front or the Mac locks, even partway through the word. Before, those checks ran only before typing started, so switching apps mid-word could send the rest of "continue" (and the Return) to the app you switched to.
- Buddy presses Return only when the chat's message box holds exactly "continue". If you typed into that box while Buddy was typing, it used to send your text along with it; now it leaves the box alone and tries again later.

## 0.10.0

### Fixed
- Auto and **Continue now** could open the Claude app's file picker instead of typing "continue". When some app had left a synthetic Command key held down, every key Buddy typed was sent as a shortcut: "continue" became Cmd-C, Cmd-O, Cmd-N… and Cmd-U opened the file picker. Buddy now sends each key with exactly the modifiers it means (none, for typing), releases a stuck modifier first, and stops if the first letter doesn't show up in the box.
- "Sent" now means the chat itself reported the new message. Before, an empty box counted as sent even when the text had gone somewhere else.
- The Send fallback presses the chat's own Send button, not another button whose name contains "send".

### Changed
- Buddy types with the Claude app in front again, and only after the app reports that chat's own message box as focused. Typing in the background (0.9.0) can't control which box gets the keys: with two chats side by side, "continue" could land in the other one. Buddy still puts you back in the app you were using afterwards.
- Buddy finds a chat's message box from the chat's own title, so with two chats side by side it always types into the right one.
- Settings opens shorter (460 × 560), can be resized to any size, and remembers the size and place you leave it at.

## 0.9.1

### Fixed
- Exact usage no longer asks for your Mac's password again and again. Claude Code rewrites its keychain sign-in each time it renews it, which removed Buddy's permission, so macOS asked again every few hours. Buddy now reads it through `/usr/bin/security`, the tool Claude Code stores it with, which is always allowed.
- Exact usage no longer drops back to the estimate every day. Claude Code's sign-in lasts about eight hours and only the `claude` command renews it, which the Claude app's chats don't do. When it has expired, Buddy runs `claude doctor` (a one-second health check that uses none of your plan) to renew it, then asks again.
- The README's description of what Buddy reads is clearer.

## 0.9.0

### Changed
- Auto and **Continue now** type in the background. Buddy opens the chat (the Claude app comes forward for about a second to switch to it), gives the keyboard straight back to the app you were in, and sends "continue" to the Claude app alone. What you type keeps going to your app, and Buddy's keys can't land anywhere else. If that doesn't send, Buddy falls back to typing with the Claude app in front, as before.
- Before typing, Buddy checks that the window shows the chat it means to continue.

### Fixed
- Buddy never sends or deletes text you left unsent in a chat's message box. A chat with a draft is left alone and tried again later; a "continue" left over from an earlier try is cleared first. Before, Buddy's "continue" was added to the end of whatever was in the box and sent with it.

## 0.8.0

### Fixed
- Auto no longer gives up on chats it never reached. If the Mac is locked when a limit resets, Buddy doesn't type (it would land in the password field) and tries again the moment you unlock, instead of holding the run open until morning and losing its retries.
- Tries that never reach a chat (locked screen, no message box, another run still busy) don't count against Auto's three.
- Right after you unlock, Buddy waits a few seconds for the Claude app to redraw, and if a chat's message box still doesn't appear it opens the chat again and brings the window forward. On 2026-10-22 every try right after unlocking ended with "no Prompt box appeared".
- Buddy's log no longer repeats the same exact-usage problem every three minutes.

### Added
- **Keep the Mac awake until they continue** (Settings → Usage limits, off by default). While Auto has chats waiting for a limit to reset, Buddy keeps the display from sleeping so the Mac doesn't lock, and lets it sleep again once they've continued. The Mac stays unlocked while you're away, so leave it off if that matters where you work. Closing the lid or locking by hand still stops Buddy until you unlock.

## 0.7.0

### Added
- A countdown just right of the notch to your next reset ("2h 19m", then "14:25" in the last hour). It counts to the session window's reset, or, in purple, to the usage limit that has chats paused. The status badge (needs you, finished, working) stays at the far right.

### Changed
- While a limit has chats paused, the right-hand badge shows an hourglass, since the countdown now sits beside the notch.

## 0.6.0

### Added
- With exact usage on, Settings shows which account Claude Code is signed in with (email and organization), so a wrong account is easy to spot. **Change** next to it offers **Switch Account…** (signs out, then opens Terminal with `claude auth login` so the browser asks which account to use) and **Sign Out…** (runs `claude auth logout` after you confirm).

### Fixed
- When macOS refuses or you dismiss the keychain prompt, Buddy now says so ("turn exact usage off and on, then choose Always Allow") instead of reporting that no sign-in was found.

### Note
- Buddy has no account of its own: it uses Claude Code's sign-in. Signing out from Buddy also signs out `claude` in Terminal on that Mac. The Claude app keeps its own sign-in.

## 0.5.1

### Fixed
- Auto, **Continue now** and connection retries work again after the Claude app restarts or updates. The Claude app stopped showing its message box to Buddy until something asked for it, so every try ended with "no Prompt box appeared". Buddy now asks for it each time.

### Added
- When exact usage can't find or use Claude Code's sign-in, Settings shows a **Sign In…** button next to the message. It opens Terminal and runs `claude auth login`, which finishes in your default browser; Buddy picks up the sign-in within a few seconds.

## 0.5.0

### Added
- Session usage, always on: beside the character Buddy shows how much of your 5-hour session window you have used and when it resets ("≈64%" over "2:20"). It turns orange at 70% and red at 90%. The open list starts with a usage meter.
- Usage is estimated from the token counts in your chats on this Mac (marked "≈"), calibrated on your recent session limits. Turn on **Exact usage from Anthropic** in Settings for exact session and weekly numbers; Buddy then reads Claude Code's sign-in from your keychain and asks Anthropic every few minutes.
- Automatic updates through Sparkle. Buddy checks once a day and installs signed, notarized updates. **Check for Updates…** in Settings now checks right away, and **Check for updates automatically** turns the daily check off.

### Changed
- Buddy now uses the network for the daily update check (and for exact usage, if you turn it on). Before 0.5.0 it made no network connections.
- Once Buddy knows your usage, the pill stays beside the notch even when no chat is active, and it is a little wider to fit the numbers.

## 0.4.0

### Added
- A small Settings window: right-click Buddy, then **Settings…**. It has open at login, separate sounds for chats that need you and chats that finish, Auto, connection retries (now switchable), the Claude Code connection, whether Accessibility is allowed, the version, **Check for Updates…** (opens the releases page in your browser; Buddy itself still makes no network connections) and **Show Log**.

### Changed
- The right-click menu is now Settings…, Clear Finished Sessions and Quit Buddy. If you had turned Sounds off, both sounds start off.

## 0.3.2

### Fixed
- The list always shows chats that need you (orange) first, then finished chats waiting on your reply (green), then working ones (blue). Hovering the notch used to drop finished chats below working ones.

## 0.3.1

### Fixed
- Auto now continues each paused chat one minute after its own limit resets. Chats paused together can reset at different times, and Auto used to wait for the latest reset (and six more minutes) before continuing any of them.
- Auto tries again if a chat is still paused three minutes later (at most three tries), and leaves alone chats whose limit reset more than 12 hours ago.
- The countdown shows the next reset.

### Added
- Buddy keeps a small log at `~/Library/Logs/Buddy/buddy.log`.

## 0.3.0

### Added
- Chats stopped by a dropped connection ("Can't reach the API server", "Connection lost mid-response", or the Mac going to sleep mid-response) now recover on their own. Buddy shows them with a no-connection badge, and when the network comes back (or the Mac wakes) it opens each one and presses Try again, or types "continue". At most three tries per drop.

### Fixed
- The countdown beside the notch no longer runs under the camera. It now reads "1h 14m", then "14:25" under an hour. The banner keeps the full timer.

## 0.2.1

### Changed
- Buddy is now a purple pup: a new app icon (a cartoon Lab/Chow mix) and a new notch character with short upright ears. He still glances while Claude works, hops when a session needs you, and smiles with his tongue out when it finishes.

## 0.2.0 (first public release)

### Added
- Click a session to open its exact Claude app chat, Terminal or iTerm2 tab, or VS Code/Cursor window.
- Chat titles from the Claude app instead of folder names.
- Click or swipe a row to clear it until something new happens in that session.
- A scrolling list after six sessions.
- Usage limits: a countdown to the reset, paused chats listed (including ones paused before Buddy ran), Continue now, and Auto (types "continue" a few minutes after the reset).
- Connect to Claude Code from the app, with a first-run banner. Disconnect from the right-click menu.
- An app icon.

### Changed
- The hook is a small native program (about 4 to 5 ms per event instead of 25 to 30 ms for a shell script) and trims large tool output before Buddy reads it.
- Needs-you opens the list for 20 seconds, then shows a badge. Finished sessions keep a green check until you look.
- Signed with a Developer ID, so the Accessibility permission survives updates.

### Fixed
- A session no longer stays "working" after you press Esc.
- Buddy no longer watches every mouse movement on the system; first clicks on the pill no longer fall through.
- Buddy no longer asks macOS for its login-item status on every redraw.

## 0.1.0
- First version: a notch companion that shows Claude Code sessions working, needing you, and finished.
