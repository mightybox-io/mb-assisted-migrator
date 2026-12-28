#!/usr/bin/env bash

# Replacement is opt-in and requires a full, verified wp-content/database copy.
# shellcheck disable=SC2016 # PHP variables must remain literal.
# The hold stays installed on any failure; there is no automatic destructive retry.
replacement_content_kb() {
  local bytes
  bytes="$(php "$ROOT_DIR/lib/replacement-files.php" "$1" --bytes)" || die "Replacement content inventory failed"
  [[ "$bytes" =~ ^[0-9]+$ ]] || die "Replacement content size is unavailable"
  printf '%s\n' "$(((bytes + 1023) / 1024))"
}

# The limits of a complete snapshot, shared with the compatibility check.
replacement_snapshot_limit_kb=1048576

replacement_unheld() {
  local mu="$1/wp-content/mu-plugins"
  [[ ! -e "$mu/mb-migrator-replacement-hold.php" && ! -L "$mu/mb-migrator-replacement-hold.php" && ! -e "$mu/mb-migrator-safety.php" ]]
}

replacement_free_kb() {
  df -Pk "$1" | awk 'NR == 2 {print $4}'
}

replacement_content_fits() {
  local content_kb="$1" available_kb="$2"
  [[ "$content_kb" =~ ^[0-9]+$ && "$available_kb" =~ ^[0-9]+$ && "$content_kb" -lt "$replacement_snapshot_limit_kb" && "$available_kb" -gt $((replacement_snapshot_limit_kb * 2 + 524288)) ]]
}

replacement_total_fits() {
  local content_kb="$1" database_bytes="$2"
  [[ "$((content_kb + (database_bytes + 1023) / 1024))" -le "$replacement_snapshot_limit_kb" ]]
}

replacement_prepare() {
  local target="$1" hold="$1/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
  printf 'replacement-v1\n' > "$ROLLBACK_DIR/replacement-mode"
  command -v wp >/dev/null 2>&1 || die "Replacement requires WP-CLI"
  [[ -d "$target/wp-content" && ! -L "$target/wp-content" ]] || die "Replacement content root is unsafe"
  [[ ! -L "$target/wp-content/mu-plugins" ]] || die "Replacement requires a writable MU directory"
  replacement_unheld "$target" || die "Destination has an unresolved migration hold"
  local existing_kb available_kb
  existing_kb="$(replacement_content_kb "$target/wp-content")"
  available_kb="$(replacement_free_kb "$target")"
  replacement_content_fits "$existing_kb" "$available_kb" || die "Replacement snapshot exceeds the bounded capacity budget"
  mkdir -p "$target/wp-content/mu-plugins"
  printf 'replacement-v1\n' > "$ROLLBACK_DIR/hold-owned"
  install -m 644 "$ROOT_DIR/lib/replacement-hold.php" "$hold"
  (set +o posix; ulimit -f "$((replacement_snapshot_limit_kb - existing_kb))"; wp_in_root "$target" --skip-plugins --skip-themes db export "$ROLLBACK_DIR/database-before.sql" --skip-comments --skip-dump-date --order-by-primary --hex-blob) || die "Replacement database snapshot failed or exceeded its limit"
  [[ -s "$ROLLBACK_DIR/database-before.sql" ]] || die "Replacement database snapshot is empty"
  chmod 600 "$ROLLBACK_DIR/database-before.sql"
  existing_kb="$(replacement_content_kb "$target/wp-content")"
  available_kb="$(replacement_free_kb "$target")"
  [[ "$existing_kb" =~ ^[0-9]+$ && "$available_kb" =~ ^[0-9]+$ && "$available_kb" -gt $((existing_kb * 2 + 524288)) ]] || die "Replacement snapshot capacity is insufficient"
  local database_bytes
  database_bytes="$(wc -c < "$ROLLBACK_DIR/database-before.sql")"
  replacement_total_fits "$existing_kb" "$database_bytes" || die "Replacement snapshot exceeds the bounded capacity budget"
  mkdir -p "$ROLLBACK_DIR/full-content"
  rsync -rlp --checksum --exclude=/mu-plugins/mb-migrator-replacement-hold.php "$target/wp-content/" "$ROLLBACK_DIR/full-content/" || die "Replacement file snapshot failed"
  [[ -z "$(rsync -rlpn --checksum --delete --itemize-changes --exclude=/mu-plugins/mb-migrator-replacement-hold.php "$target/wp-content/" "$ROLLBACK_DIR/full-content/")" ]] || die "Replacement files changed during snapshot"
  php -r 'echo hash_file("sha256", $argv[1]), "\n";' "$ROLLBACK_DIR/database-before.sql" > "$ROLLBACK_DIR/database-before.sha256"
  php "$ROOT_DIR/lib/replacement-files.php" "$ROLLBACK_DIR/full-content" > "$ROLLBACK_DIR/files-before.json" || die "Replacement file inventory failed"
  printf 'replacement-v1\n' > "$ROLLBACK_DIR/snapshot-ready"
}

replacement_copy_content() {
  local source="$1" target="$2" category path relative name
  local -a excludes
  for category in plugins themes uploads; do
    [[ ! -L "$target/$category" ]] || die "Replacement category root is a symlink"
    mkdir -p "$source/$category" "$target/$category"
    excludes=()
    # Preserve provider-managed symlinks, including nested links. rsync exclusions
    # protect them from deletion as well as replacement.
    find "$target/$category" -type l -print0 > "$ROLLBACK_DIR/replacement-links"
    while IFS= read -r -d '' path; do
      relative="${path#"$target/$category/"}"
      relative="$(printf '%s' "$relative" | sed 's/[][?*\\]/\\&/g')"
      excludes+=("--exclude=/$relative")
    done < "$ROLLBACK_DIR/replacement-links"
    if [[ "$category" == plugins ]]; then
      find "$source/$category" "$target/$category" -mindepth 1 -maxdepth 1 -print0 > "$ROLLBACK_DIR/replacement-plugins"
      while IFS= read -r -d '' path; do
        name="$(basename "$path")"
        if is_platform_plugin_excluded "$name"; then excludes+=("--exclude=/$name"); fi
      done < "$ROLLBACK_DIR/replacement-plugins"
    fi
    # Category roots can be platform-owned sticky directories that the site
    # user may write into but cannot chmod. Preserve existing permissions;
    # --chmod still supplies safe permissions for newly created entries.
    # The restore itself uses umask 077 for private snapshots. rsync without
    # --perms applies its umask to new public content, so narrow this override
    # to the copy process; never weaken the surrounding private state mode.
    (umask 022; rsync -rlt --checksum --delete --no-perms --chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r \
      --no-owner --no-group --omit-dir-times "${excludes[@]}" "$source/$category/" "$target/$category/") || die "Replacement file copy failed"
  done
  rm -f "$ROLLBACK_DIR/replacement-links" "$ROLLBACK_DIR/replacement-plugins"
}

replacement_rollback() {
  local target="$1" saved="$2" hold="$1/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
  [[ -d "$target/wp-content" && ! -L "$target/wp-content" ]] || die "Recovery content root is unsafe"
  replacement_validate_snapshot "$saved"
  [[ ! -L "$target/wp-content/mu-plugins" ]] || die "Recovery MU directory is unsafe"
  if [[ -e "$hold" || -L "$hold" ]]; then
    if [[ -L "$hold" ]] || ! cmp -s "$ROOT_DIR/lib/replacement-hold.php" "$hold"; then
      die "Replacement hold changed"
    fi
  else
    mkdir -p "$target/wp-content/mu-plugins"
    install -m 644 "$ROOT_DIR/lib/replacement-hold.php" "$hold"
  fi
  # Reset removes tables introduced by the failed import before restoring the
  # previous complete database. Never apply the current source archive here.
  wp_in_root "$target" --skip-plugins --skip-themes db reset --yes || die "Recovery database reset failed"
  wpcli_import_checked "$target" "$saved/database-before.sql" || die "Recovery database import failed"
  rsync -rlp --checksum --delete --exclude=/mu-plugins/mb-migrator-replacement-hold.php "$saved/full-content/" "$target/wp-content/" || die "Recovery file restore failed"
  replacement_verify_recovered "$target" "$saved"
  touch "$saved/restored"
  rm -f "$hold"
}

replacement_validate_snapshot() {
  local saved="$1"
  [[ "$(cat "$saved/snapshot-ready")" == replacement-v1 ]] || die "Replacement snapshot is unavailable"
  [[ "$(php -r 'echo hash_file("sha256", $argv[1]);' "$saved/database-before.sql")" == "$(cat "$saved/database-before.sha256")" ]] || die "Replacement database snapshot changed"
  [[ -d "$saved/full-content" && ! -L "$saved/full-content" ]] || die "Replacement file snapshot is unavailable"
  php "$ROOT_DIR/lib/replacement-files.php" "$saved/full-content" > "$saved/files-check.json" || die "Replacement snapshot inventory failed"
  cmp -s "$saved/files-before.json" "$saved/files-check.json" || die "Replacement file snapshot changed"
  rm -f "$saved/files-check.json"
}

replacement_verify_recovered() {
  local target="$1" saved="$2" check
  [[ -d "$target/wp-content" && ! -L "$target/wp-content" ]] || die "Recovery content root is unsafe"
  [[ -z "$(rsync -rlpn --checksum --delete --itemize-changes --exclude=/mu-plugins/mb-migrator-replacement-hold.php "$saved/full-content/" "$target/wp-content/")" ]] || die "Recovered files differ from the snapshot"
  check="$saved/database-recovered.sql"
  (set +o posix; ulimit -f 1048576; wp_in_root "$target" --skip-plugins --skip-themes db export "$check" --skip-comments --skip-dump-date --order-by-primary --hex-blob) || die "Recovery database verification failed or exceeded its limit"
  cmp -s "$saved/database-before.sql" "$check" || die "Recovered database differs from the snapshot"
  rm -f "$check"
}
