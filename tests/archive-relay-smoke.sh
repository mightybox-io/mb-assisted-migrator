#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mb-archive-relay-test.XXXXXX")"
# shellcheck disable=SC2154 # status is assigned inside this EXIT trap.
trap 'status=$?; if [[ "$status" -ne 0 ]]; then find "$T" -maxdepth 1 -name "*.log" -type f -exec sh -c '\''cat "$1" >&2'\'' sh {} \;; fi; if [[ "${MB_TEST_KEEP_TMP:-0}" == 1 ]]; then printf "Fixture: %s\n" "$T"; else rm -rf "$T"; fi' EXIT
export ARCHIVE_RELAY_TEST_ROOT="$T"
provider="${ARCHIVE_TEST_PROVIDER:-wpengine}"
mkdir -p "$T/target/wp-content" "$T/bin" "$T/home" "$T/state"
printf '<?php\n' > "$T/target/wp-config.php"
printf 'destination-key\n' > "$T/destination-key"
printf 'destination-known-hosts\n' > "$T/destination-known-hosts"
php -r '
  $zip = new ZipArchive(); $zip->open($argv[1], ZipArchive::CREATE);
  foreach ([
    "wp-content/mysql.sql" => "CREATE TABLE `wp_posts` (`ID` bigint, `post_type` text, `post_status` text, `post_name` text, `post_title` text, `post_content` text, `post_excerpt` text, `post_parent` bigint, `menu_order` int);\nINSERT INTO `wp_posts` VALUES (1,".chr(39)."post".chr(39).",".chr(39)."publish".chr(39).",".chr(39)."evidence".chr(39).",".chr(39)."Title".chr(39).",".chr(39)."Body".chr(39).",".chr(39).chr(39).",0,0);\n",
    "wp-content/plugins/sample/plugin.php" => "plugin",
    "wp-content/themes/sample/style.css" => "theme",
    "wp-content/themes/managed/style.css" => "source-theme",
    "wp-content/uploads/evidence.txt" => "archive-evidence",
    "wp-content/mu-plugins/wpengine-common/loader.php" => "excluded",
    "wp-content/mu-plugins/wpe-update-source-selector.php" => "excluded",
    "wp-content/mu-plugins/wpe-update-source-selector/classes/selector.php" => "excluded",
    "wp-content/object-cache.php" => "excluded"
  ] as $path => $body) $zip->addFromString($path, $body);
  $zip->close();
' "$T/backup.zip"

if [[ "$provider" == kinsta ]]; then
  php -r '
    $z=new ZipArchive();$z->open($argv[1]);$out=new ZipArchive();$out->open($argv[1].".new",ZipArchive::CREATE);
    for($i=0;$i<$z->numFiles;$i++){ $n=$z->getNameIndex($i);$v=$z->getFromIndex($i);
      if(str_starts_with($n,"wp-content/mu-plugins/") || $n==="wp-content/object-cache.php")continue;
      $out->addFromString($n==="wp-content/mysql.sql" ? "demo.sql" : "public/".$n,$v);
    }
    $out->addFromString("public/wp-config.php","<?php");$out->addFromString("public/wp-includes/version.php","<?php");
    $out->addFromString("public/wp-content/mu-plugins/kinsta-mu-plugins.php","excluded");
    $out->addFromString("public/wp-content/mu-plugins/kinsta-mu-plugins/cache.php","excluded");
    $out->close();$z->close();rename($argv[1].".new",$argv[1]);
  ' "$T/backup.zip"
fi

if [[ "$provider" == rocket || "$provider" == xcloud || "$provider" == gridpane ]]; then
  php "$ROOT_DIR/tests/$provider-relay-fixture.php" "$T/backup.zip"
fi

cat > "$T/bin/wp" <<'WP'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$ARCHIVE_RELAY_TEST_ROOT/wp-calls"
case "$*" in
  *'core is-installed'*) exit 0 ;;
  *'post list '*--format=json*)
    if [[ -f "$ARCHIVE_RELAY_TEST_ROOT/corrupt-content" ]]; then echo '[]'; else
      echo '[{"ID":1,"post_type":"post","post_status":"publish","post_name":"evidence","post_title":"Title","post_content":"Body","post_excerpt":"","post_parent":0,"menu_order":0}]'
    fi ;;
  *'eval-file '*archive-content-export.php*)
    if [[ ! -f "$ARCHIVE_RELAY_TEST_ROOT/corrupt-content" ]]; then
      echo '{"ID":1,"post_type":"post","post_status":"publish","post_name":"evidence","post_title":"Title","post_content":"Body","post_excerpt":"","post_parent":0,"menu_order":0}'
    fi ;;
  *'post list '*--format=count*) echo 2 ;;
  *'user list --role=administrator --format=count'*) echo 1 ;;
  *'user list --format=count'*) echo 1 ;;
  *'option get permalink_structure'*) printf '' ;;
  *'option get home'*|*'option get siteurl'*) echo https://destination.example.test ;;
  *'db query SELECT 1'*) echo 1 ;;
  *'db prefix'*|*'config get table_prefix'*) echo wp_ ;;
  *'db export '*)
    while [[ "$1" != export ]]; do shift; done
    if [[ "$2" == - ]]; then printf 'CREATE TABLE old_table (`id` int);\n';
    elif [[ -f "$ARCHIVE_RELAY_TEST_ROOT/fail-snapshot" ]]; then exit 1;
    else printf 'CREATE TABLE old_table (`id` int);\n' > "$2"; fi ;;
  *'db reset --yes'*) exit 0 ;;
  *'db import '*) [[ ! -f "$ARCHIVE_RELAY_TEST_ROOT/fail-import" ]] ;;
  *'search-replace '*--format=count*) echo 0 ;;
  *'search-replace '*) exit 0 ;;
  *'cache flush'*) exit 0 ;;
  *eval*) exit 0 ;;
  *) exit 80 ;;
esac
WP
cat > "$T/bin/ssh" <<'SSH'
#!/usr/bin/env bash
set -eu
while [[ "${1:-}" == -* ]]; do shift 2; done
printf called >> "$ARCHIVE_RELAY_TEST_ROOT/ssh-calls"
host="$1"; shift
[[ "$host" == dest@test ]] || exit 91
export HOME="$ARCHIVE_RELAY_TEST_ROOT/home"
source "$GATEWAY_LIB"
gateway "$*"
if [[ "$*" == 'bash -lc '* ]]; then eval "set -- $*"; exec bash -c "$3"; fi
exec bash -c "$*"
SSH
REAL_RSYNC="$(command -v rsync)"
export GATEWAY_LIB="$ROOT_DIR/tests/fixtures/gateway.sh"
export GATEWAY_WARNING='df: Warning: cannot read table of mounted file systems'
export GATEWAY_HOST_ENV="$T/host-env.sh"
cat > "$GATEWAY_HOST_ENV" <<'HOSTENV'
[[ $- != *s* ]] || printf '%s\n' "$GATEWAY_WARNING" >&2
HOSTENV
cat > "$T/bin/rsync" <<'RSYNC'
#!/usr/bin/env bash
set -eu
args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -e) shift 2; continue ;;
    dest@test:*) args+=("${1#*:}") ;;
    *) args+=("$1") ;;
  esac
  shift
done
exec "$ARCHIVE_RELAY_REAL_RSYNC" "${args[@]}"
RSYNC
cat > "$T/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -eu
printf 200
CURL
chmod +x "$T/bin/"*
export ARCHIVE_RELAY_REAL_RSYNC="$REAL_RSYNC"
export PATH="$T/bin:$PATH"
sha="$(sha256sum "$T/backup.zip" | awk '{print $1}')"
cp "$T/backup.zip" "$T/unknown.zip"
if [[ "$provider" == rocket || "$provider" == xcloud || "$provider" == gridpane ]]; then
  php "$ROOT_DIR/tests/$provider-relay-fixture.php" "$T/unknown.zip" unknown
else
  php -r '$z=new ZipArchive();$z->open($argv[1]);$z->addFromString(($argv[2]==="kinsta" ? "public/" : "")."wp-content/mu-plugins/customer.php","custom");$z->close();' "$T/unknown.zip" "$provider"
fi
unknown_sha="$(sha256sum "$T/unknown.zip" | cut -d' ' -f1)"
if "$ROOT_DIR/bin/mb-migrator" archive-relay "$T/unknown.zip" --provider="$provider" \
  --destination=dest@test --target-root="$T/target" --archive-sha256="$unknown_sha" \
  --old-url=https://source.example.test --new-url=https://destination.example.test \
  --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" \
  --state-dir="$T/state" > "$T/unknown.log" 2>&1; then
  echo 'Unknown component reached restore' >&2; exit 1
fi
test ! -e "$T/ssh-calls"
grep -q 'Archive normalization requires review' "$T/unknown.log"
# A category-root symlink must fail before copy, rollback or database mutation.
for category in plugins themes uploads; do
  fixture="$T/category-$category"
  mkdir -p "$fixture/target/wp-content" "$fixture/managed/sample"
  printf '<?php\n' > "$fixture/target/wp-config.php"
  printf provider-original > "$fixture/managed/sample/plugin.php"
  ln -s "$fixture/managed" "$fixture/target/wp-content/$category"
  : > "$T/wp-calls"
  if MB_MIGRATOR_ARCHIVE_POLICY="$fixture/policy.json" MB_MIGRATOR_ARCHIVE_SHA256="$sha" \
    "$ROOT_DIR/bin/mb-migrator" restore "$T/backup.zip" --provider="$provider" \
      --target-root="$fixture/target" --rollback-dir="$fixture/rollback" \
      --old-url=https://source.example.test --new-url=https://destination.example.test \
      --search-replace --db-import=yes --mu-plugins=skip --root-extras=skip \
      --cleanup=no --safety=enable --yes > "$T/category-$category.log" 2>&1; then
    echo "Category-root symlink unexpectedly accepted: $category" >&2; exit 1
  fi
  grep -q 'Archive file policy validation failed' "$T/category-$category.log"
  test ! -e "$fixture/policy.json"
  test ! -e "$fixture/rollback"
  test ! -e "$fixture/target/wp-content/mu-plugins/mb-migrator-safety.php"
  test -L "$fixture/target/wp-content/$category"
  [[ "$(cat "$fixture/managed/sample/plugin.php")" == provider-original ]]
  [[ "$(find "$fixture/managed" -type f | wc -l)" -eq 1 ]]
  if grep -Eq 'db (export|import)|search-replace' "$T/wp-calls"; then
    echo 'Database operation ran before layout rejection' >&2; exit 1
  fi
done
run_archive_relay() {
  "$ROOT_DIR/bin/mb-migrator" archive-relay "$T/backup.zip" --provider="$provider" \
    --destination=dest@test --target-root="$T/target" --archive-sha256="$sha" \
    --old-url=https://source.example.test --new-url=https://destination.example.test \
    --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" \
    --state-dir="$T/state"
}
mkdir -p "$T/platform-theme" "$T/target/wp-content/themes"
printf platform-theme > "$T/platform-theme/style.css"
ln -s "$T/platform-theme" "$T/target/wp-content/themes/managed"
run_archive_relay > "$T/restore.log"
grep -q 'db prefix' "$T/wp-calls"
if grep 'search-replace' "$T/wp-calls" | grep -vq -- '--skip-tables=wp_users,wp_usermeta'; then
  echo 'Archive URL replacement or verification included WordPress identity tables' >&2; exit 1
fi
if grep 'search-replace' "$T/wp-calls" | grep -vq -- '--skip-columns=guid,user_email,user_login,user_nicename'; then
  echo 'Archive URL replacement or verification included WordPress identity columns' >&2; exit 1
fi
test -L "$T/target/wp-content/themes/managed"
[[ "$(cat "$T/platform-theme/style.css")" == platform-theme ]]
[[ "$(cat "$T/target/wp-content/uploads/evidence.txt")" == archive-evidence ]]
test -f "$T/target/wp-content/plugins/sample/plugin.php"
test -f "$T/target/wp-content/themes/sample/style.css"
test ! -e "$T/target/wp-content/mu-plugins/wpengine-common/loader.php"
test ! -e "$T/target/wp-content/object-cache.php"
test ! -e "$T/target/wp-content/mu-plugins/wpe-update-source-selector.php"
test ! -e "$T/target/wp-content/mu-plugins/wpe-update-source-selector/classes/selector.php"
test ! -e "$T/target/wp-content/mu-plugins/kinsta-mu-plugins.php"
test ! -e "$T/target/wp-content/mu-plugins/kinsta-mu-plugins"
test -f "$T/target/wp-content/mu-plugins/mb-migrator-safety.php"
verify_output="$("$ROOT_DIR/bin/mb-migrator" archive-verify --destination=dest@test \
  --target-root="$T/target" --archive-sha256="$sha" \
  --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 \
  --expected-url=https://destination.example.test \
  --expected-safety=enabled \
  --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" --json)"
php -r 'json_decode($argv[1], true, 512, JSON_THROW_ON_ERROR);' "$verify_output"
grep -q '"verification_basis":"immutable_provider_archive"' <<< "$verify_output"
grep -q '"status":"verified"' <<< "$verify_output"
grep -q '"archive":true' <<< "$verify_output"
grep -q '"files":true' <<< "$verify_output"
grep -q '"rollback":true' <<< "$verify_output"
grep -q '"content":true' <<< "$verify_output"
grep -q '"normalization":true' <<< "$verify_output"
touch "$T/corrupt-content"
if "$ROOT_DIR/bin/mb-migrator" archive-verify --destination=dest@test \
  --target-root="$T/target" --archive-sha256="$sha" \
  --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 --expected-url=https://destination.example.test \
  --expected-safety=enabled --destination-identity="$T/destination-key" \
  --destination-known-hosts="$T/destination-known-hosts" --json > "$T/content-failure.json"; then
  echo 'Missing restored posts unexpectedly verified' >&2; exit 1
fi
grep -q '"content":false' "$T/content-failure.json"
rm "$T/corrupt-content"
# Verification must consume the original pre-copy record, never rebaseline.
relay_id="$(printf '%s' "$sha|dest@test|22|$T/target" | sha256sum | cut -c1-20)"
policy="$T/home/.local/state/mb-migrator/archive-relay/$relay_id/archive-file-policy.json"
assert_policy_failure() {
  if "$ROOT_DIR/bin/mb-migrator" archive-verify --destination=dest@test \
    --target-root="$T/target" --archive-sha256="$sha" \
    --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 \
    --expected-url=https://destination.example.test --expected-safety=enabled \
    --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" --json > "$T/policy-failure.json"; then
    echo 'Invalid preservation policy unexpectedly verified' >&2; exit 1
  fi
  grep -q '"files":false' "$T/policy-failure.json"
}
mv "$policy" "$policy.saved"
assert_policy_failure
test ! -e "$policy"
mv "$policy.saved" "$policy"
printf changed-platform-theme > "$T/platform-theme/style.css"
assert_policy_failure
printf platform-theme > "$T/platform-theme/style.css"
"$ROOT_DIR/bin/mb-migrator" safety disable --target-root="$T/target" --live-url=https://destination.example.test --yes > "$T/release.log"
released_output="$("$ROOT_DIR/bin/mb-migrator" archive-verify --destination=dest@test \
  --target-root="$T/target" --archive-sha256="$sha" \
  --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 \
  --expected-url=https://destination.example.test --expected-safety=disabled \
  --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" --json)"
grep -q '"status":"verified"' <<< "$released_output"
grep -q '"safety_state":"disabled"' <<< "$released_output"
printf corrupt > "$T/target/wp-content/uploads/evidence.txt"
if "$ROOT_DIR/bin/mb-migrator" archive-verify --destination=dest@test \
  --target-root="$T/target" --archive-sha256="$sha" \
  --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 \
  --expected-url=https://destination.example.test \
  --expected-safety=enabled \
  --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" --json > "$T/corrupt.json"; then
  echo 'Corrupt destination file unexpectedly verified' >&2; exit 1
fi
grep -q '"status":"failed"' "$T/corrupt.json"
grep -q '"files":false' "$T/corrupt.json"
# Exercise replacement through the real restore entry point, including a failed import.
for transport in archive relay; do
for outcome in success failure; do
  fixture="$T/replacement-$transport-$outcome"
  mkdir -p "$fixture/target/wp-content/plugins/previous" "$fixture/target/wp-content/uploads"
  printf '<?php\n' > "$fixture/target/wp-config.php"
  printf previous-plugin > "$fixture/target/wp-content/plugins/previous/plugin.php"
  printf previous-content > "$fixture/target/wp-content/uploads/before.txt"
  if [[ "$outcome" == failure ]]; then touch "$T/fail-import"; fi
  result=0
  import_environment=(env MB_MIGRATOR_ARCHIVE_POLICY="$fixture/policy.json" MB_MIGRATOR_ARCHIVE_SHA256="$sha")
  import_arguments=(restore "$T/backup.zip" --provider="$provider" --stage-dir="$fixture/stage")
  if [[ "$transport" == relay ]]; then
    mkdir -p "$fixture/package/htdocs" "$fixture/package/database-package"
    php -r 'require $argv[4]."/lib/provider-zip-layout.php";[$z,$view]=providerArchiveOpen($argv[1],$argv[3]);$z->extractTo($argv[2]);' "$T/backup.zip" "$fixture/package/htdocs" "$provider" "$ROOT_DIR"
    if [[ "$provider" == rocket || "$provider" == xcloud || "$provider" == gridpane ]]; then
      mv "$fixture/package/htdocs/database.sql" "$fixture/package/database-package/database.sql"
      mv "$fixture/package/htdocs/public/wp-content" "$fixture/package/htdocs/wp-content"
    elif [[ "$provider" == kinsta ]]; then
      mv "$fixture/package/htdocs/demo.sql" "$fixture/package/database-package/database.sql"
      mv "$fixture/package/htdocs/public/wp-content" "$fixture/package/htdocs/wp-content"
    else
      mv "$fixture/package/htdocs/wp-content/mysql.sql" "$fixture/package/database-package/database.sql"
    fi
    printf 'format=mb-wordpress-package-v1\nsource_url=https://source.example.test\n' > "$fixture/package/mb-wordpress-package-manifest"
    import_environment=(env -u MB_MIGRATOR_ARCHIVE_POLICY -u MB_MIGRATOR_ARCHIVE_SHA256 MB_MIGRATOR_RELAY_REPLACEMENT=protected-v1)
    import_arguments=(import-staged "$fixture/package")
  fi
  "${import_environment[@]}" "$ROOT_DIR/bin/mb-migrator" "${import_arguments[@]}" \
      --target-root="$fixture/target" --rollback-dir="$fixture/rollback" \
      --old-url=https://source.example.test --new-url=https://destination.example.test \
      --search-replace --db-import=yes --mu-plugins=skip --root-extras=skip \
      --cleanup=no --safety=enable --replace-existing --yes > "$T/replacement-$outcome.log" 2>&1 || result=$?
  if [[ "$outcome" == success ]]; then
    test "$result" -eq 0
    test ! -e "$fixture/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
  else
    test "$result" -ne 0
    test -f "$fixture/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
  fi
  test -f "$fixture/rollback/snapshot-ready"
  test ! -e "$fixture/target/wp-content/plugins/previous/plugin.php"
  rm -f "$T/fail-import"
  if "$ROOT_DIR/bin/mb-migrator" rollback --target-root="$fixture/target" \
    --rollback-dir="$fixture/rollback" --files-only --yes > "$T/replacement-files-only.log" 2>&1; then
    echo 'Partial replacement recovery was accepted' >&2; exit 1
  fi
  test ! -e "$fixture/rollback/restored"
  recovery_id="$(printf '%s' "$sha|dest@test|22|$fixture/target" | sha256sum | cut -c1-20)"
  cache_namespace=archive-relay
  [[ "$transport" != relay ]] || cache_namespace=relay
  recovery_remote="$T/home/.local/state/mb-migrator/$cache_namespace/$recovery_id"
  mkdir -p "$recovery_remote/runner" "$recovery_remote/archive"
  cp -R "$ROOT_DIR/bin" "$ROOT_DIR/lib" "$ROOT_DIR/providers" "$ROOT_DIR/VERSION" "$recovery_remote/runner/"
  cp "$T/backup.zip" "$recovery_remote/archive/backup.zip"
  mv "$fixture/rollback" "$recovery_remote/rollback-test"
  printf '%s\n' "$recovery_remote/rollback-test" > "$recovery_remote/current-rollback"
  printf "%s\n" 019a4dc8-d9ff-73f2-8e98-2e6905994c10 > "$recovery_remote/current-run-id"
  recovery_command=(archive-recover --archive-sha256="$sha")
  if [[ "$transport" == relay ]]; then
    recovery_command=(relay-recover --relay-id="$recovery_id")
    if "$ROOT_DIR/bin/mb-migrator" "${recovery_command[@]}" --destination=dest@test --target-root="$fixture/target" --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c11 --expected-url=https://destination.example.test > "$T/wrong-run.log" 2>&1; then
      echo "Wrong recovery run was accepted" >&2; exit 1
    fi
    test ! -e "$recovery_remote/rollback-test/restored"
  fi
  for attempt in first retry; do
    if [[ "$attempt" == retry ]]; then
      cp "$ROOT_DIR/lib/replacement-hold.php" "$fixture/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
    fi
    "$ROOT_DIR/bin/mb-migrator" "${recovery_command[@]}" --destination=dest@test \
      --target-root="$fixture/target" \
      --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 --expected-url=https://destination.example.test \
      --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" \
      --json > "$T/recovery-$outcome-$attempt.json"
    grep -q '"status":"rolled_back"' "$T/recovery-$outcome-$attempt.json"
    resets="$(grep -c 'db reset' "$T/wp-calls")"
    if [[ "$attempt" == first ]]; then resets_before_retry="$resets"; else [[ "$resets" == "$resets_before_retry" ]]; fi
  done
  test "$(cat "$fixture/target/wp-content/uploads/before.txt")" = previous-content
  test "$(cat "$fixture/target/wp-content/plugins/previous/plugin.php")" = previous-plugin
  test ! -e "$fixture/target/wp-content/plugins/sample"
  test ! -e "$fixture/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
done
done
# A first import must retain its complete baseline and never claim completion on
# a failed DB import. Recovery must refuse to race the original importer.
fixture="$T/first-import"
mkdir -p "$fixture/target/wp-content/plugins/previous"
printf '<?php\n' > "$fixture/target/wp-config.php"
printf previous-plugin > "$fixture/target/wp-content/plugins/previous/plugin.php"
touch "$T/fail-import"
if "$ROOT_DIR/bin/mb-migrator" archive-relay "$T/backup.zip" --provider="$provider" \
  --destination=dest@test --target-root="$fixture/target" --archive-sha256="$sha" \
  --old-url=https://source.example.test --new-url=https://destination.example.test \
  --state-dir="$fixture/state" > "$T/first-import.log" 2>&1; then exit 1; fi
rm "$T/fail-import"
first_id="$(printf '%s' "$sha|dest@test|22|$fixture/target" | sha256sum | cut -c1-20)"
first_remote="$T/home/.local/state/mb-migrator/archive-relay/$first_id"
test ! -e "$first_remote/current-rollback"
saved="$(cat "$first_remote/pending-rollback")"
test -f "$saved/snapshot-ready"
recover_first() {
  "$ROOT_DIR/bin/mb-migrator" archive-recover --destination=dest@test --target-root="$fixture/target" \
    --archive-sha256="$sha" --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 --expected-url=https://destination.example.test --json
}
(
  exec 8>>"$first_remote/restore.lock"
  flock -n 8
  if recover_first > "$T/busy.json" 2>/dev/null; then exit 1; fi
  test ! -e "$saved/restored"
)
recover_first > "$T/first-recovery.json"
grep -q '"status":"rolled_back"' "$T/first-recovery.json"
test "$(cat "$fixture/target/wp-content/plugins/previous/plugin.php")" = previous-plugin
test ! -e "$fixture/target/wp-content/plugins/sample"
# Missing snapshot evidence after mutation must never be called unchanged.
rm "$saved/snapshot-ready"
if recover_first > "$T/corrupt-snapshot.json" 2>/dev/null; then exit 1; fi
# An actual snapshot export failure occurs before any copy or DB import.
fixture="$T/first-snapshot-failure"
mkdir -p "$fixture/target/wp-content/plugins/previous"
printf '<?php\n' > "$fixture/target/wp-config.php"
printf untouched > "$fixture/target/wp-content/plugins/previous/plugin.php"
touch "$T/fail-snapshot"
if "$ROOT_DIR/bin/mb-migrator" archive-relay "$T/backup.zip" --provider="$provider" \
  --destination=dest@test --target-root="$fixture/target" --archive-sha256="$sha" \
  --old-url=https://source.example.test --new-url=https://destination.example.test \
  --state-dir="$fixture/state" > "$T/first-snapshot.log" 2>&1; then exit 1; fi
rm "$T/fail-snapshot"
first_id="$(printf '%s' "$sha|dest@test|22|$fixture/target" | sha256sum | cut -c1-20)"
first_remote="$T/home/.local/state/mb-migrator/archive-relay/$first_id"
saved="$(cat "$first_remote/pending-rollback")"
test ! -e "$saved/snapshot-ready"
test ! -e "$saved/restore-started"
test "$(cat "$fixture/target/wp-content/plugins/previous/plugin.php")" = untouched
recover_first > "$T/unchanged.json"
grep -q '"status":"destination_unchanged"' "$T/unchanged.json"
grep -q '"snapshot":false' "$T/unchanged.json"
test ! -e "$fixture/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
# Legacy evidence cannot infer unchanged from the absence of a snapshot.
rm "$first_remote/snapshot-protocol-v1"
if recover_first > "$T/legacy.json" 2>/dev/null; then exit 1; fi
printf 'archive and SSH relay recovery smoke test passed\n'
