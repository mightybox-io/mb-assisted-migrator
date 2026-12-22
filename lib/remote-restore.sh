#!/usr/bin/env bash
# Runs a recoverable relay restore on the destination. A lost SSH connection must
# neither stop the importer half-way (its output goes to a private file) nor lose
# its result (the rollback point is recorded here, only after it succeeded).
set -euo pipefail
remote="$1"; rollback_dir="$2"; shift 2
# Recovery refuses while this process is alive.
(umask 077; printf '%s\n' "$$" > "$remote/import-pid"; : > "$remote/import.log")
status=0
"$@" > "$remote/import.log" 2>&1 || status=$?
if [[ "$status" -eq 0 ]]; then
  (umask 077; printf '%s\n' "$rollback_dir" > "$remote/current-rollback.tmp")
  mv "$remote/current-rollback.tmp" "$remote/current-rollback"
fi
rm -f "$remote/import-pid"
cat "$remote/import.log" || true
exit "$status"
