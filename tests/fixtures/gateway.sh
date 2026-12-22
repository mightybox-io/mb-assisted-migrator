#!/usr/bin/env bash
# The WP Cloud SSH gateway, for the SSH stand-ins to source: whatever a remote
# command writes to stderr arrives on stdout, and tools on the host warn there.
gateway() {
  exec 2>&1
  # Warn before the answer. A binary answer only carries what its command writes.
  case "$*" in *archive-root*|*export-db*) ;; *) printf '%s\n' "$GATEWAY_WARNING" ;; esac
  # Every script fed on stdin warns from inside itself, as df does in the target check.
  export BASH_ENV="$GATEWAY_HOST_ENV"
}
