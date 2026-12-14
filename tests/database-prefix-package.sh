#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mb-prefix-package.XXXXXX")"
cleanup() {
  local result=$?
  if [[ $result -ne 0 ]]; then cat "$T/"*.log >&2; fi
  rm -rf "$T"
}
trap cleanup EXIT
mkdir -p "$T/package/database-package" "$T/package/htdocs/wp-content/plugins/example" "$T/target/wp-content"
printf '<?php\n$table_prefix = '\''wp_'\'';\n' > "$T/target/wp-config.php"
printf original > "$T/target/wp-content/original.txt"
printf plugin > "$T/package/htdocs/wp-content/plugins/example/plugin.php"
printf 'format=mb-wordpress-package-v1\nsource_table_prefix=ymwe_\n' > "$T/package/mb-wordpress-package-manifest"
for suffix in commentmeta comments links options postmeta posts term_relationships term_taxonomy termmeta terms usermeta users xspeed_scores; do
  printf 'CREATE TABLE `ymwe_%s` (`id` int, `value` text);\n' "$suffix"
done > "$T/package/database-package/site.sql"
printf "INSERT INTO \`ymwe_posts\` VALUES (1,'ymwe_posts email@example.test');\n" >> "$T/package/database-package/site.sql"
config_before="$(sha256sum "$T/target/wp-config.php")"
bash "$ROOT_DIR/bin/mb-migrator" import-staged "$T/package" --target-root="$T/target" --db-import=no --mu-plugins=skip --root-extras=skip --cleanup=no --dry-run --yes > "$T/import.log" 2>&1 || { cat "$T/import.log"; exit 1; }
grep -q 'CREATE TABLE `wp_posts`' "$T/package/package-combined-phpmyadmin-import.sql"
grep -q 'ymwe_posts email@example.test' "$T/package/package-combined-phpmyadmin-import.sql"
test "$(sha256sum "$T/target/wp-config.php")" = "$config_before"
test "$(cat "$T/target/wp-content/original.txt")" = original
test ! -e "$T/target/wp-content/plugins/example/plugin.php"
# Unsupported multi-prefix SQL must fail even without --dry-run, before file copy.
printf 'CREATE TABLE `alien_posts` (`id` int);\n' >> "$T/package/database-package/site.sql"
if bash "$ROOT_DIR/bin/mb-migrator" import-staged "$T/package" --target-root="$T/target" --db-import=no --mu-plugins=skip --root-extras=skip --cleanup=no --yes > "$T/rejected.log" 2>&1; then
  echo 'Expected conflicting dump rejection' >&2; exit 1
fi
grep -q 'normalization failed before restore' "$T/rejected.log"
test ! -e "$T/target/wp-content/plugins/example/plugin.php"
test "$(sha256sum "$T/target/wp-config.php")" = "$config_before"
echo 'Prefix-aware package integration and rejection-before-copy passed'
