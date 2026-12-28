#!/usr/bin/env bash
set -euo pipefail
umask 077
remote="$1"; target="$2"; archive_sha="$3"; saved="$4"; expected_url="$5"; expected_helpers="$6"
transport="${7:-archive}"
ROOT_DIR="$remote/runner"
[[ ! -L "$remote" && ! -L "$saved" ]] || exit 1
outcome=recovered
protected_archive=no
if [[ "$transport" == archive && ! -L "$remote/snapshot-protocol-v1" && "$(cat "$remote/snapshot-protocol-v1" 2>/dev/null || true)" == "$saved" ]]; then
  protected_archive=yes
fi
if [[ "$transport" == relay || "$protected_archive" == yes ]]; then
  # A restore can outlive the SSH connection that started it. Never race it, or a
  # second recovery: hold the importer's lock until this one and its children end.
  command -v flock >/dev/null 2>&1 || exit 1
  exec 9>>"$remote/restore.lock"
  flock -n 9 || { printf busy; exit 0; }
  # The importer changes nothing but its HTTP hold before the snapshot is complete.
  [[ "$(cat "$saved/snapshot-ready" 2>/dev/null || true)" == replacement-v1 ]] || outcome=unchanged
  if [[ "$protected_archive" == yes && "$outcome" == unchanged && -e "$saved/restore-started" ]]; then
    exit 1 # Lost/corrupt snapshot evidence after mutation is never unchanged.
  fi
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
# The second digest is 0.1.18's helpers, so runs it left held stay usable.
helpers="$(cat "$ROOT_DIR/lib/replacement.sh" "$ROOT_DIR/lib/replacement-files.php" "$ROOT_DIR/lib/replacement-hold.php" "$ROOT_DIR/lib/wp-cli.sh" "$ROOT_DIR/lib/util.sh" | sha256sum | awk '{print $1}')"
[[ "$helpers" == "$expected_helpers" || "$helpers" == ca3bc518c842102dd66045760ad510d3b271958cf03076282f298caa492285b4 || "$helpers" == 01565cc4f32a23e9f882142a049ce02fa4eec8b9e2e31d2d530066f469eab14e ]] || exit 1
# A directory lock outlives a killed recovery, so the relay relies on its flock alone.
if [[ "$transport" == archive && "$protected_archive" != yes ]]; then
  mkdir "$remote/recovery-lock" || exit 1
  trap 'rmdir "$remote/recovery-lock"' EXIT
fi
# shellcheck source=lib/util.sh
source "$ROOT_DIR/lib/util.sh"
# shellcheck source=lib/wp-cli.sh
source "$ROOT_DIR/lib/wp-cli.sh"
# shellcheck source=lib/replacement.sh
source "$ROOT_DIR/lib/replacement.sh"
# A persistent object cache (WP Cloud runs Memcached) still holds the import's
# options after the database is restored. Flush it while the HTTP hold is on, or
# a request could read them and write them back. The retained helpers verify just
# before they release the hold, so flush there; runs of older engines get it too.
flush_cache() { wp_in_root "$target" --skip-plugins --skip-themes cache flush >/dev/null; }
eval "retained_$(declare -f replacement_verify_recovered)"
replacement_verify_recovered() {
  retained_replacement_verify_recovered "$@"
  flush_cache
}
if [[ "$outcome" == unchanged ]]; then
  # No snapshot, no change: release only MightyBox's own unmodified hold files.
  mu="$target/wp-content/mu-plugins"
  [[ ! -L "$mu" ]] || exit 1
  for pair in replacement-hold.php:mb-migrator-replacement-hold.php migration-safety.php:mb-migrator-safety.php; do
    file="$mu/${pair#*:}"
    if [[ -e "$file" || -L "$file" ]]; then
      if [[ "$transport" == archive ]]; then
        [[ "${pair%%:*}" == replacement-hold.php && ! -L "$saved/hold-owned" && "$(cat "$saved/hold-owned" 2>/dev/null || true)" == replacement-v1 ]] || exit 1
      fi
      [[ ! -L "$file" ]] && cmp -s "$ROOT_DIR/lib/${pair%%:*}" "$file" || exit 1
      rm -f "$file"
    fi
  done
elif [[ -e "$saved/restored" ]]; then
  # The restore was verified before it was marked; never import the database
  # again. A worker can stop between that mark and releasing the HTTP hold:
  # check once more, then release. Without the hold the site is live and has
  # moved on, so a repeated recovery must not compare it with the snapshot.
  hold="$target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
  if [[ -e "$hold" || -L "$hold" ]]; then
    [[ ! -L "$target/wp-content/mu-plugins" && ! -L "$hold" ]] || exit 1
    cmp -s "$ROOT_DIR/lib/replacement-hold.php" "$hold" || exit 1
    replacement_validate_snapshot "$saved" >/dev/null
    replacement_verify_recovered "$target" "$saved" >/dev/null
    rm -f "$hold"
  else
    # Released before, possibly by an engine that did not flush.
    flush_cache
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
