#!/usr/bin/env bash
# Runs a recoverable relay restore on the destination. A lost SSH connection must
# neither stop the importer half-way (its output goes to a private file) nor lose
# its result (the rollback point is recorded here, only after it succeeded).
set -euo pipefail
remote="$1"; rollback_dir="$2"; shift 2
# One importer or recovery at a time. The importer and its children inherit the
# lock, so it is held while any of them lives and the kernel frees it when they die.
# A pid would not do: SSH connections need not share a process namespace.
(umask 077; : >> "$remote/restore.lock")
exec 9>>"$remote/restore.lock"
flock -n 9 || { printf 'Another restore or recovery still holds this destination\n' >&2; exit 1; }
(umask 077; : > "$remote/import.log")
status=0
"$@" > "$remote/import.log" 2>&1 || status=$?
if [[ "$status" -eq 0 ]]; then
  (umask 077; printf '%s\n' "$rollback_dir" > "$remote/current-rollback.tmp")
  mv "$remote/current-rollback.tmp" "$remote/current-rollback"
fi
cat "$remote/import.log" || true
exit "$status"
