#!/usr/bin/env bash
set -euo pipefail
umask 077
remote="$1"; target="$2"; archive_sha="$3"; saved="$4"; expected_url="$5"; expected_helpers="$6"
transport="${7:-archive}"
ROOT_DIR="$remote/runner"
[[ ! -L "$remote" && ! -L "$saved" ]] || exit 1
outcome=recovered
if [[ "$transport" == relay ]]; then
  # A restore can outlive the SSH connection that started it. Never race it.
  import_pid="$(cat "$remote/import-pid" 2>/dev/null || true)"
  if [[ "$import_pid" =~ ^[0-9]+$ ]] && kill -0 "$import_pid" 2>/dev/null; then exit 1; fi
  # The importer changes nothing but its HTTP hold before the snapshot is complete.
  [[ "$(cat "$saved/snapshot-ready" 2>/dev/null || true)" == replacement-v1 ]] || outcome=unchanged
fi
if [[ "$outcome" == recovered ]]; then
  [[ -d "$saved" ]] || exit 1
  [[ "$(cat "$saved/target-root")" == "$target" ]] || exit 1
  [[ "$(cat "$saved/replacement-mode")" == replacement-v1 ]] || exit 1
fi
case "$transport" in
  archive) [[ "$(sha256sum "$remote/archive/backup.zip" | awk '{print $1}')" == "$archive_sha" ]] || exit 1 ;;
  relay) [[ ! -L "$remote/current-run-id" && "$(cat "$remote/current-run-id")" == "$archive_sha" ]] || exit 1 ;;
  *) exit 1 ;;
esac
[[ "$(cat "$ROOT_DIR/lib/replacement.sh" "$ROOT_DIR/lib/replacement-files.php" "$ROOT_DIR/lib/replacement-hold.php" "$ROOT_DIR/lib/wp-cli.sh" "$ROOT_DIR/lib/util.sh" | sha256sum | awk '{print $1}')" == "$expected_helpers" ]] || exit 1
mkdir "$remote/recovery-lock" || exit 1
trap 'rmdir "$remote/recovery-lock"' EXIT
# shellcheck source=lib/util.sh
source "$ROOT_DIR/lib/util.sh"
# shellcheck source=lib/wp-cli.sh
source "$ROOT_DIR/lib/wp-cli.sh"
# shellcheck source=lib/replacement.sh
source "$ROOT_DIR/lib/replacement.sh"
if [[ "$outcome" == unchanged ]]; then
  # No snapshot, no change: release only MightyBox's own unmodified hold files.
  mu="$target/wp-content/mu-plugins"
  [[ ! -L "$mu" ]] || exit 1
  for pair in replacement-hold.php:mb-migrator-replacement-hold.php migration-safety.php:mb-migrator-safety.php; do
    file="$mu/${pair#*:}"
    if [[ -e "$file" || -L "$file" ]]; then
      [[ ! -L "$file" ]] && cmp -s "$ROOT_DIR/lib/${pair%%:*}" "$file" || exit 1
      rm -f "$file"
    fi
  done
elif [[ -e "$saved/restored" ]]; then
  replacement_validate_snapshot "$saved" >/dev/null
  replacement_verify_recovered "$target" "$saved" >/dev/null
  # A worker can stop between marking the verified restore and releasing its
  # HTTP hold. Complete only that release; never import the database again.
  hold="$target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
  if [[ -e "$hold" || -L "$hold" ]]; then
    [[ ! -L "$target/wp-content/mu-plugins" && ! -L "$hold" ]] || exit 1
    cmp -s "$ROOT_DIR/lib/replacement-hold.php" "$hold" || exit 1
    rm -f "$hold"
  fi
else
  replacement_rollback "$target" "$saved" >/dev/null
fi
[[ ! -e "$target/wp-content/mu-plugins/mb-migrator-replacement-hold.php" && ! -L "$target/wp-content/mu-plugins/mb-migrator-replacement-hold.php" ]]
[[ ! -e "$target/wp-content/mu-plugins/mb-migrator-safety.php" && ! -L "$target/wp-content/mu-plugins/mb-migrator-safety.php" ]]
wp_in_root "$target" --skip-plugins --skip-themes core is-installed >/dev/null
[[ "$(wp_in_root "$target" --skip-plugins --skip-themes option get home)" == "$expected_url" ]]
[[ "$(wp_in_root "$target" --skip-plugins --skip-themes option get siteurl)" == "$expected_url" ]]
printf '%s' "$outcome"
