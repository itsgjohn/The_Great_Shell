#!/bin/sh
# Runs after Edit/Write. Checks POSIX sh scripts; exit 2 sends errors back to the agent.
f=$(sed -n 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
[ -f "$f" ] || exit 0
case "$f" in
  *.sh) ;;
  *) head -n 1 "$f" | grep -q '^#!/bin/sh' || exit 0 ;;
esac
out=$(sh -n "$f" 2>&1) || { echo "$out" >&2; exit 2; }
if command -v shellcheck >/dev/null 2>&1; then
  out=$(shellcheck -s sh -S warning "$f" 2>&1) || { echo "$out" | head -n 30 >&2; exit 2; }
fi
exit 0
