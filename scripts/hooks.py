#!/usr/bin/env python3
"""Connect or disconnect Buddy's hook in ~/.claude/settings.json.

    python3 scripts/hooks.py install     copies build/buddy-hook to ~/.claude/hooks and adds it
    python3 scripts/hooks.py uninstall   removes every Buddy entry (and the hook)

Run ./build.sh first. Other hooks are left alone. A timestamped backup is written
before any change, and nothing is written when nothing changes.
"""
import json
import os
import shutil
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLAUDE = Path.home() / ".claude"
SETTINGS = CLAUDE / "settings.json"
HOOK = CLAUDE / "hooks" / "buddy-hook"
OLD_HOOK = CLAUDE / "hooks" / "buddy-hook.sh"
EVENTS = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
          "PermissionRequest", "Notification", "Stop", "StopFailure", "SessionEnd"]


def is_buddy_hook(hook):
    command = hook.get("command") if isinstance(hook, dict) else None
    return isinstance(command, str) and "buddy-hook" in command


def group_hooks(group):
    hooks = group.get("hooks") if isinstance(group, dict) else None
    return hooks if isinstance(hooks, list) else []


def is_buddy(group):
    return any(is_buddy_hook(h) for h in group_hooks(group))


def strip(settings):
    """Takes out Buddy's hooks and nothing else. A group, an event or "hooks" itself goes only
    when that is what emptied it; anything of an unexpected shape stays as it was."""
    hooks = settings.get("hooks")
    if not isinstance(hooks, dict):
        return
    found = False
    for event, groups in list(hooks.items()):
        if not isinstance(groups, list) or not any(is_buddy(g) for g in groups):
            continue
        found = True
        kept = []
        for group in groups:
            if is_buddy(group):
                rest = [h for h in group["hooks"] if not is_buddy_hook(h)]
                if not rest:
                    continue
                group = {**group, "hooks": rest}
            kept.append(group)
        if kept:
            hooks[event] = kept
        else:
            del hooks[event]
    if found and not hooks:
        del settings["hooks"]


def check_can_add(settings):
    """Exits, before anything is written, rather than replace a value install cannot read."""
    hooks = settings.get("hooks", {})
    if not isinstance(hooks, dict):
        sys.exit(f'{SETTINGS}: "hooks" is not an object; nothing changed')
    for event in EVENTS:
        if not isinstance(hooks.get(event, []), list):
            sys.exit(f"{SETTINGS}: hooks.{event} is not a list; nothing changed")


def read_settings():
    """settings.json's bytes, None when there is no file."""
    try:
        return SETTINGS.read_bytes()
    except FileNotFoundError:
        return None


def dangling():
    return SETTINGS.is_symlink() and not SETTINGS.exists()


def main():
    action = sys.argv[1] if len(sys.argv) > 1 else ""
    if action not in ("install", "uninstall"):
        sys.exit(__doc__)

    # A link that leads nowhere (dotfiles that are not mounted, say) must not pass for no settings.
    if dangling():
        sys.exit(f"{SETTINGS} is a link to a file that cannot be reached; nothing changed")
    before = read_settings()
    original = "{}" if before is None else before.decode()
    settings = json.loads(original)
    if not isinstance(settings, dict):
        sys.exit(f"{SETTINGS} is not a JSON object; nothing changed")
    hooks = settings.get("hooks")
    groups = hooks.get("PermissionRequest") if isinstance(hooks, dict) else None
    approvals = any(is_buddy_hook(h) and "buddy-hook\" Approve" in h["command"]
                    for g in (groups if isinstance(groups, list) else []) for h in group_hooks(g))
    strip(settings)
    if action == "install":
        check_can_add(settings)

    if action == "install":
        built = ROOT / "build" / "buddy-hook"
        if not built.exists():
            sys.exit("build/buddy-hook is missing: run ./build.sh first")
        HOOK.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(built, HOOK)
        HOOK.chmod(0o755)
        hooks = settings.setdefault("hooks", {})
        for event in EVENTS:
            # The event name lets the hook trim PostToolUse payloads without parsing JSON.
            command = f'"$HOME/.claude/hooks/buddy-hook" {event}'
            hooks.setdefault(event, []).append(
                {"hooks": [{"type": "command", "command": command, "timeout": 5}]})
        # Answering Claude's questions from the notch: waits, while the chat shows the same question.
        hooks["PermissionRequest"].append({"matcher": "AskUserQuestion", "hooks": [
            {"type": "command", "command": '"$HOME/.claude/hooks/buddy-hook" Answer', "timeout": 6 * 3600}]})
        if approvals:  # only Buddy's Settings turns this on; keep it
            hooks["PermissionRequest"].append({"matcher": "^(?!(AskUserQuestion|ExitPlanMode)$).*", "hooks": [
                {"type": "command", "command": '"$HOME/.claude/hooks/buddy-hook" Approve', "timeout": 6 * 3600}]})
    # Hook files that settings.json may still name are removed only once the settings are saved.
    unused = [OLD_HOOK] if action == "install" else [HOOK, OLD_HOOK]

    if json.loads(original) == settings:
        for hook in unused:
            hook.unlink(missing_ok=True)
        print(f"{SETTINGS} already up to date")
        return
    # Refuse rather than save over an edit made since the read above. An edit that lands after this
    # check is still lost: the gap is narrowed, not closed.
    if dangling() or read_settings() != before:
        copied = f" ({HOOK} was already updated)" if action == "install" else ""
        sys.exit(f"{SETTINGS} changed meanwhile; the settings were left as they are{copied}. Run this again.")
    if SETTINGS.exists():
        backup = SETTINGS.with_name(f"settings.json.bak-buddy-{time.strftime('%Y%m%d-%H%M%S')}")
        os.close(os.open(backup, os.O_WRONLY | os.O_CREAT, 0o600))  # owner only until copy2 sets the old mode
        shutil.copy2(SETTINGS, backup)
        print(f"backup: {backup}")
    SETTINGS.write_text(json.dumps(settings, indent=2, ensure_ascii=False) + "\n")
    for hook in unused:
        hook.unlink(missing_ok=True)
    print(f"{action}ed Buddy hooks in {SETTINGS}")


if __name__ == "__main__":
    main()
