#!/usr/bin/env bash
set -euo pipefail
remote="$1"; target="$2"; saved="$3"; run_id="$4"; expected_helpers="$5"
ROOT_DIR="$remote/runner"
[[ ! -L "$remote" && ! -L "$saved" && -d "$saved" ]] || exit 1
[[ ! -L "$remote/current-run-id" && "$(cat "$remote/current-run-id")" == "$run_id" ]] || exit 1
[[ "$(cat "$saved/target-root")" == "$target" ]] || exit 1
[[ "$(cat "$saved/replacement-mode")" == replacement-v1 && ! -e "$saved/restored" ]] || exit 1
# The second digest is 0.1.18's helpers, so runs it left held stay usable.
helpers="$(cat "$ROOT_DIR/lib/replacement.sh" "$ROOT_DIR/lib/replacement-files.php" "$ROOT_DIR/lib/replacement-hold.php" "$ROOT_DIR/lib/wp-cli.sh" "$ROOT_DIR/lib/util.sh" | sha256sum | awk '{print $1}')"
[[ "$helpers" == "$expected_helpers" || "$helpers" == 01565cc4f32a23e9f882142a049ce02fa4eec8b9e2e31d2d530066f469eab14e ]] || exit 1
# shellcheck source=lib/util.sh
source "$ROOT_DIR/lib/util.sh"
# shellcheck source=lib/wp-cli.sh
source "$ROOT_DIR/lib/wp-cli.sh"
# shellcheck source=lib/replacement.sh
source "$ROOT_DIR/lib/replacement.sh"
replacement_validate_snapshot "$saved" >/dev/null
