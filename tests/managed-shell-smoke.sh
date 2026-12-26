#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mb-managed-shell-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
if [[ "${1:-}" == --require-no-dev-fd ]]; then
  [[ ! -e /dev/fd ]] || { printf '/dev/fd must be absent for this scenario\n' >&2; exit 1; }
fi
mkdir -p "$T/source/wp-content/mu-plugins" "$T/out" "$T/tmp"
printf '<?php\n' > "$T/source/wp-config.php"
printf core > "$T/source/index.php"
printf artifact > "$T/source/wordpress-package-test.tar.gz"
printf content > "$T/source/wp-content/custom.txt"
for name in '.htaccess' 'space name' $'line\nbreak' '--checkpoint=1' 'back\slash'; do
  printf '%s' "$name" > "$T/source/$name"
done
ln -s 'space name' "$T/source/root-link"
export TMPDIR="$T/tmp"
bash "$ROOT_DIR/lib/remote-source.sh" archive-root "$T/source" > "$T/root.tar.gz"
gzip -t "$T/root.tar.gz"
tar -xzf "$T/root.tar.gz" -C "$T/out"
for name in '.htaccess' 'space name' $'line\nbreak' '--checkpoint=1' 'back\slash'; do
  cmp "$T/source/$name" "$T/out/$name"
done
for name in wp-config.php index.php wordpress-package-test.tar.gz wp-content root-link; do
  [[ ! -e "$T/out/$name" && ! -L "$T/out/$name" ]]
done
bash "$ROOT_DIR/lib/remote-source.sh" archive-files "$T/source" > "$T/all.tar.gz"
tar -xzf "$T/all.tar.gz" -C "$T/out"
cmp "$T/source/wp-content/custom.txt" "$T/out/wp-content/custom.txt"
mkdir -p "$T/empty/wp-content"
printf '<?php\n' > "$T/empty/wp-config.php"
bash "$ROOT_DIR/lib/remote-source.sh" archive-root "$T/empty" > "$T/empty.tar.gz"
[[ -z "$(tar -tzf "$T/empty.tar.gz")" ]]
# Invoke the actual normalization scanner independently of WordPress/database
# preflight: these checks concern directory enumeration, not WP-CLI behavior.
sed '/^case "$command_name" in/,$d' "$ROOT_DIR/lib/remote-source.sh" > "$T/scan.sh"
printf '\nnormalization_scan\n' >> "$T/scan.sh"
mkdir "$T/source/wp-content/mu-plugins/wpengine-common"
printf unknown > "$T/source/wp-content/mu-plugins/"$'custom\nplugin.php'
bash "$T/scan.sh" scan "$T/source" auto wp-engine-v1 \
  'wpengine.mu.wpengine-common-v1|mu-plugins/wpengine-common' > "$T/normalization"
grep -qx 'normalization_rule_ids=wpengine.mu.wpengine-common-v1' "$T/normalization"
grep -qx 'normalization_unknown_count=1' "$T/normalization"
# The reviewed Kinsta loader and directory are distinct exclusions. A similarly
# named customer component must remain unclassified, never silently excluded.
mkdir -p "$T/kinsta/wp-content/mu-plugins/kinsta-mu-plugins"
printf '<?php\n' > "$T/kinsta/wp-config.php"
printf loader > "$T/kinsta/wp-content/mu-plugins/kinsta-mu-plugins.php"
printf custom > "$T/kinsta/wp-content/mu-plugins/kinsta-mu-plugins-custom.php"
bash "$T/scan.sh" scan "$T/kinsta" auto kinsta-v1 \
  'kinsta.mu.loader-v1|mu-plugins/kinsta-mu-plugins.php' \
  'kinsta.mu.platform-v1|mu-plugins/kinsta-mu-plugins' > "$T/kinsta-normalization"
grep -qx 'normalization_rule_ids=kinsta.mu.loader-v1,kinsta.mu.platform-v1' "$T/kinsta-normalization"
grep -qx 'normalization_unknown_count=1' "$T/kinsta-normalization"
# GridPane site shells expose htdocs plus a parent config, but omit basename
# and dirname. Exercise collection using only the remote tools needed here.
mkdir -p "$T/restricted-bin" "$T/gridpane/htdocs/wp-content" "$T/gridpane-out"
for utility in bash tar gzip find grep cat rm php; do
  ln -s "$(command -v "$utility")" "$T/restricted-bin/$utility"
done
printf '<?php\n' > "$T/gridpane/wp-config.php"
printf source > "$T/gridpane/htdocs/wp-content/example.txt"
for suffix in '' / ///; do
  PATH="$T/restricted-bin" bash "$ROOT_DIR/lib/remote-source.sh" archive-files "$T/gridpane/htdocs$suffix" > "$T/gridpane.tar.gz"
  tar -xzf "$T/gridpane.tar.gz" -C "$T/gridpane-out"
  cmp "$T/gridpane/htdocs/wp-content/example.txt" "$T/gridpane-out/wp-content/example.txt"
  [[ ! -e "$T/gridpane-out/wp-config.php" ]]
done
mkdir -p "$T/gridpane/other/wp-content"
if PATH="$T/restricted-bin" bash "$ROOT_DIR/lib/remote-source.sh" archive-files "$T/gridpane/other" > "$T/rejected.tar.gz" 2> "$T/rejected.log"; then
  printf 'Parent config outside htdocs unexpectedly accepted\n' >&2; exit 1
fi
[[ ! -s "$T/rejected.tar.gz" ]]
# The same shell has neither checksum binary. Match the standard digest,
# including empty input, and reject an unreadable/nonexistent file.
ln -s "$(command -v sort)" "$T/restricted-bin/sort"
ln -s /bin/true "$T/restricted-bin/wp"
sed '/^wp_site core is-installed/,$d' "$ROOT_DIR/lib/remote-verification.sh" > "$T/hash.sh"
cat >> "$T/hash.sh" <<'HASH'
printf 'abc' | hash_stream
hash_file "$root/wp-content/example.txt"
printf '' | hash_stream
if hash_file "$root/absent" >/dev/null 2>&1; then exit 1; fi
HASH
PATH="$T/restricted-bin" bash "$T/hash.sh" source "$T/gridpane/htdocs" > "$T/hashes"
{
  printf 'abc' | sha256sum | awk '{print $1}'
  sha256sum "$T/gridpane/htdocs/wp-content/example.txt" | awk '{print $1}'
  printf '' | sha256sum | awk '{print $1}'
} > "$T/expected-hashes"
cmp "$T/hashes" "$T/expected-hashes"
# SQL export must keep its staging file private and remove it on success or
# failure even when neither mktemp nor chmod is available in the source shell.
rm "$T/restricted-bin/wp"
cat > "$T/restricted-bin/wp" <<'WP'
#!/bin/bash
[[ " $* " == *' db export '* ]] || exit 1
php -n -r 'if ((fileperms($argv[1]) & 0777) !== 0600) { exit(1); }' "${@: -1}" || exit 1
printf 'SELECT 1;\n' > "${@: -1}"
[[ "${FAIL_EXPORT:-0}" != 1 ]]
WP
chmod +x "$T/restricted-bin/wp"
PATH="$T/restricted-bin" bash "$ROOT_DIR/lib/remote-source.sh" export-db "$T/gridpane/htdocs" wp-cli > "$T/export.sql"
grep -qx 'SELECT 1;' "$T/export.sql"
if FAIL_EXPORT=1 PATH="$T/restricted-bin" bash "$ROOT_DIR/lib/remote-source.sh" export-db "$T/gridpane/htdocs" wp-cli > "$T/failed.sql" 2>/dev/null; then exit 1; fi
[[ ! -s "$T/failed.sql" ]]
if TMPDIR="$T/missing-directory" PATH="$T/restricted-bin" bash "$ROOT_DIR/lib/remote-source.sh" export-db "$T/gridpane/htdocs" wp-cli > "$T/failed-temp.sql" 2>/dev/null; then exit 1; fi
[[ ! -s "$T/failed-temp.sql" ]]
# An enumeration error must fail closed rather than emit a partial archive.
mkdir "$T/bin"
printf '#!/usr/bin/env bash\nexit 23\n' > "$T/bin/find"
chmod +x "$T/bin/find"
if PATH="$T/bin:$PATH" bash "$ROOT_DIR/lib/remote-source.sh" archive-root "$T/source" > "$T/failed.tar.gz" 2> "$T/failed.log"; then
  printf 'Failed enumeration unexpectedly succeeded\n' >&2; exit 1
fi
[[ ! -s "$T/failed.tar.gz" ]]
grep -q 'could not enumerate source root files' "$T/failed.log"
[[ -z "$(find "$T/tmp" -mindepth 1 -print -quit)" ]]
printf 'Managed-shell collection smoke passed.\n'
