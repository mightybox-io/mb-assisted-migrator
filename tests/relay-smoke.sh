#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mb-relay-test.XXXXXX")"
# shellcheck disable=SC2154 # status is assigned inside this EXIT trap.
trap 'status=$?; if [[ "$status" -ne 0 ]]; then cat "$T/"*.log >&2; fi; rm -rf "$T"' EXIT
export RELAY_TEST_ROOT="$T"
profile="${RELAY_TEST_PROFILE:-wp-engine-v1}"
known_dir=wpengine-common
known_rule=wpengine.mu.wpengine-common-v1
unknown_count=1
if [[ "$profile" == kinsta-v1 || "$profile" == rocket-net-v1 || "$profile" == xcloud-v1 ]]; then
  known_dir=kinsta-mu-plugins
  known_rule=kinsta.mu.platform-v1
  unknown_count=0
fi
if [[ "$profile" == rocket-net-v1 || "$profile" == xcloud-v1 ]]; then
  known_dir=cdn-cache-management
  known_rule=rocket.mu.platform-v1
  unknown_count=0
fi
if [[ "$profile" == xcloud-v1 ]]; then known_dir=xcloud-auto-login; known_rule=xcloud.mu.auto-login-v1; unknown_count=0; fi
mkdir -p "$T/source/wp-content/uploads" "$T/source/wp-content/mu-plugins/$known_dir" "$T/target/wp-content" "$T/bin" "$T/home"
printf 'test-key\n' > "$T/source-key"
printf 'test-key\n' > "$T/destination-key"
printf 'source host key\n' > "$T/source-known-hosts"
printf 'destination host key\n' > "$T/destination-known-hosts"
printf '<?php\n' > "$T/source/wp-config.php"
printf '<?php\n' > "$T/target/wp-config.php"
printf first > "$T/source/wp-content/uploads/test.txt"
mkdir -p "$T/source/wp-content/uploads/xspeed"
printf runtime-log > "$T/source/wp-content/uploads/xspeed/hits.log"
printf real-upload > "$T/source/wp-content/uploads/xspeed/image.png"
if [[ "$profile" == xcloud-v1 ]]; then
  rmdir "$T/source/wp-content/mu-plugins/$known_dir"
  printf managed > "$T/source/wp-content/mu-plugins/$known_dir.php"
else
  printf managed > "$T/source/wp-content/mu-plugins/$known_dir/loader.php"
fi
printf custom > "$T/source/wp-content/mu-plugins/customer-mu.php"
if [[ "$profile" == wp-engine-v1 ]]; then
  printf managed > "$T/source/wp-content/mu-plugins/wpe-wp-sign-on-plugin.php"
  mkdir "$T/source/wp-content/mu-plugins/wpe-wp-sign-on-plugin"
  printf managed > "$T/source/wp-content/mu-plugins/wpe-wp-sign-on-plugin/loader.php"
  printf managed > "$T/source/wp-content/mu-plugins/wpe-cache-plugin.php"
  mkdir "$T/source/wp-content/mu-plugins/wpe-cache-plugin"
  printf managed > "$T/source/wp-content/mu-plugins/wpe-cache-plugin/loader.php"
  printf managed > "$T/source/wp-content/mu-plugins/wpe-update-source-selector.php"
  mkdir "$T/source/wp-content/mu-plugins/wpe-update-source-selector"
  printf managed > "$T/source/wp-content/mu-plugins/wpe-update-source-selector/loader.php"
  printf managed > "$T/source/wp-content/mu-plugins/wpengine-security-auditor.php"
fi
ln -s test.txt "$T/source/wp-content/uploads/alias.txt"
cat > "$T/bin/wp" <<'WP'
#!/usr/bin/env bash
set -eu
case "$*" in
  *'option get home --quiet'*|*'option get siteurl --quiet'*) exit 64 ;;
  *'core is-installed --network'*) exit 1 ;;
  *'core is-installed'*) exit 0 ;;
  *mb-content*) printf '\nmb-content 2 %064d\n' 0 ;;
  *'db query SELECT COALESCE'*) echo "${RELAY_DATABASE_BYTES:-4096}" ;;
  *'eval '*) [[ "${RELAY_NO_PAGE:-0}" == 1 ]] || printf '%s' "${RELAY_PAGE_URL:-https://source.example.test/?page_id=1}" ;;
  *'post list '*--format=count*) [[ "${RELAY_TARGET_MODIFIED:-0}" == 1 ]] && echo 4 || echo 2 ;;
  *'post list '*--format=json*) printf '[{"ID":1,"post_type":"page","post_status":"publish","post_name":"evidence","post_title":"Evidence","post_content":"Marker","post_excerpt":"","post_parent":0,"menu_order":0}]\n' ;;
  *'user list --role=administrator --format=count'*) echo 1 ;;
  *'user list --format=count'*) echo 1 ;;
  *'plugin list --status=active --field=name'*)
    echo sample-plugin
    [[ "${RELAY_TEST_HOST:-}" != source@test ]] || echo object-cache-pro ;;
  *'theme list --status=active --field=name'*) echo sample-theme ;;
  *'db prefix'*|*'config get table_prefix'*)
    if [[ "${RELAY_TEST_HOST:-}" == source@test ]]; then printf '%s\n' "${RELAY_SOURCE_PREFIX:-wp_}"; else echo wp_; fi ;;
  *'search-replace '*--format=count*)
    if [[ "${RELAY_CONTENT_URLS:-0}" == 1 ]]; then echo 1; elif [[ "${RELAY_IDENTITY_URLS:-0}" == 1 && "$*" != *'--skip-tables=wp_users,wp_usermeta'* ]]; then echo 2; else echo 0; fi ;;
  *'db query SELECT 1'*) echo 1 ;;
  *'db reset '*)
    if [[ "${RELAY_HOLD_RECOVERY:-0}" == 1 ]]; then
      : > "$RELAY_TEST_ROOT/recovering"
      for ((i = 0; i < 600; i++)); do [[ ! -e "$RELAY_TEST_ROOT/finish-recovery" ]] || break; sleep 0.1; done
    fi
    : > "$RELAY_TEST_ROOT/database" ;;
  *'db import '*)
    while [[ "$1" != import ]]; do shift; done
    printf 'half imported\n' > "$RELAY_TEST_ROOT/database"
    if [[ "${RELAY_CUT:-}" == killed ]]; then
      kill -KILL -- "-$(ps -o pgid= "$$" | tr -d ' ')"
    elif [[ "${RELAY_CUT:-}" == running ]]; then
      : > "$RELAY_TEST_ROOT/importing"
      for ((i = 0; i < 600; i++)); do [[ ! -e "$RELAY_TEST_ROOT/finish-import" ]] || break; sleep 0.1; done
    fi
    [[ "${RELAY_CUT:-}" != failed ]] || exit 1
    cp "$2" "$RELAY_TEST_ROOT/database" ;;
  *'search-replace '*' --recurse-objects'*'--format=count'*) if [[ "${RELAY_CONTENT_URLS:-0}" == 1 ]]; then echo 1; elif [[ "${RELAY_IDENTITY_URLS:-0}" == 1 && "$*" != *'--skip-tables=wp_users,wp_usermeta'* ]]; then echo 2; else echo 0; fi ;;
  *'search-replace '*) exit 0 ;;
  *'cache flush'*)
    : > "$RELAY_TEST_ROOT/cache-flushed"
    [[ ! -e "$RELAY_TEST_ROOT/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php" ]] || : > "$RELAY_TEST_ROOT/flushed-while-held" ;;
  *'db export '*)
    [[ "${RELAY_FAIL_DATABASE:-0}" != 1 ]] || exit 77
    while [[ "$1" != export ]]; do shift; done
    if [[ "${RELAY_TEST_HOST:-}" == dest@test ]]; then
      if [[ "$2" == - ]]; then cat "$RELAY_TEST_ROOT/database"; else cp "$RELAY_TEST_ROOT/database" "$2"; fi
      exit 0
    fi
    : > "$2"
    for table in commentmeta comments links options postmeta posts term_relationships term_taxonomy termmeta terms usermeta users; do
      printf 'CREATE TABLE `%s%s` (`id` int);\n' "${RELAY_SOURCE_PREFIX:-wp_}" "$table" >> "$2"
    done ;;
  *'option get permalink_structure'*)
    if [[ "${RELAY_TEST_HOST:-}" == dest@test && "${RELAY_PERMALINK_MISMATCH:-0}" == 1 ]]; then echo '/different/%postname%/';
    else printf '%s' "${RELAY_PERMALINK_STRUCTURE:-}"; fi ;;
  *'option get siteurl'*|*'option get home'*) echo https://source.example.test ;;
  *) exit 1 ;;
esac
WP
# These stand-ins execute the real collectors and importer on local fixtures.
# They also prove that SSH is initiated only by the intermediary.
cat > "$T/bin/ssh" <<'SSH'
#!/usr/bin/env bash
set -eu
while [[ "${1:-}" == -* ]]; do shift 2; done
host="$1"; shift
case "$host" in source@test|dest@test) ;; *) exit 91 ;; esac
[[ -z "${RELAY_TEST_INSIDE_SSH:-}" ]] || exit 92
export RELAY_TEST_INSIDE_SSH=1
export RELAY_TEST_HOST="$host"
export HOME="$RELAY_TEST_ROOT/home"
# The SSH client's own failures stay on local stderr.
case "${RELAY_SOURCE_FAILURE:-}" in
  auth) [[ "$host" != source@test ]] || { printf 'Permission denied (publickey). diagnostic-secret\n' >&2; exit 255; } ;;
  transport) [[ "$host" != source@test ]] || { printf 'kex_exchange_identification: Connection closed by remote host diagnostic-secret\n' >&2; exit 255; } ;;
esac
source "$GATEWAY_LIB"
gateway "$*"
stdin_transport=no
if [[ "$*" == "bash -s" ]]; then stdin_transport=yes; set -- "$(cat)"; fi
if [[ "$host" == source@test ]]; then
  case "${RELAY_SOURCE_FAILURE:-}" in
    inline_cutoff) printf 'mb-answer:\n'; exit 0 ;;
    stdin_cutoff) if [[ "$stdin_transport" == yes || "$*" == *'bash -s --'* ]]; then printf 'mb-answer:\n'; exit 0; fi ;;
    bootstrap_cutoff) if [[ "$*" == *'-- preflight '* ]]; then printf 'mb-answer:\n'; exit 0; fi ;;
  esac
fi
if [[ "$host" == source@test && -n "${RELAY_SOURCE_FAILURE:-}" && "${RELAY_SOURCE_FAILURE:-}" != stdin_cutoff && "${RELAY_SOURCE_FAILURE:-}" != bootstrap_cutoff ]]; then
  case "$RELAY_SOURCE_FAILURE" in
    root) printf '[source-collector:error] wp-content not found: diagnostic-secret\n' >&2 ;;
    multisite) printf '[source-collector:error] WordPress Multisite is not supported diagnostic-secret\n' >&2 ;;
    database) printf '[source-collector:error] no usable WP-CLI or native database export path was found diagnostic-secret\n' >&2 ;;
    tools) printf '[source-collector:error] tar is unavailable diagnostic-secret\n' >&2 ;;
    size) printf '[source-collector:error] source file size could not be measured diagnostic-secret\n' >&2 ;;
    shell) printf 'bash: command not found diagnostic-secret\n' >&2 ;;
    mangled) printf 'The remote answer was mixed with unmarked gateway output diagnostic-secret\n' >&2 ;;
    incomplete) printf 'The remote command ended without its answer diagnostic-secret\n' >&2 ;;
    absent) printf 'The remote command returned no framed answer diagnostic-secret\n' >&2 ;;
    truncated) printf 'probe_phase=file_size\nThe remote answer ended before its status diagnostic-secret\n' >&2 ;;
    unknown) printf '[source-collector:error] diagnostic-secret unknown failure\n' >&2 ;;
    *) exit 93 ;;
  esac
  exit 94
fi
# OpenSSH joins remote arguments into one shell command; never exec argv here.
# Strip the login shell solely to keep the fixture PATH in this isolated test.
if [[ "$*" == 'bash -lc '* ]]; then
  [[ "${RELAY_FAIL_RESTORE:-0}" != 1 ]] || exit 78
  eval "set -- $*"
  case "${RELAY_CUT:-}" in
    # The destination kills the whole session with the importer in it.
    killed) setsid --wait bash -c "$3"; exit 255 ;;
    # The connection drops; the importer carries on without its caller.
    running)
      setsid bash -c "$3" > /dev/null 2>&1 < /dev/null &
      printf '%s' "$!" > "$RELAY_TEST_ROOT/session"
      for ((i = 0; i < 600; i++)); do [[ ! -e "$RELAY_TEST_ROOT/importing" ]] || break; sleep 0.1; done
      exit 255 ;;
    finished) bash -c "$3" > /dev/null 2>&1; exit 255 ;;
  esac
  exec bash -c "$3"
fi
if [[ -n "${RELAY_CUT_ANSWER:-}" && "$*" == *"$RELAY_CUT_ANSWER"* ]]; then
  # The connection closes before the last line of the answer arrives.
  bash -c "$*" | sed '$d'
  exit
fi
exec bash -c "$*"
SSH
REAL_RSYNC="$(command -v rsync)"
cat > "$T/bin/rsync" <<'RSYNC'
#!/usr/bin/env bash
set -eu
args=()
destination_upload=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -e) shift 2; continue ;;
    source@test:*) args+=("${1#*:}") ;;
    dest@test:*) destination_upload=1; args+=("${1#*:}") ;;
    *) args+=("$1") ;;
  esac
  shift
done
if [[ "$destination_upload" -eq 1 && -n "${RELAY_FAIL_TRANSFER_ONCE:-}" && ! -e "$RELAY_FAIL_TRANSFER_ONCE" ]]; then
  : > "$RELAY_FAIL_TRANSFER_ONCE"
  exit 76
fi
exec "$RELAY_REAL_RSYNC" "${args[@]}"
RSYNC
cat > "$T/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -eu
if [[ "$*" == *'page_id='* ]]; then printf '%s' "${RELAY_PAGE_STATUS:-200}"; else printf '200'; fi
CURL
chmod +x "$T/bin/"*
export RELAY_REAL_RSYNC="$REAL_RSYNC"
export GATEWAY_LIB="$ROOT_DIR/tests/fixtures/gateway.sh"
export GATEWAY_WARNING='df: Warning: cannot read table of mounted file systems'
export GATEWAY_HOST_ENV="$T/host-env.sh"
cat > "$GATEWAY_HOST_ENV" <<'HOSTENV'
[[ $- != *s* ]] || printf '%s\n' "$GATEWAY_WARNING" >&2
# A source that reports more than it holds, or lacks PHP.
if [[ "${RELAY_TEST_HOST:-}" == source@test ]]; then
  [[ -z "${RELAY_SOURCE_FILES:-}" ]] || wc() { printf '%s\n' "$RELAY_SOURCE_FILES"; }
  [[ -z "${RELAY_SOURCE_KB:-}" ]] || du() { printf '%s\t%s\n' "$RELAY_SOURCE_KB" "${2:-.}"; }
  [[ "${RELAY_NO_PHP:-0}" != 1 ]] || command() { [[ "${2:-}" != php ]] && builtin command "$@"; }
fi
# A nearly full destination.
[[ -z "${RELAY_FREE_KB:-}" ]] || df() { printf 'Filesystem 1024-blocks Used Available\nfake 1 1 %s\n' "$RELAY_FREE_KB"; }
# A destination without flock.
[[ "${RELAY_NO_FLOCK:-0}" != 1 || "${RELAY_TEST_HOST:-}" != dest@test ]] || command() { [[ "${2:-}" != flock ]] && builtin command "$@"; }
HOSTENV
export PATH="$T/bin:$PATH"
if grep -Fq '< <(' "$ROOT_DIR/lib/remote-verification.sh"; then
  echo 'Remote verification must not require /dev/fd process substitution' >&2; exit 1
fi
version_output="$("$ROOT_DIR/bin/mb-migrator" --version)"
[[ "$version_output" == "mb-migrator $(<"$ROOT_DIR/VERSION")" ]]
if [[ "$profile" == kinsta-v1 || "$profile" == rocket-net-v1 || "$profile" == xcloud-v1 ]]; then
  if "$ROOT_DIR/bin/mb-migrator" relay-doctor source@test \
    --destination=dest@test --source-root="$T/source" --target-root="$T/target" \
    --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
    --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
    --normalization-profile="$profile" --json > "$T/unknown.json"; then
    echo 'Unreviewed provider MU plugin unexpectedly passed' >&2; exit 1
  fi
  grep -q 'migration.source_normalization_review_required' "$T/unknown.json"
  test -f "$T/source/wp-content/mu-plugins/customer-mu.php"
  rm "$T/source/wp-content/mu-plugins/customer-mu.php"
fi
doctor_output="$("$ROOT_DIR/bin/mb-migrator" relay-doctor source@test \
  --destination=dest@test --source-root="$T/source" --target-root="$T/target" \
  --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
  --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
  --normalization-profile="$profile" \
  --json)"
grep -q '"status":"ready"' <<< "$doctor_output"
grep -q '"schema_version":1' <<< "$doctor_output"
php -r '$d=json_decode(stream_get_contents(STDIN),true,512,JSON_THROW_ON_ERROR); if ($d["source"]["table_prefix"] !== $argv[1] || $d["destination"]["table_prefix"] !== "wp_") exit(1);' "${RELAY_SOURCE_PREFIX:-wp_}" <<< "$doctor_output"
grep -q '"permalink_mode":"plain"' <<< "$doctor_output"
grep -q '"content_state":"clean"' <<< "$doctor_output"
grep -q "\"profile_id\":\"$profile\"" <<< "$doctor_output"
php -r '$v=json_decode($argv[1],true,512,JSON_THROW_ON_ERROR); if (!in_array($argv[2],$v["normalization"]["rule_ids"],true) || count($v["normalization"]["rule_ids"]) !== ($argv[3] === "wp-engine-v1" ? 8 : 1)) exit(1);' "$doctor_output" "$known_rule" "$profile"
grep -q "\"unknown_components_count\":$unknown_count" <<< "$doctor_output"
php -r '$v=json_decode($argv[1],true,512,JSON_THROW_ON_ERROR); $expected=(int)$argv[2] ? ["mu-plugins/customer-mu.php"] : []; if ($v["normalization"]["unknown_component_paths"] !== $expected) exit(1);' "$doctor_output" "$unknown_count"
test ! -e "$T/state"
assert_source_failure() {
  local failure="$1" expected_code="$2" output
  if output="$(RELAY_SOURCE_FAILURE="$failure" "$ROOT_DIR/bin/mb-migrator" relay-doctor source@test \
    --destination=dest@test --source-root="$T/source" --target-root="$T/target" \
    --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
    --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
    --normalization-profile="$profile" --json)"; then
    echo "Source failure $failure unexpectedly passed preflight" >&2; exit 1
  fi
  grep -q "\"reason_code\":\"$expected_code\"" <<< "$output"
  [[ "$failure" != truncated ]] || grep -q "scanning site file size" <<< "$output"
  if grep -q 'diagnostic-secret' <<< "$output"; then
    echo "Source failure $failure leaked raw diagnostic output" >&2; exit 1
  fi
}
assert_source_failure auth migration.source_ssh_unavailable
assert_source_failure transport migration.source_ssh_unavailable
assert_source_failure root migration.source_wordpress_root_invalid
assert_source_failure multisite migration.source_multisite_unsupported
assert_source_failure database migration.source_database_export_unavailable
assert_source_failure tools migration.source_tools_unavailable
assert_source_failure size migration.source_size_unavailable
assert_source_failure shell migration.source_shell_unavailable
assert_source_failure mangled migration.source_answer_mangled
assert_source_failure incomplete migration.source_answer_incomplete
assert_source_failure absent migration.source_answer_absent
assert_source_failure truncated migration.source_answer_truncated
assert_source_failure inline_cutoff migration.source_inline_probe_failed
assert_source_failure stdin_cutoff migration.source_stdin_probe_failed
assert_source_failure bootstrap_cutoff migration.source_bootstrap_cutoff
assert_source_failure unknown migration.source_remote_command_failed
if RELAY_TARGET_MODIFIED=1 "$ROOT_DIR/bin/mb-migrator" relay-doctor source@test \
  --destination=dest@test --source-root="$T/source" --target-root="$T/target" \
  --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
  --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
  --normalization-profile="$profile" \
  --json > "$T/modified-doctor.log"; then
  echo 'Modified destination unexpectedly passed preflight' >&2; exit 1
fi
grep -q 'migration.destination_not_fresh' "$T/modified-doctor.log"
RELAY_TARGET_MODIFIED=1 "$ROOT_DIR/bin/mb-migrator" relay-doctor source@test \
  --destination=dest@test --source-root="$T/source" --target-root="$T/target" \
  --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
  --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
  --normalization-profile="$profile" --replace-existing --json > "$T/replacement-doctor.log"
run_relay() {
  "$ROOT_DIR/bin/mb-migrator" relay source@test --destination=dest@test --source-root="$T/source" \
    --target-root="$T/target" --state-dir="$T/state" \
    --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
    --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
    --normalization-profile="$profile" \
    --db-import=no --mu-plugins=skip --root-extras=skip --yes "$@"
}
if [[ "$profile" == kinsta-v1 || "$profile" == rocket-net-v1 || "$profile" == xcloud-v1 ]]; then
  printf custom > "$T/source/wp-content/mu-plugins/new-custom.php"
  if run_relay > "$T/changed-mu.log" 2>&1; then
    echo 'New unreviewed provider MU plugin unexpectedly copied' >&2; exit 1
  fi
  test ! -e "$T/target/wp-content/uploads/test.txt"
  test -f "$T/source/wp-content/mu-plugins/new-custom.php"
  rm "$T/source/wp-content/mu-plugins/new-custom.php"
fi
# A worker that cannot hold the staged copy stops before the destination changes.
cat > "$T/bin/df" <<'DF'
#!/usr/bin/env bash
[[ -z "${RELAY_WORKER_FREE_KB:-}" ]] || { printf 'Filesystem 1024-blocks Used Available\nfake 1 1 %s\n' "$RELAY_WORKER_FREE_KB"; exit; }
exec "$(command -p -v df)" "$@"
DF
chmod +x "$T/bin/df"
if RELAY_WORKER_FREE_KB=1000 run_relay > "$T/full-worker.log" 2>&1; then
  echo 'A full worker unexpectedly copied' >&2; exit 1
fi
grep -q 'does not have enough free disk space' "$T/full-worker.log"
test ! -e "$T/target/wp-content/uploads/test.txt"
run_relay > "$T/first.log" 2> "$T/first-errors.log"
if grep -q 'df: Warning' "$T/state"/*/package/database-package/site.sql; then
  echo 'A source warning reached the database export' >&2; exit 1
fi
gzip -t "$T/state"/*/root.tar.gz
[[ "$(cat "$T/target/wp-content/uploads/test.txt")" == first ]]
test ! -e "$T/state"/*/package/htdocs/wp-content/mu-plugins/$known_dir
grep -q "^profile_id=$profile$" "$T/state"/*/package/mb-migrator-normalization-v1
grep -q "^rule=$known_rule|excluded$" "$T/state"/*/package/mb-migrator-normalization-v1
grep -q "^unknown_components_count=$unknown_count$" "$T/state"/*/package/mb-migrator-normalization-v1
verify_relay() {
  "$ROOT_DIR/bin/mb-migrator" relay-verify source@test --destination=dest@test --source-root="$T/source" \
    --target-root="$T/target" --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 \
    --expected-url=https://source.example.test --expected-safety=disabled \
    --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
    --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
    --normalization-profile="$profile" \
    --json
}
RELAY_IDENTITY_URLS=1 bash "$ROOT_DIR/lib/remote-verification.sh" destination "$T/target" https://destination.example.test disabled "" https://source.example.test "" yes > "$T/scoped-urls.log"
grep -q '^old_url_matches=0$' "$T/scoped-urls.log"
# A root-only SSH shell must run source WordPress checks as the site owner.
# Broken optional WP-CLI packages on the source must not block verification.
mkdir -p "$T/root-bin"
cat > "$T/root-bin/id" <<'ID'
#!/usr/bin/env bash
[[ "$*" == -u ]] && echo 0
ID
cat > "$T/root-bin/stat" <<'STAT'
#!/usr/bin/env bash
[[ "$1" == -c && "$2" == %U ]] || exit 1
echo "${RELAY_SITE_OWNER:-siteowner}"
STAT
cat > "$T/root-bin/runuser" <<'RUNUSER'
#!/usr/bin/env bash
[[ "$1" == -u && "$2" == siteowner && "$3" == -- ]] || exit 1
printf 'invoked\n' >> "$RELAY_RUNUSER_LOG"
shift 3
exec "$@"
RUNUSER
cat > "$T/root-bin/wp" <<'WP_ROOT'
#!/usr/bin/env bash
[[ "${WP_CLI_PACKAGES_DIR:-}" == /nonexistent ]] || exit 1
exec "$RELAY_TEST_ROOT/bin/wp" "$@"
WP_ROOT
chmod +x "$T/root-bin/"*
RELAY_RUNUSER_LOG="$T/runuser.log" PATH="$T/root-bin:$T/bin:$PATH" \
  bash "$ROOT_DIR/lib/remote-verification.sh" source "$T/source" > "$T/root-source.log"
grep -q '^wordpress=installed$' "$T/root-source.log"
test -s "$T/runuser.log"
root_invocations="$(wc -l < "$T/runuser.log")"
if RELAY_SITE_OWNER=root RELAY_RUNUSER_LOG="$T/runuser.log" PATH="$T/root-bin:$T/bin:$PATH" \
  bash "$ROOT_DIR/lib/remote-verification.sh" source "$T/source" > "$T/bad-owner.log" 2>&1; then
  echo 'Root-owned source unexpectedly accepted' >&2; exit 1
fi
test "$(wc -l < "$T/runuser.log")" -eq "$root_invocations"
RELAY_IDENTITY_URLS=1 bash "$ROOT_DIR/lib/remote-verification.sh" destination "$T/target" https://destination.example.test disabled "" https://source.example.test "" no > "$T/legacy-urls.log"
grep -q '^old_url_matches=2$' "$T/legacy-urls.log"
RELAY_CONTENT_URLS=1 bash "$ROOT_DIR/lib/remote-verification.sh" destination "$T/target" https://destination.example.test disabled "" https://source.example.test "" yes > "$T/content-urls.log"
grep -q '^old_url_matches=1$' "$T/content-urls.log"
test ! -e "$T/target/wp-content/uploads/xspeed/hits.log"
[[ "$(cat "$T/target/wp-content/uploads/xspeed/image.png")" == real-upload ]]
printf changed-log > "$T/target/wp-content/uploads/xspeed/hits.log"
verify_relay > "$T/verified.json"
php -r 'json_decode(file_get_contents($argv[1]), true, 512, JSON_THROW_ON_ERROR);' "$T/verified.json"
grep -q '"status":"verified"' "$T/verified.json"
grep -q '"run_id":"019a4dc8-d9ff-73f2-8e98-2e6905994c10"' "$T/verified.json"
grep -q '"media":true' "$T/verified.json"
printf tampered > "$T/target/wp-content/uploads/xspeed/image.png"
if verify_relay > "$T/tampered-xspeed-image.json"; then
  echo 'Changed upload beside the generated log unexpectedly passed' >&2; exit 1
fi
grep -q '"media":false' "$T/tampered-xspeed-image.json"
rm "$T/target/wp-content/uploads/xspeed/image.png"
if verify_relay > "$T/missing-xspeed-image.json"; then
  echo 'Missing upload beside the generated log unexpectedly passed' >&2; exit 1
fi
grep -q '"media":false' "$T/missing-xspeed-image.json"
printf real-upload > "$T/target/wp-content/uploads/xspeed/image.png"
grep -q '"rollback":true' "$T/verified.json"
grep -q '"public_https":true' "$T/verified.json"
grep -q "\"profile_id\":\"$profile\"" "$T/verified.json"
grep -Fq "\"rule_id\":\"$known_rule\",\"outcome\":\"excluded\"" "$T/verified.json"
grep -q "\"unknown_components_count\":$unknown_count" "$T/verified.json"
grep -q '"permalink_mode":"plain"' "$T/verified.json"
grep -q '"page_link_state":"working"' "$T/verified.json"
if [[ "$profile" == kinsta-v1 || "$profile" == rocket-net-v1 || "$profile" == xcloud-v1 ]]; then
  mkdir -p "$T/target/wp-content/mu-plugins"
  printf leftover > "$T/target/wp-content/mu-plugins/$known_dir.php"
  if verify_relay > "$T/leftover-platform.json" 2> "$T/leftover-platform.log"; then
    echo 'Leftover provider platform plugin unexpectedly verified' >&2; exit 1
  fi
  rm "$T/target/wp-content/mu-plugins/$known_dir.php"
fi
RELAY_NO_PAGE=1 verify_relay > "$T/no-page.json"
grep -q '"page_links":null' "$T/no-page.json"
if RELAY_PAGE_URL=https://other.example.test/page verify_relay > "$T/foreign-page.json"; then
  echo 'Foreign page URL unexpectedly verified' >&2; exit 1
fi
grep -q '"page_links":false' "$T/foreign-page.json"
if RELAY_PAGE_STATUS=404 verify_relay > "$T/broken-page.json"; then
  echo 'Broken canonical page unexpectedly verified' >&2; exit 1
fi
grep -q '"page_link_state":"failed"' "$T/broken-page.json"
grep -q '"page_link_http_status":404' "$T/broken-page.json"


RELAY_PERMALINK_STRUCTURE='/%postname%/' verify_relay > "$T/pretty.json"
grep -q '"permalink_mode":"pretty"' "$T/pretty.json"
if RELAY_PERMALINK_STRUCTURE='/%postname%/' RELAY_PERMALINK_MISMATCH=1 verify_relay > "$T/mode-mismatch.json"; then
  echo 'Different pretty permalink structures unexpectedly verified' >&2; exit 1
fi
grep -q '"permalink_mode":false' "$T/mode-mismatch.json"
printf corrupt > "$T/target/wp-content/uploads/test.txt"
if verify_relay > "$T/corrupt-verification.json"; then
  echo 'Corrupt destination media unexpectedly verified' >&2; exit 1
fi
php -r 'json_decode(file_get_contents($argv[1]), true, 512, JSON_THROW_ON_ERROR);' "$T/corrupt-verification.json"
grep -q '"status":"failed"' "$T/corrupt-verification.json"
grep -q '"media":false' "$T/corrupt-verification.json"
printf other > "$T/source/wp-content/uploads/test.txt"
printf new > "$T/source/wp-content/uploads/new.txt"
run_relay > "$T/second.log"
[[ "$(cat "$T/target/wp-content/uploads/test.txt")" == other ]]
test -f "$T/target/wp-content/uploads/new.txt"
test -L "$T/target/wp-content/uploads/alias.txt"
grep -q 'Relay migration completed' "$T/second.log"
# A destination transfer interruption stops before restore, releases the safe
# pre-restore lock, and can be retried from the retained checksum cache.
printf interrupted > "$T/source/wp-content/uploads/test.txt"
if RELAY_FAIL_TRANSFER_ONCE="$T/transfer-failed-once" run_relay > "$T/interrupted-transfer.log" 2>&1; then
  echo 'Interrupted destination transfer unexpectedly completed' >&2; exit 1
fi
test -f "$T/transfer-failed-once"
[[ "$(cat "$T/target/wp-content/uploads/test.txt")" == other ]]
test "$(find "$T/state" -name lock -type d | wc -l | tr -d ' ')" == 0
run_relay > "$T/resumed-transfer.log"
[[ "$(cat "$T/target/wp-content/uploads/test.txt")" == interrupted ]]
grep -q 'Relay migration completed' "$T/resumed-transfer.log"
# A failed fresh database export must not import the previous cached snapshot.
printf later > "$T/source/wp-content/uploads/test.txt"
if RELAY_FAIL_DATABASE=1 run_relay > "$T/failed-export.log" 2>&1; then
  echo 'Failed database export unexpectedly imported' >&2; exit 1
fi
[[ "$(cat "$T/target/wp-content/uploads/test.txt")" == interrupted ]]
# No local lock remains after the handled failure.
test "$(find "$T/state" -name lock -type d | wc -l | tr -d ' ')" == 0
relay_work="$(find "$T/state" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
test -n "$relay_work"
if RELAY_FAIL_RESTORE=1 run_relay > "$T/failed-restore.log" 2>&1; then
  echo 'Failed destination restore unexpectedly completed' >&2; exit 1
fi
test -f "$relay_work/lock/owner"
grep -q '^phase=restore$' "$relay_work/lock/owner"
if run_relay --recover-stale-lock > "$T/ambiguous-restore-recovery.log" 2>&1; then
  echo 'Ambiguous destination restore lock was unexpectedly recovered' >&2; exit 1
fi
grep -q 'reconcile the destination and rollback point manually' "$T/ambiguous-restore-recovery.log"
rm -f "$relay_work/lock/owner"
rmdir "$relay_work/lock"
mkdir "$relay_work/lock"
printf 'host=%s\npid=%s\nphase=transfer\n' "$(uname -n)" "$$" > "$relay_work/lock/owner"
if run_relay --recover-stale-lock > "$T/active-lock.log" 2>&1; then
  echo 'Active relay lock was unexpectedly recovered' >&2; exit 1
fi
grep -q 'owned by active PID' "$T/active-lock.log"
printf 'host=%s\npid=2147483647\nphase=transfer\n' "$(uname -n)" > "$relay_work/lock/owner"
if run_relay > "$T/stale-lock-without-confirmation.log" 2>&1; then
  echo 'Stale relay lock was recovered without explicit confirmation' >&2; exit 1
fi
grep -q -- '--recover-stale-lock' "$T/stale-lock-without-confirmation.log"
run_relay --recover-stale-lock > "$T/recovered-lock.log" 2>&1
grep -q 'Recovered relay lock from dead PID' "$T/recovered-lock.log"
test ! -d "$relay_work/lock"
# A first migration cut during the restore. Each case starts from a fresh destination.
state_root="$(echo "$T/home/.local/state/mb-migrator/relay/"*)"
first_url=https://source.example.test
run=019a4dc8-d9ff-73f2-8e98-2e6905994c10
fresh_destination() {
  rm -rf "$T/target/wp-content" "$T/importing" "$T/finish-import" "$T/state"
  mkdir -p "$T/target/wp-content/uploads" "$T/target/wp-content/themes/original"
  printf original > "$T/target/wp-content/uploads/test.txt"
  printf original > "$T/target/wp-content/themes/original/style.css"
  printf 'fresh database\n' > "$T/database"
}
cut_relay() {
  fresh_destination
  if RELAY_CUT="$1" run_relay --db-import=yes --safety=enable --run-id="$run" > "$T/cut-$1.log" 2>&1; then
    echo "A cut restore ($1) unexpectedly completed" >&2; exit 1
  fi
}
verify_cut() {
  "$ROOT_DIR/bin/mb-migrator" relay-verify source@test --destination=dest@test --source-root="$T/source" \
    --target-root="$T/target" --run-id="$run" --expected-url="$first_url" --expected-safety=enabled \
    --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
    --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
    --normalization-profile="$profile" --json "$@"
}
recover_cut() {
  "$ROOT_DIR/bin/mb-migrator" relay-recover --destination=dest@test --target-root="$T/target" \
    --relay-id="${state_root##*/}" --run-id="$run" --expected-url="$first_url" \
    --destination-identity="$T/destination-key" --destination-known-hosts="$T/destination-known-hosts" --json
}
assert_busy() {
  local status=0
  recover_cut > "$T/busy.json" 2> "$T/busy.log" || status=$?
  [[ "$status" -eq 75 ]] || { echo "Recovery did not wait for the lock holder (exit $status)" >&2; exit 1; }
  grep -q '"reason_code":"migration.recovery_busy"' "$T/busy.json"
}
wait_for_unlock() {
  flock -w 60 "$state_root/restore.lock" true
}
assert_original_site() {
  [[ "$(cat "$T/database")" == 'fresh database' ]]
  [[ "$(cat "$T/target/wp-content/uploads/test.txt")" == original ]]
  [[ "$(cat "$T/target/wp-content/themes/original/style.css")" == original ]]
  test ! -e "$T/target/wp-content/uploads/new.txt"
  test ! -e "$T/target/wp-content/mu-plugins/mb-migrator-safety.php"
  test ! -e "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
}

# Killed part-way: verification refuses, and recovery puts the fresh site back.
cut_relay killed
[[ "$(cat "$T/database")" == 'half imported' ]]
test ! -e "$state_root/current-rollback"
if verify_cut > "$T/killed-verify.json" 2>&1; then echo 'An unfinished import verified' >&2; exit 1; fi
grep -q '"rollback":false' "$T/killed-verify.json"
rm -f "$T/cache-flushed" "$T/flushed-while-held"
recover_cut > "$T/killed-recover.json"
# The restored database is behind a persistent object cache that still holds the
# import's values, which no request may see once the site is released.
test -e "$T/flushed-while-held"
grep -q '"verification_basis":"pre_replacement_snapshot"' "$T/killed-recover.json"
assert_original_site
# The released site takes traffic; a repeated recovery still succeeds and keeps what changed.
printf 'fresh database\nand a visit\n' > "$T/database"
rm -f "$T/cache-flushed"
recover_cut > "$T/recover-again.json"
grep -q '"status":"rolled_back"' "$T/recover-again.json"
test -e "$T/cache-flushed"
grep -q 'and a visit' "$T/database"

# The importer reports a failure: the same refusal and the same way back.
cut_relay failed
if verify_cut > "$T/failed-verify.json" 2>&1; then echo 'A failed import verified' >&2; exit 1; fi
rm "$state_root/restore.lock"
recover_cut > "$T/failed-recover.json"
assert_original_site

# Still importing after the connection dropped: neither may act on it yet.
cut_relay running
if verify_cut > "$T/running-verify.json" 2>&1; then echo 'A running import verified' >&2; exit 1; fi
assert_busy
[[ "$(cat "$T/database")" == 'half imported' ]]
touch "$T/finish-import"
wait_for_unlock
verify_cut > "$T/finished-later.json"
grep -q '"status":"verified"' "$T/finished-later.json"

# The importer's own child outlives it: still refused. Once all are killed, allowed at once.
cut_relay running
kill -KILL "$(cat "$T/session")"
assert_busy
kill -KILL -- "-$(cat "$T/session")"
wait_for_unlock
recover_cut > "$T/orphan-recover.json"
assert_original_site

# A second recovery waits for the first.
cut_relay killed
rm -f "$T/recovering" "$T/finish-recovery"
RELAY_HOLD_RECOVERY=1 recover_cut > "$T/first-recover.json" &
first_recovery=$!
for ((i = 0; i < 600; i++)); do [[ ! -e "$T/recovering" ]] || break; sleep 0.1; done
assert_busy
touch "$T/finish-recovery"
wait "$first_recovery"
grep -q '"status":"rolled_back"' "$T/first-recover.json"
assert_original_site

# No flock: the restore stops before the destination is bound or changed.
fresh_destination
rm -f "$state_root/pending-rollback"
if RELAY_NO_FLOCK=1 run_relay --db-import=yes --safety=enable --run-id="$run" > "$T/no-flock.log" 2>&1; then
  echo 'A restore ran without flock' >&2; exit 1
fi
test ! -e "$state_root/pending-rollback"
assert_original_site

# Cut after the import finished: verification passes as it is.
cut_relay finished
verify_cut > "$T/finished.json"
grep -q '"status":"verified"' "$T/finished.json"
grep -q '"rollback":true' "$T/finished.json"
test ! -e "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"

# Stopped before the snapshot was complete: nothing changed, and recovery proves it.
cut_relay killed
rm "$(cat "$state_root/pending-rollback")/snapshot-ready"
printf 'fresh database\n' > "$T/database"
rm -rf "$T/target/wp-content/uploads"; mkdir -p "$T/target/wp-content/uploads"
printf original > "$T/target/wp-content/uploads/test.txt"
recover_cut > "$T/unchanged-recover.json"
grep -q '"verification_basis":"destination_unchanged"' "$T/unchanged-recover.json"
grep -q '"snapshot":false' "$T/unchanged-recover.json"
assert_original_site

# The compatibility check applies the snapshot's limits before anything is copied.
doctor_snapshot() {
  "$ROOT_DIR/bin/mb-migrator" relay-doctor source@test --destination=dest@test --source-root="$T/source" \
    --target-root="$T/target" --source-identity="$T/source-key" --destination-identity="$T/destination-key" \
    --source-known-hosts="$T/source-known-hosts" --destination-known-hosts="$T/destination-known-hosts" \
    --normalization-profile="$profile" --json "$@"
}
assert_blocked() {
  if doctor_snapshot --run-id="$run" > "$T/doctor-blocked.json" 2> "$T/doctor-blocked.log"; then
    echo "The compatibility check passed an unsavable destination ($1)" >&2; exit 1
  fi
  grep -q "\"reason_code\":\"$1\"" "$T/doctor-blocked.json"
}
fresh_destination
rm "$T/target/wp-content/uploads/test.txt"  # A fresh site has no media.
doctor_snapshot --run-id="$run" > "$T/doctor-ready.json"
grep -q '"status":"ready"' "$T/doctor-ready.json"
RELAY_NO_FLOCK=1 assert_blocked migration.destination_lock_unavailable
# A source too large to finish is refused before anything is copied.
RELAY_DATABASE_BYTES=2000000000 assert_blocked migration.source_too_large
grep -q '1.9 GB of database' "$T/doctor-blocked.json"
RELAY_SOURCE_FILES=200001 assert_blocked migration.source_too_large
RELAY_SOURCE_KB=11000000 assert_blocked migration.source_too_large
RELAY_DATABASE_BYTES=unreadable assert_blocked migration.source_size_unavailable
RELAY_NO_PHP=1 assert_blocked migration.source_tools_unavailable
php -r '$f=fopen($argv[1], "w"); ftruncate($f, 1073741824); fclose($f);' "$T/target/wp-content/themes/original/large.bin"
assert_blocked migration.destination_snapshot_too_large
grep -q 'more than 1 GB' "$T/doctor-blocked.json"
# Without a run to protect, the check is as before.
doctor_snapshot > "$T/doctor-plain.json"
rm "$T/target/wp-content/themes/original/large.bin"
mkdir -p "$T/target/wp-content/mu-plugins"
printf leftover > "$T/target/wp-content/mu-plugins/mb-migrator-safety.php"
assert_blocked migration.destination_safety_hold_present
rm "$T/target/wp-content/mu-plugins/mb-migrator-safety.php"
RELAY_FREE_KB=1000000 assert_blocked migration.destination_snapshot_space
grep -q 'less than 2.5 GB' "$T/doctor-blocked.json"

# An answer that never arrives whole is not an answer, and the cause is kept.
RELAY_CUT_ANSWER=remote-snapshot-check assert_blocked migration.destination_preflight_failed
grep -q 'ended before its status' "$T/doctor-blocked.log"
grep -q "$GATEWAY_WARNING" "$T/doctor-blocked.log"
mv "$T/target/wp-content" "$T/target/wp-content.away"
assert_blocked migration.destination_preflight_failed
grep -q 'target wp-content does not exist' "$T/doctor-blocked.log"
mv "$T/target/wp-content.away" "$T/target/wp-content"

# A replacement is verified against its complete snapshot, and the receipt stays clean.
fresh_destination
rm -f "$state_root/current-rollback" "$state_root/pending-rollback"
run_relay --replace-existing --db-import=yes --safety=enable --run-id="$run" > "$T/replacement.log" 2>&1
verify_cut --replace-existing > "$T/replacement.json"
php -r 'json_decode(file_get_contents($argv[1]), true, 512, JSON_THROW_ON_ERROR);' "$T/replacement.json"
grep -q '"status":"verified"' "$T/replacement.json"

# A gateway warning before a complete framed line can be stripped without
# changing the answer. The warning remains diagnostic output.
(
  # shellcheck source=lib/remote-answer.sh
  source "$ROOT_DIR/lib/remote-answer.sh"
  ssh() { printf 'a warning without a newline: mb-answer:ready\nmb-answer:mb-status=0\n'; }
  answer="$(remote_answer host true 2> "$T/prefix-warning.log")"
  [[ "$answer" == ready ]] || { echo 'A recoverable gateway prefix corrupted the answer' >&2; exit 1; }
  grep -q 'a warning without a newline' "$T/prefix-warning.log"
)

# Only the structural outcome crosses this boundary; source text stays out of
# the customer result. No marker and a missing trailer are different failures.
(
  # shellcheck source=lib/remote-answer.sh
  source "$ROOT_DIR/lib/remote-answer.sh"
  ssh() { printf 'unmarked gateway output\n'; }
  if remote_answer host true > "$T/absent-answer.log" 2>&1; then
    echo 'An absent framed answer was accepted' >&2; exit 1
  fi
  grep -q 'returned no framed answer' "$T/absent-answer.log"
  ssh() { printf 'mb-answer:partial\n'; }
  if remote_answer host true > "$T/truncated-answer.log" 2>&1; then
    echo 'A missing answer trailer was accepted' >&2; exit 1
  fi
  grep -q 'ended before its status' "$T/truncated-answer.log"
)

# A gateway cutoff must retain the last phase emitted before the command slept.
# The framing process runs unbuffered so the marker survives the lost trailer.
(
  # shellcheck source=lib/remote-answer.sh
  source "$ROOT_DIR/lib/remote-answer.sh"
  ssh() {
    local remote_command="${!#}"
    timeout 0.2 bash -c "$remote_command" || true
  }
  if remote_answer host "printf 'probe_phase=file_size\n'; sleep 2" > "$T/flushed-cutoff.log" 2>&1; then
    echo 'A gateway cutoff was accepted' >&2; exit 1
  fi
  grep -q '^probe_phase=file_size$' "$T/flushed-cutoff.log"
  grep -q 'ended before its status' "$T/flushed-cutoff.log"
)

# A collision containing two markers on one line is incomplete and still fails.
(
  # shellcheck source=lib/remote-answer.sh
  source "$ROOT_DIR/lib/remote-answer.sh"
  ssh() { printf 'warning mb-answer:ready mb-answer:mb-status=0\n'; }
  if remote_answer host true > "$T/mangled.log" 2>&1; then
    echo 'A collided answer was accepted' >&2; exit 1
  fi
  grep -q 'mixed with unmarked gateway output' "$T/mangled.log"
)

# A gateway banner with no trailing newline must stay separate from the first
# framed answer line. This is a read-only command and does not relax pinning.
(
  # shellcheck source=lib/remote-answer.sh
  source "$ROOT_DIR/lib/remote-answer.sh"
  ssh() {
    local command="${!#}"
    printf 'gateway warning without newline:'
    bash -c "$command"
  }
  answer="$(remote_answer host 'printf ready' 2> "$T/banner-warning.log")"
  [[ "$answer" == ready ]] || { echo 'A banner corrupted the remote answer' >&2; exit 1; }
  grep -q 'gateway warning without newline' "$T/banner-warning.log"
)

printf 'relay smoke test passed\n'

# A gateway may parse the command string again. Only bash -s crosses it;
# quotes, positional arguments and script output must survive via stdin.
(
  source "$ROOT_DIR/lib/remote-answer.sh"
  ssh() {
    [[ "${!#}" == 'bash -s' ]] || return 97
    bash -s
  }
  answer="$(remote_script_answer host "bash -s -- 'a b'" <<'SCRIPT'
printf '%s\n' "$1"
printf '%s\n' 'quoted "value"'
SCRIPT
  )"
  [[ "$answer" == $'a b\nquoted "value"' ]] || exit 1
  if remote_script_answer host 'bash -s -- ' <<<'echo partial; exit 7' > /dev/null 2>&1; then
    echo 'A failed source script was accepted' >&2; exit 1
  fi
)
