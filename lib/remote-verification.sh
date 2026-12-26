#!/usr/bin/env bash
set -euo pipefail

role="${1:-}"
root="${2:-}"
expected_url="${3:-}"
expected_safety="${4:-ignored}"
rollback_dir="${5:-}"
source_url="${6:-}"
safety_sha256="${7:-}"
replacement_policy="${8:-no}"
[[ "$replacement_policy" == yes || "$replacement_policy" == no ]] || exit 1

fail() {
  printf '[verification:error] %s\n' "$*" >&2
  exit 1
}

[[ "$role" == source || "$role" == destination ]] || fail "invalid verification role"
[[ "$root" =~ ^/[A-Za-z0-9._/-]+$ && -d "$root/wp-content" ]] || fail "invalid WordPress root"
command -v wp >/dev/null 2>&1 || fail "WP-CLI is unavailable"
command -v php >/dev/null 2>&1 || fail "PHP is unavailable"
command -v find >/dev/null 2>&1 || fail "find is unavailable"
command -v sort >/dev/null 2>&1 || fail "sort is unavailable"

if command -v sha256sum >/dev/null 2>&1; then
  hash_stream() { sha256sum | awk '{print $1}'; }
  hash_file() { sha256sum "$1" | awk '{print $1}'; }
elif command -v shasum >/dev/null 2>&1; then
  hash_stream() { shasum -a 256 | awk '{print $1}'; }
  hash_file() { shasum -a 256 "$1" | awk '{print $1}'; }
else
  # GridPane site shells omit checksum binaries; use bounded-memory PHP hashing.
  hash_stream() { php -n -r '$h = hash_init("sha256"); if (hash_update_stream($h, STDIN) === false) { exit(1); } echo hash_final($h), "\n";'; }
  hash_file() { php -n -r '$h = hash_file("sha256", $argv[1]); if ($h === false) { exit(1); } echo $h, "\n";' "$1"; }
fi

wp_site() (
  cd "$root" || return 1
  if [[ "$role" == source && "$(id -u)" -eq 0 ]]; then
    command -v runuser >/dev/null 2>&1 || fail "Cannot drop root privileges for source WP-CLI"
    local owner
    owner="$(stat -c %U "$root")" || fail "Cannot determine source site owner"
    [[ "$owner" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ && "$owner" != root ]] || fail "Source site owner is invalid"
    # GridPane's root SSH can execute shell commands while its site users may
    # be SFTP-only. Run WordPress as the site owner and skip optional WP-CLI
    # packages, which can be unreadable on older provider installations.
    runuser -u "$owner" -- env WP_CLI_PACKAGES_DIR=/nonexistent wp --skip-plugins --skip-themes "$@"
  else
    wp --skip-plugins --skip-themes "$@"
  fi
)

is_platform_plugin_excluded() {
  case "$1" in
    nginx-helper|redis-cache|redis-object-cache|redis-cache-pro|gridpane-redis-object-cache|wp-redis|wp-redis-cache|object-cache-pro|*redis*object*cache*) return 0 ;;
  esac
  return 1
}

wp_site core is-installed >/dev/null 2>&1 || fail "WordPress does not bootstrap"
home="$(wp_site option get home 2>/dev/null)" || fail "WordPress home is unavailable"
siteurl="$(wp_site option get siteurl 2>/dev/null)" || fail "WordPress siteurl is unavailable"
permalink_structure="$(wp_site option get permalink_structure 2>/dev/null)" || fail "WordPress permalink configuration is unavailable"
permalink_mode=plain
[[ -z "$permalink_structure" ]] || permalink_mode=pretty
permalink_sha256="$(printf '%s' "$permalink_structure" | hash_stream)"
[[ "$home" =~ ^https?://[^[:space:]]+$ && "$siteurl" =~ ^https?://[^[:space:]]+$ ]] || fail "WordPress URLs are invalid"

# The digest of every post and page, read 200 rows at a time: listing them all at
# once held the whole site's content in memory several times over.
# ID order, and the same post statuses as `wp post list --post_status=any`.
content="$(wp_site eval '
  global $wpdb;
  $urls = array_values(array_filter(array(rtrim((string) get_option("home"), "/"), rtrim((string) get_option("siteurl"), "/"))));
  $hidden = array_values(get_post_stati(array("exclude_from_search" => true)));
  $sql = "SELECT ID, post_type, post_status, post_name, post_title, post_content, post_excerpt, post_parent, menu_order FROM {$wpdb->posts} WHERE post_type IN (%s, %s)"
    . ($hidden ? " AND post_status NOT IN (" . implode(", ", array_fill(0, count($hidden), "%s")) . ")" : "")
    . " AND ID > %d ORDER BY ID LIMIT 200";
  $digest = hash_init("sha256");
  hash_update($digest, "[");
  $count = 0;
  $last = 0;
  do {
    $rows = $wpdb->get_results($wpdb->prepare($sql, array_merge(array("post", "page"), $hidden, array($last))), ARRAY_A);
    if ($wpdb->last_error !== "" || !is_array($rows)) { exit(1); }
    foreach ($rows as $row) {
      foreach (array("ID", "post_parent", "menu_order") as $key) { $row[$key] = (int) $row[$key]; }
      $last = $row["ID"];
      foreach ($row as $key => $value) { if (is_string($value)) { $row[$key] = str_replace($urls, "__MB_SITE_URL__", $value); } }
      $json = json_encode($row, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
      if ($json === false) { exit(1); }
      hash_update($digest, ($count++ ? "," : "") . $json);
    }
    $wpdb->flush();
  } while (count($rows) === 200);
  hash_update($digest, "]");
  echo "\nmb-content ", $count, " ", hash_final($digest), "\n";
' 2>/dev/null)" || fail "content inventory is unavailable"
[[ "$content" =~ mb-content\ ([0-9]+)\ ([a-f0-9]{64}) ]] || fail "content digest is invalid"
content_count="${BASH_REMATCH[1]}"
content_digest="${BASH_REMATCH[2]}"

# xSpeed regenerates this exact request log on normal page views. It is not
# uploaded media. Keep this exclusion identical to SSH collection below.
uploads="$root/wp-content/uploads"
# One process hashes the whole sorted list: a process per file outlasted the
# verification limit at 30,000 files. The digest is the one that way produced
# (sha256sum marks a name with a backslash or newline by a leading backslash).
# A file that cannot be read, vanished or is no longer a regular file fails.
media="$({
  if [[ -d "$uploads" ]]; then
    find "$uploads" -type f ! -path "$uploads/xspeed/hits.log" -print0 | LC_ALL=C sort -z
  fi
} | php -n -d display_errors=stderr -r '
  function refuse() { fwrite(STDERR, "A media file could not be read\n"); exit(1); }
  set_error_handler("refuse");
  $skip = strlen($argv[1]) + 1;
  $digest = hash_init("sha256");
  $count = 0;
  while (($path = stream_get_line(STDIN, 65536, "\0")) !== false) {
    if (!is_file($path) || is_link($path)) { refuse(); }
    $hash = hash_file("sha256", $path);
    if ($hash === false) { refuse(); }
    $mark = strpbrk($path, "\\\n") === false ? "" : "\\";
    hash_update($digest, substr($path, $skip) . "\0" . $mark . $hash . "\0");
    $count++;
  }
  echo $count, " ", hash_final($digest);
' "$uploads")" || fail "media inventory is unavailable"
[[ "$media" =~ ^([0-9]+)\ ([a-f0-9]{64})$ ]] || fail "media inventory is invalid"
media_count="${BASH_REMATCH[1]}"
media_digest="${BASH_REMATCH[2]}"

admin_count="$(wp_site user list --role=administrator --format=count 2>/dev/null)" || fail "administrator inventory is unavailable"
[[ "$admin_count" =~ ^[0-9]+$ ]] || fail "administrator count is invalid"

active_plugins="$(wp_site plugin list --status=active --field=name 2>/dev/null | while IFS= read -r plugin_slug; do
  if [[ -n "$plugin_slug" ]] && ! is_platform_plugin_excluded "$plugin_slug"; then
    printf '%s\n' "$plugin_slug"
  fi
done | LC_ALL=C sort)" || fail "active plugin inventory is unavailable"
active_plugins_count="$(printf '%s\n' "$active_plugins" | awk 'NF { count++ } END { print count + 0 }')"
active_plugins_digest="$(printf '%s' "$active_plugins" | hash_stream)"
active_theme="$(wp_site theme list --status=active --field=name 2>/dev/null | LC_ALL=C sort)" || fail "active theme inventory is unavailable"
active_theme_digest="$(printf '%s' "$active_theme" | hash_stream)"

page_url=""
if [[ "$role" == destination ]]; then
  page_url="$(wp_site eval '$pages = get_posts(["post_type" => "page", "post_status" => "publish", "numberposts" => 1, "orderby" => "ID", "order" => "ASC"]); if ($pages) { echo get_permalink($pages[0]->ID); }' 2>/dev/null)" || fail "Published page URL is unavailable"
  [[ "${#page_url}" -le 2048 ]] || fail "Published page URL exceeds the verification bound"
  [[ "$page_url" != *$'\n'* && "$page_url" != *$'\r'* ]] || fail "Published page URL is invalid"
fi

safety_state=ignored
rollback_state=not_checked
old_url_matches=0
if [[ "$role" == destination ]]; then
  expected_url="${expected_url%/}"
  source_url="${source_url%/}"
  [[ "$expected_url" =~ ^https?://[^[:space:]]+$ ]] || fail "expected destination URL is invalid"
  [[ "$source_url" =~ ^https?://[^[:space:]]+$ ]] || fail "source URL is invalid"
  case "$expected_safety" in enabled|disabled) ;; *) fail "expected safety state is invalid" ;; esac
  guard="$root/wp-content/mu-plugins/mb-migrator-safety.php"
  if [[ -f "$guard" && ! -L "$guard" && -n "$safety_sha256" && "$(hash_file "$guard")" == "$safety_sha256" ]]; then
    safety_state=enabled
  elif [[ ! -e "$guard" && ! -L "$guard" ]]; then
    safety_state=disabled
  else
    safety_state=unknown
  fi

  if [[ -n "$rollback_dir" && "$rollback_dir" =~ ^/[A-Za-z0-9._/-]+$ && -d "$rollback_dir" && ! -L "$rollback_dir" \
    && -f "$rollback_dir/target-root" && ! -L "$rollback_dir/target-root" \
    && "$(<"$rollback_dir/target-root")" == "$(cd "$root" && pwd -P)" \
    && -f "$rollback_dir/added-files" && ! -L "$rollback_dir/added-files" \
    && ! -e "$rollback_dir/restored" ]]; then
    rollback_state=ready
  else
    rollback_state=unavailable
  fi

  if [[ "$source_url" != "$expected_url" ]]; then
    exclusions=()
    skip_columns=guid
    if [[ "$replacement_policy" == yes ]]; then
      prefix="$(wp_site db prefix)" || fail "database prefix is unavailable"
      [[ "$prefix" =~ ^[A-Za-z0-9_]+$ ]] || fail "database prefix is invalid"
      exclusions+=("--skip-tables=${prefix}users,${prefix}usermeta")
      skip_columns=guid,user_email,user_login,user_nicename
    fi
    old_url_matches="$(wp_site search-replace "$source_url" "$expected_url" \
      --all-tables-with-prefix "${exclusions[@]}" --skip-columns="$skip_columns" --dry-run --precise --recurse-objects --format=count 2>/dev/null)" || fail "serialized URL verification is unavailable"
    [[ "$old_url_matches" =~ ^[0-9]+$ ]] || fail "serialized URL verification is invalid"
  fi
fi

printf 'permalink_mode=%s\n' "$permalink_mode"
printf 'permalink_sha256=%s\n' "$permalink_sha256"
printf 'wordpress=installed\n'
printf 'home=%s\n' "$home"
printf 'siteurl=%s\n' "$siteurl"
printf 'content_count=%s\n' "$content_count"
printf 'content_sha256=%s\n' "$content_digest"
printf 'media_count=%s\n' "$media_count"
printf 'media_sha256=%s\n' "$media_digest"
printf 'administrator_count=%s\n' "$admin_count"
printf 'active_plugins_count=%s\n' "$active_plugins_count"
printf 'active_plugins_sha256=%s\n' "$active_plugins_digest"
printf 'active_theme_sha256=%s\n' "$active_theme_digest"
printf 'old_url_matches=%s\n' "$old_url_matches"
printf 'safety_state=%s\n' "$safety_state"
printf 'rollback_state=%s\n' "$rollback_state"
printf 'page_url=%s\n' "$page_url"
