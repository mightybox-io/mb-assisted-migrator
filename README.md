# MB Migrator App Engine

For an SSH source that only permits shell commands through root, source
verification runs WP-CLI as the owner of the WordPress root. It does not run
WordPress as root. Optional user WP-CLI packages are disabled for this check,
so an unreadable provider package cannot prevent verification. A missing
non-root owner or unavailable `runuser` fails verification closed.

`mb-migrator` restores WordPress provider exports into a MightyBox-style WordPress document root.

This is the independent command-line engine used by the MightyBox Assisted
Migration application. It is maintained separately from
`mightybox-io/mb-migrator`; its remote-run examples resolve only to this
repository and never default to a mutable branch.

Print the exact tool version with `mb-migrator --version`.

Before opening a pull request, run the same syntax, ShellCheck and smoke-suite
smoke gate used by GitHub Actions:

```bash
./scripts/validate.sh
```

The command fails explicitly when a required local runtime is unavailable; a
missing tool is never reported as a passing or skipped check.

SQL imports and recovery reject database errors even when a hosting wrapper
returns exit status zero. A failed import keeps its SQL and recovery evidence;
it is never retried automatically through another database method.

## Inspected provider backup relay

`archive-relay` is the non-interactive destination path for a provider backup
that an authorized control plane has already uploaded and inspected. The first
supported contract is a WP Engine backup ZIP. The caller must bind the restore
to the inspected archive SHA-256, source URL, destination URL, destination root
and SSH host. The engine rechecks the digest before and after transfer, requires
a fresh eligible WordPress destination with a conservative capacity budget,
removes WP Engine-owned components, imports the database, enables the migration
safety hold and retains a private rollback point.

```bash
mb-migrator archive-relay backup.zip \
  --provider=wpengine \
  --destination=USER@TARGET \
  --target-root=/srv/htdocs \
  --archive-sha256=64_LOWERCASE_HEX_CHARACTERS \
  --old-url=https://source.example \
  --new-url=https://destination.example \
  --destination-identity=/private/destination-key \
  --destination-known-hosts=/private/destination-known-hosts
```

After restore, `archive-verify` independently reads the retained destination
state. It verifies the immutable archive, every selected archive file against
its destination counterpart, WordPress bootstrap, URLs, administrator access,
serialized URL replacement, the safety hold, rollback readiness and public
HTTPS. Its JSON receipt deliberately identifies the evidence basis as
`immutable_provider_archive`; it does not claim a live-source comparison.

Archive relay records a private file policy before copying or importing. It binds
selected source hashes and canonical content roots to the archive digest, records
existing destination symlinks deliberately preserved by the merge policy, and
snapshots their link identities and target trees. Verification checks copied files
against the archive and preserved trees against that pre-copy record. Excluded
platform cache plugins follow the same explicit selection policy as restore.
New links, retargeted links, changed provider files, changed staged inventories,
missing policies and policy-binding mismatches fail verification. Preserved target
trees containing further symlinks or special files are unsupported and fail closed.
Destination category roots (`wp-content/plugins`, `themes`, or `uploads`) must
not be symlinks: archive restore rejects these layouts before rollback creation,
safety changes, content copying or database import. Links within these directories
remain supported under the preservation policy.
Verification never creates a baseline from current destination state. Old retained
runs without a policy need operator-reviewed reconciliation; installing a new engine
alone does not make an old failed run accepted, and must not trigger another import.

Private archive, extracted stage and rollback evidence remain on the destination
until the control plane records successful verification and cutover. The caller
must then use the guarded safety/rollback workflow and remove the exact retained
state through the forthcoming control-plane cleanup operation.

## Versioned and verified distribution

Supported releases use deterministic `mb-migrator-VERSION.tar.gz` archives, a
SHA-256 sidecar, an embedded version/revision manifest, and GitHub build
provenance. The tag workflow runs the complete validation gate before it builds,
verifies, attests and publishes assets. Do not create `v1.0.0` until the MightyBox
Milestone 14 security and live-acceptance gates authorize it.

Build the same bytes twice from one revision and verify them locally:

```bash
./scripts/build-release.sh dist-one
./scripts/build-release.sh dist-two
cmp dist-one/mb-migrator-0.1.0.tar.gz dist-two/mb-migrator-0.1.0.tar.gz
./scripts/verify-release.sh \
  dist-one/mb-migrator-0.1.0.tar.gz \
  dist-one/mb-migrator-0.1.0.tar.gz.sha256 \
  0.1.0 FULL_40_CHARACTER_RELEASE_COMMIT_SHA
```

After a supported release exists, remote execution requires both its semantic
version and exact release commit. It refuses a missing/malformed checksum,
modified archive, version mismatch or revision mismatch before running code:

```bash
MB_MIGRATOR_VERSION=1.0.0 \
MB_MIGRATOR_REVISION=FULL_40_CHARACTER_RELEASE_COMMIT_SHA \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/v1.0.0/remote-run.sh)" -- --version
```

The bootstrap also validates the downloaded tar metadata before extraction. It
rejects links, special files, traversal, multiple roots, duplicate or
case-colliding paths, more than 20,000 entries, and more than 512 MiB of
declared uncompressed content. Extraction does not restore archive ownership or
permissions, and every executable entry must be a regular file.

Operators can independently verify the published archive provenance with
`gh attestation verify mb-migrator-1.0.0.tar.gz --repo bernadethp/mb-migrator-app`.
Development execution is separate: `MB_MIGRATOR_REF` must be a full 40-character
commit SHA and the runner prints a prominent non-release warning.

It is built for migration work where a single provider export archive contains site files plus split SQL database dumps. The first supported provider adapter is GridPane-style SFTP exports. The project is intentionally modular so support for other providers can be added behind provider adapters.

It can also pull a single-site WordPress installation directly from a legacy MightyBox host over SSH. The live workflow is controlled entirely from the new host; the legacy host does not need a copy of this repository.

## Portable WordPress Packages

The portable package workflow works with any source and destination hosts where you can run shell commands. The hosts do not need direct network connectivity:

1. Run `export-site` on the old host.
2. Transfer the package and its checksum manually.
3. Run `import-site` on the new host.

The commands can be run without cloning this repository.

On the old host, create the package:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  export-site \
  --source-root=/path/to/wordpress \
  --output="$HOME/wordpress-package.tar.gz"
```

Database export defaults to `auto`, which tries WP-CLI first and then native `mariadb-dump`/`mysqldump` using credentials resolved from `wp-config.php`. Force a method when troubleshooting:

```bash
--db-method=wp-cli
--db-method=native
```

When a MySQL `mysqldump` client connects to a MariaDB server, the migrator detects client support for column statistics and adds `--column-statistics=0`. This avoids failures caused by MariaDB not providing MySQL's `information_schema.COLUMN_STATISTICS` table.

The export produces:

```text
wordpress-package.tar.gz
wordpress-package.tar.gz.sha256
```

Transfer both files using `scp`, SFTP, your laptop, or any other approved method. For example, from a workstation that can reach both hosts:

```bash
scp -P 3022 user@old-host:~/wordpress-package.tar.gz* .
scp wordpress-package.tar.gz* user@new-host:~/
```

On the new host, verify and import the package:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  import-site "$HOME/wordpress-package.tar.gz" \
  --target-root=/srv/htdocs \
  --new-url=https://new.example.com
```

`import-site` verifies the checksum when the sidecar is present, reads the old URL from the package manifest when it was detectable, and then uses the normal guarded restore pipeline. If export could not detect the source URL, pass `--old-url` together with `--new-url`. Import prompts for database import, `mu-plugins`, root extras, and cleanup unless explicit policies are supplied.

For an unattended import:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  import-site "$HOME/wordpress-package.tar.gz" \
  --target-root=/srv/htdocs \
  --new-url=https://new.example.com \
  --target-db-method=auto \
  --mu-plugins=skip \
  --root-extras=copy \
  --db-import=yes \
  --cleanup=no \
  --yes
```

Portable packages contain the database, `wp-content`, non-core root-file candidates, and source URL metadata. They exclude WordPress core and `wp-config.php`. Package files use mode `0600`, and temporary work directories use mode `0700`. The source host needs temporary free space for an extracted copy of the selected site files plus the final compressed package.

While collecting site files, the exporter reports the compressed archive size and elapsed time every five seconds, followed by a final size and duration. This is activity progress rather than a percentage because compression ratios vary across site content. Set `MB_MIGRATOR_PROGRESS_INTERVAL` to a positive number of seconds to change the reporting interval.

On a live site, GNU tar may report that the `wp-content` directory changed while it was being traversed. The exporter accepts a valid archive when that is the only warning and reports that the live snapshot may not include entries created during collection. Changed file contents, unreadable files, invalid archives, and all other tar failures remain fatal.

## Outbound SSH Push Migration

Use the outbound push workflow when the old host cannot accept inbound SSH but can connect outward to the new host. Pairing is prepared on the old host before the destination username exists. The private key never leaves the old host; install only the generated public key on the new SSH account.

For the normal guided migration, run this single command on the old host:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- push
```

The wizard:

1. Creates a private migration key on the old host and prints only its public key.
2. Pauses while you create or open the destination SSH account and install the public key.
3. Waits for you to press Enter, then asks for the destination `USER@HOST` and SSH port.
4. Verifies and saves the pairing without asking you to copy a pairing ID.
5. Uses `/var/www/webroot/ROOT` as the source when it exists, discovers the destination WordPress root and URL, and begins the migration.

You may supply known values up front while keeping the guided pause:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  push \
  --destination=USER@NEW-HOST \
  --port=22 \
  --source-root=/var/www/webroot/ROOT \
  --source-db-method=auto \
  --target-db-method=auto
```

For a GridPane source, pass the site's `htdocs` directory. Dedicated SFTP + SSH site users can use their jailed `/sites/<domain>/htdocs` path. The source collector uses Bash path handling and PHP fallbacks for private temporary files and checksum verification when the restricted shell omits coreutils. SFTP-only users still cannot run a migration. The migrator detects
GridPane's standard parent-level `wp-config.php` without copying that file into
the migration package:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  push \
  --source-root=/var/www/example.com/htdocs \
  --destination=USER@NEW-HOST \
  --port=22
```

An in-document-root `wp-config.php` takes precedence when both locations exist.
The parent fallback is used only when the source directory itself is named
`htdocs`.

If the destination SSH gateway requires a password after public-key
authentication, load it without placing it in shell history and clear it after
the run:

```bash
read -r -s -p "Destination SSH password: " MB_MIGRATOR_DESTINATION_PASSWORD
printf '\n'
export MB_MIGRATOR_DESTINATION_PASSWORD

mb-migrator push --source-root=/var/www/example.com/htdocs

unset MB_MIGRATOR_DESTINATION_PASSWORD
```

The password remains in the source process environment only. It is not written
to migration state, reports, command arguments, or the destination.

The first connection records a previously unseen destination SSH host key using OpenSSH's `accept-new` policy. On older clients that lack `accept-new`, the migrator retrieves and displays the new key fingerprint before storing it, then connects with strict verification. Previously recorded keys must still match, so changed host keys are rejected.

`push-site` detects `/srv/htdocs` on the destination, falling back to the destination account's `~/htdocs` when needed. Pass `--target-root` only to override discovery. It runs destination commands through a login shell so hosting-platform PATH and environment setup is available. From inside the detected root it runs `wp option get siteurl`, falling back to `wp option get home`, and uses that value as the new URL for serialized-safe search-replace; pass `--new-url` only to override it.

When `rsync` is available on both hosts, `push-site` transfers files directly into a private staging directory on the destination. The rsync staging cache is stable for the saved pairing, so retries and catch-up runs compare against the prior transfer and send only missing or changed files. Files already identical to the destination are hard-linked into the cache where supported, reducing additional disk use. The cache is retained automatically unless `--cleanup=yes` is explicitly requested. A reused cache first gets a short incremental refresh; if substantial work causes that long-lived session to fail, WordPress content automatically switches to small, independently committed batches so only the active batch reconnects. Set `RSYNC_BATCH_SIZE` between 25 and 5000 to override the default of 250 files. After a batched initial transfer, one short comparison pass catches live changes without repeatedly authenticating for every batch. Prior `wordpress-package-*.tar.gz` archives and checksum files in the source web root are excluded automatically. The migrator displays concise batch/byte progress when supported, then streams a fresh database dump over SSH. SSH keepalives are enabled, interrupted rsync operations reconnect up to four times while retaining partial files, metadata transfers reconnect up to three times, and an interrupted database stream restarts safely through a temporary destination file. Before file transfer, the source content size and destination free space are displayed when available. Persistent failures identify whether to inspect SSH stability, destination disk space, quota, or the source database. The staged files go through the same guarded importer used by portable packages; this preserves prompts, managed-plugin exclusions, database backup/import, and serialized-safe URL replacement. It never uses rsync `--delete`, so source deletions are not propagated to the destination.

After a successful URL replacement, the importer flushes the WordPress object cache. The outbound workflow then verifies that WordPress is installed, reports the resulting home URL, and performs a non-fatal HTTP check when `curl` is available. Set `MB_MIGRATOR_SKIP_HTTP_VERIFY=1` only when the destination is intentionally not publicly reachable.

If either host lacks `rsync`, automatic mode falls back to building and transferring the portable tar package. Use `--transport=rsync` to require direct transfer or `--transport=package` to force the older package workflow:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  push-site \
  --transport=rsync \
  --source-db-method=auto \
  --target-db-method=auto
```

Successful runs remove temporary transfer data when destination cleanup is accepted. When destination cleanup is declined, its staging directory and report remain available. When an import fails, the private incoming directory is retained and its remote path is printed for recovery.

Pairing state is private and persists under `~/.local/state/mb-migrator/push-pairings` by default. A successfully completed pairing becomes the current pairing, so later `push-site` catch-up runs do not require its ID. Pass `--pairing=PAIRING_ID` only to select a different saved pairing. Use `--state-dir` consistently when a different state location is required. Force native source export with `--source-db-method=native` when source WP-CLI is unavailable.

For scripting, troubleshooting, or resuming one particular phase, the original low-level commands remain available:

```bash
mb-migrator push-pair prepare
mb-migrator push-pair complete PAIRING_ID USER@NEW-HOST --port=22
mb-migrator push-site --pairing=PAIRING_ID --source-root=/var/www/webroot/ROOT
```

Running `mb-migrator push-pair` without `prepare` or `complete` is also an alias for the guided `push` flow.
If the wizard is interrupted before SSH verification, rerunning `push` resumes
the pending key instead of generating a replacement.
If pairing succeeded but the migration was interrupted, rerunning `push`
continues with that verified pairing. Pass `--new-pairing` only when you
intentionally want to connect a different destination account.

## Live Legacy MightyBox Migration

Legacy sites are expected at `/var/www/webroot/ROOT` by default. Run the migrator from the new host as the user that can write the destination WordPress root.

### One-Line Remote Use

The repository does not need to be cloned onto the new host. Each command downloads a temporary copy of the migrator, while SSH keys, migration state, and retained snapshots remain in the new host user's private state directory.

Pair the new host with the legacy host:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  pair user@legacy-host
```

Preflight both hosts:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  doctor \
  --source=user@legacy-host \
  --source-root=/var/www/webroot/ROOT \
  --target-root=/srv/htdocs
```

Run the migration:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  pull user@legacy-host \
  --source-root=/var/www/webroot/ROOT \
  --target-root=/srv/htdocs \
  --new-url=https://new.example.com
```

Run the same migration again as a catch-up before cutover:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- \
  pull user@legacy-host \
  --source-root=/var/www/webroot/ROOT \
  --target-root=/srv/htdocs \
  --continue-existing
```

Development remote execution requires `MB_MIGRATOR_REF` to be an immutable full
40-character commit SHA. Branches, tags and abbreviated revisions are refused.

Pair the hosts first:

```bash
./bin/mb-migrator pair user@legacy-host
```

The command creates a dedicated Ed25519 key and attempts to install it with `ssh-copy-id`. If password-based installation is unavailable, it prints a public-key command to run from an authorized SSH session on the legacy host. Existing keys can be used with `--identity-file`.

Preflight both hosts without transferring the site:

```bash
./bin/mb-migrator doctor \
  --source=user@legacy-host \
  --source-root=/var/www/webroot/ROOT \
  --target-root=/srv/htdocs
```

Pull and restore the site:

```bash
./bin/mb-migrator pull user@legacy-host \
  --source-root=/var/www/webroot/ROOT \
  --target-root=/srv/htdocs \
  --old-url=https://legacy.example.com \
  --new-url=https://example.com \
  --db-import=yes \
  --yes
```

When `--new-url` is supplied without `--old-url`, the migrator tries to read the source home URL with WP-CLI and then with a native database query. Serialized-safe URL replacement runs on the new host. If WP-CLI is unavailable there, migration completes with a prominent “URL rewrite pending” warning and the follow-up command is written to the report.

### Catch-up Runs

Migration state is identified by source host, SSH port, source root, and target root. Repeating the same pull interactively prompts to continue the existing migration, restart it, or cancel. For unattended operation, choose explicitly:

```bash
./bin/mb-migrator pull user@legacy-host \
  --target-root=/srv/htdocs \
  --continue-existing \
  --db-import=yes \
  --yes
```

A catch-up always takes a fresh full database dump. When `rsync` exists on both hosts, only new and changed files cross SSH. Otherwise, the migrator automatically retransfers a complete tar snapshot. Source deletions are never propagated to the destination.

Detected or supplied old/new URLs are saved in the private migration state and automatically reused during catch-up, so importing the fresh database does not undo the destination URL rewrite.

An outbound push is marked complete only after the destination can bootstrap
WordPress with WP-CLI and returns a valid HTTP(S) home URL. If that required
verification fails, the command exits non-zero and retains the transferred
private migration data for diagnosis and retry. The optional public HTTP check
remains advisory because a destination may intentionally be private before
cutover.

Use `--restart` to delete only the matching migration state and begin again. In an interactive session the exact state path is shown before restart. `--yes` by itself never selects this destructive action.

### Database Fallback

Source export and target backup/import support:

```text
--source-db-method=auto|wp-cli|native
--target-db-method=auto|wp-cli|native
```

`auto` tries WP-CLI first and falls back to `mariadb-dump`/`mysqldump` or `mariadb`/`mysql`. Native mode resolves `DB_NAME`, `DB_USER`, `DB_PASSWORD`, and `DB_HOST` without bootstrapping WordPress. It supports quoted literals and simple `getenv('NAME')` expressions in `wp-config.php`, plus exact-name environment variables such as those injected by a hosting platform. Host ports and Unix sockets are supported. Unsupported dynamic expressions fail preflight with the unresolved setting named.

Credentials are written only to temporary mode-`0600` client files and are never placed in process arguments, reports, snapshots, or saved migration state. The live snapshot also excludes `wp-config.php`.

### State and Consistency

Private state defaults to `$XDG_STATE_HOME/mb-migrator` or `$HOME/.local/state/mb-migrator`. State directories use mode `0700`; keys, dumps, manifests, and snapshots use mode `0600`. Successful snapshots are retained by default for retry and audit. Pass `--snapshot=delete` to remove the snapshot after a successful restore.

Version one supports WordPress single-site installations. Multisite is rejected during preflight. A live site can change while files and database are collected, so the recommended cutover is an initial pull followed by a catch-up immediately before DNS or proxy cutover, after pausing content changes when possible.

## One-Line Remote Run

Run without installing the repo first:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- restore /path/to/export.tar.gz --target-root=/srv/htdocs --dry-run
```

The remote runner downloads the repo into a temporary directory, runs `bin/mb-migrator`, then removes the temporary directory when it exits.

Use an exact development commit by setting `MB_MIGRATOR_REF`:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- restore /path/to/export.tar.gz --target-root=/srv/htdocs --dry-run
```

## Local Usage

```bash
./bin/mb-migrator --help
```

Run a preflight check from the SSH shell before restoring:

```bash
./bin/mb-migrator doctor \
  --target-root=/srv/htdocs \
  --archive=/path/to/export.tar.gz
```

Dry run first:

```bash
./bin/mb-migrator restore /path/to/export.tar.gz \
  --target-root=/srv/htdocs \
  --dry-run
```

Restore files and build the combined SQL file:

```bash
./bin/mb-migrator restore /path/to/export.tar.gz \
  --target-root=/srv/htdocs
```

Restore, automatically import the DB, and run serialized-safe search-replace:

```bash
./bin/mb-migrator restore /path/to/export.tar.gz \
  --target-root=/srv/htdocs \
  --old-url=https://old.example.com \
  --new-url=https://new.example.com \
  --db-import=yes \
  --search-replace
```

The old command name still works for compatibility:

```bash
./bin/wp-export-migrate --help
```

## What It Does

For GridPane-style exports, `mb-migrator` will:

- Detect the provider layout from the archive contents.
- Extract selected paths into a timestamped staging directory.
- Merge `wp-content/plugins`, `wp-content/themes`, and `wp-content/uploads` into the target site.
- Preserve existing destination symlinks by default, which avoids replacing platform-managed plugin/theme symlinks.
- Detect and copy root-level Virusdie connector files such as `vdconnect-*.php` automatically.
- Detect other non-core root files and ask one-by-one before copying them by default.
- Detect `wp-content/mu-plugins` and ask separately before copying because `mu-plugins` are often platform-specific.
- Combine split SQL database files into one importable SQL file.
- Generate `wp-config.php` reports and diffs without changing the target config by default.
- Optionally import the combined SQL with WP-CLI.
- Optionally run serialized-safe WP-CLI search-replace.
- Write a migration report into the staging directory.

## Supported Provider Layouts

### GridPane

Expected archive shape:

```text
database-*/
htdocs/wp-content/plugins/
htdocs/wp-content/themes/
htdocs/wp-content/uploads/
site-name-archived-assets/wp-config.php
site-name-archived-assets/user-configs.php
```

The database directory may contain many `*-schema.sql` and table data `.sql` files, such as mydumper-style exports.

Some GridPane exports may include `htdocs/wp-config.php`; when both locations exist, `htdocs/wp-config.php` is preferred. Otherwise, `*-archived-assets/wp-config.php` is used for config reporting and optional migration.

## SQL Combining Rules

The combined SQL file is suitable for phpMyAdmin or `wp db import`:

- All `*-schema.sql` files are written first.
- A `DROP TABLE IF EXISTS` statement is inserted before every `CREATE TABLE` statement.
- All non-schema data `.sql` files are appended after schemas.
- `CREATE DATABASE` statements are removed.
- `USE database_name` statements are removed.
- Source `FOREIGN_KEY_CHECKS` statements are removed.
- Source-account `DEFINER=user@host` clauses are removed from views, routines, triggers, and events so imports do not require destination `SET USER` privileges. `SQL SECURITY DEFINER` behavior is preserved.
- One `FOREIGN_KEY_CHECKS=0` statement is written at the top.
- One `FOREIGN_KEY_CHECKS=1` statement is written at the end.
- `SET time_zone = '+00:00';` is written using normal quoted SQL syntax.

The verifier fails the run if:

- `DROP TABLE IF EXISTS` count does not match `CREATE TABLE` count.
- Any `CREATE DATABASE` statement remains.
- Any `USE` statement remains.
- Foreign key checks are not disabled/enabled exactly once.
- Any source `DEFINER=` clause remains.
- An unquoted `TIME_ZONE=+00:00` style statement remains.

## Progress Labels

Console messages use workflow and phase labels instead of a generic importer prefix. Examples include `[push:connect]`, `[push:files]`, `[push:database]`, `[restore:inspect]`, and `[restore:cleanup]`. Warnings, errors, and prompts keep the active phase, such as `[restore:database:error]`, so failures identify where they occurred.

## File Restore Behavior

### wp-content

The importer merges these directories by default:

```text
wp-content/plugins
wp-content/themes
wp-content/uploads
```

It does not delete destination files. Existing destination symlinks are preserved unless `--replace-managed-symlinks` is passed. Copied web directories are normalized to mode `755` and copied web files to `644`, preventing the migrator's private staging umask from making restored assets unreadable by the web server.

Absolute symlinks that point back into the source site's own `wp-content` are converted to destination hard links when the corresponding media exists. This supports generated BuddyBoss previews on nginx hosts without duplicating the underlying file data. Links whose source media is missing remain staged and are reported.

The importer also skips platform-managed cache/server-helper plugins during plugin merges. These should be managed by the target platform rather than copied from the source export.

Skipped plugin slugs include:

```text
nginx-helper
redis-cache
redis-object-cache
redis-cache-pro
gridpane-redis-object-cache
wp-redis
wp-redis-cache
object-cache-pro
*redis*object*cache*
```

### Virusdie Connector Files

Root-level Virusdie files are copied automatically when detected.

Detected patterns include:

```text
vdconnect-*.php
*virusdie*
*virus-die*
*virus_die*
```

### Other Root Files

Non-core files in `htdocs/` are treated as root extras.

Examples might include:

```text
sitemap.xml
robots.txt
google*.html
custom-verification-file.html
```

Default behavior is one-by-one prompting:

```bash
--root-extras=ask
```

For automation:

```bash
--root-extras=copy
--root-extras=skip
```

### mu-plugins

`wp-content/mu-plugins` is handled separately because it can contain provider/platform-specific code.

Default behavior:

```bash
--mu-plugins=ask
```

Automation options:

```bash
--mu-plugins=copy
--mu-plugins=skip
```

Compatibility alias:

```bash
--include-mu-plugins
```

That is equivalent to:

```bash
--mu-plugins=copy
```

## wp-config.php Handling

By default, the target `wp-config.php` is not changed.

The importer writes these files into the staging directory:

```text
wp-config.diff
wp-config-extra-from-export.txt
user-configs.diff
user-configs-extra-from-export.txt
```

For GridPane exports, config files are usually extracted from the `*-archived-assets` folder:

```text
*-archived-assets/wp-config.php
*-archived-assets/user-configs.php
```

To replace the target config files with the exported config files, pass:

```bash
--migrate-config
```

The existing target config file is backed up first, and each replacement requires confirmation unless `--yes` is also passed.

## Database Import

By default, the importer asks whether to import the generated SQL into the database configured by the target `wp-config.php`. The default answer is yes:

```bash
--db-import=ask
```

For unattended imports:

```bash
--db-import=yes
```

To build the combined SQL but skip import:

```bash
--db-import=no
```

Compatibility aliases:

- `--import-db` means `--db-import=yes`.
- `--no-import-db` means `--db-import=no`.

Before import, the current DB is exported with:

```bash
wp db export
```

Skip that backup only when you already have a current DB backup:

```bash
--skip-db-backup
```

By default, the importer asks whether to clean up migration artifacts after a successful run:

```bash
--cleanup=ask
```

The cleanup prompt explicitly lists the paths that will be deleted, typically:

- The source export archive.
- The staging directory, including extracted files and generated artifacts.
- The combined SQL file when it lives outside the staging directory.

A copy of the migration report is preserved in the target root before deleting the staging directory.

For unattended cleanup:

```bash
--cleanup=yes
```

To leave all migration artifacts in place:

```bash
--cleanup=no
```

Legacy cleanup flags are still accepted as aliases for `--cleanup=yes`:

- `--delete-sql-after-import`
- `--delete-stage-after-success`
- `--delete-archive-after-success`

## Search-Replace

Run serialized-safe URL replacement after import:

```bash
--old-url=https://old.example.com \
--new-url=https://new.example.com \
--search-replace
```

The command used is:

```bash
wp search-replace OLD NEW --all-tables-with-prefix --precise --recurse-objects --skip-columns=guid
```

In `--dry-run` mode, WP-CLI search-replace is also run with `--dry-run`.

## Options

```text
--provider=auto|gridpane|legacy-mightybox|wordpress-package|wpengine
                                  Export provider adapter to use. Default: auto
--target-root=PATH                WordPress document root to restore into
--stage-dir=PATH                  Private staging directory. Default: user state/mb-migrator/staging
--db-output=PATH                  Combined SQL output path. Default: stage/<archive>-combined-phpmyadmin-import.sql
--old-url=URL                     Old URL for WP-CLI search-replace
--new-url=URL                     New URL for WP-CLI search-replace
--dry-run                         Print planned file/DB actions without changing destination files
--yes                             Answer yes to confirmation prompts
--mu-plugins=ask|copy|skip        What to do with exported mu-plugins. Default: ask
--include-mu-plugins              Alias for --mu-plugins=copy
--root-extras=ask|copy|skip       What to do with non-core root files. Default: ask
--replace-managed-symlinks        Replace destination symlink conflicts instead of preserving them
--db-import=ask|yes|no            Import combined SQL with wp db import. Default: ask, default answer yes
--target-db-method=auto|wp-cli|native
                                  Target database method. Default: auto
--import-db                       Alias for --db-import=yes
--no-import-db                    Alias for --db-import=no
--skip-db-backup                  Do not run wp db export before database import
--cleanup=ask|yes|no              Delete migration artifacts after success. Default: ask
--delete-sql-after-import         Legacy alias for --cleanup=yes
--delete-stage-after-success      Legacy alias for --cleanup=yes
--delete-archive-after-success    Legacy alias for --cleanup=yes
--search-replace                  Run wp search-replace after DB import or against current DB
--migrate-config                  After confirmation, replace target wp-config.php with exported wp-config.php
--help                            Show help
```

Archive restores use a private staging directory under
`${MB_MIGRATOR_STATE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/mb-migrator}/staging`
unless `--stage-dir` is supplied explicitly. The directory is mode `0700`, and
reports and prepared SQL inherit the command's restrictive `umask 077`; do not
place an explicit staging directory inside a public document root.

Before extracting a tar archive, the migrator rejects traversal, duplicate or
case-colliding paths, unsupported special files, and unsafe links. It also
limits archives to 500,000 entries and 1 TiB of declared uncompressed content
by default. Operators can lower these ceilings with
`MB_MIGRATOR_MAX_ARCHIVE_ENTRIES` and `MB_MIGRATOR_MAX_ARCHIVE_BYTES`.

## Requirements

Required for basic restore:

- Bash
- `tar`
- `perl`
- `rsync`
- `awk`

Required for database backup/import:

- WP-CLI, available as `wp`, or PHP CLI plus native MariaDB/MySQL dump and client commands.

WP-CLI is specifically required for serialized-safe search-replace. If it is unavailable, the database migration succeeds and the rewrite is reported as pending.

Required on a legacy live source:

- Bash and `tar`.
- WP-CLI or PHP CLI plus `mariadb-dump`/`mysqldump`.
- `rsync` is optional; without it, catch-ups use full tar transfer.

Required for one-line remote use:

- `curl` or `wget`

## Gateway/Proxy SSH Hosts

Many MightyBox SSH sessions land on a gateway/proxy host rather than directly on the webserver container. That is supported as long as the SSH shell can access the same mounted site files and run the needed tools.

MightyBox/WP Cloud sites may also use a shared/symlinked core layout where `/srv/htdocs` contains files such as:

```text
__wp__
wp-config.php
wp-content/
wp-load.php
```

That is expected. The migrator targets `/srv/htdocs` for site files and does not require local `wp-admin` or `wp-includes` directories in the document root.
Destination WP-CLI commands are launched from inside the target root rather than with `--path`; this supports hosting wrappers that resolve a shared WordPress core from the shell's working directory.

Before a restore, run:

```bash
MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- doctor \
  --target-root=/srv/htdocs \
  --archive=/path/to/export.tar.gz
```

The doctor command checks:

- The archive is readable from the SSH shell.
- The target root exists from the SSH shell.
- `wp-content` and `wp-config.php` are visible when present.
- Shared/symlinked core markers such as `__wp__` and `wp-load.php` are visible when present.
- The target root appears writable by the current user.
- Required shell tools are available.
- WP-CLI or the native database fallback is available when DB import will be used.
- Missing WP-CLI is reported as a pending rewrite when search-replace is requested.
- WP-CLI site installation checks are skipped because the database may not be imported yet.
- Disk-space information can be read when the platform exposes it.

The one-line runner downloads itself into a temporary directory. If `/tmp` is not usable on a gateway host, set `MB_MIGRATOR_TMPDIR` to a writable location:

```bash
MB_MIGRATOR_TMPDIR=/srv/htdocs MB_MIGRATOR_REF=4fc933afe55c49a9a3b8914a2e70fc0f18cac137 bash -c "$(curl -fsSL https://raw.githubusercontent.com/bernadethp/mb-migrator-app/4fc933afe55c49a9a3b8914a2e70fc0f18cac137/remote-run.sh)" -- doctor \
  --target-root=/srv/htdocs \
  --archive=/path/to/export.tar.gz
```

## Smoke Test

Run the included smoke test:

```bash
./tests/smoke.sh
./tests/live-smoke.sh
./tests/native-db-smoke.sh
./tests/package-smoke.sh
./tests/push-smoke.sh
```

The tests cover GridPane restore compatibility, live legacy pull and catch-up behavior, portable package export/import, outbound SSH push pairing and orchestration, snapshot security, SQL normalization, and native target database backup/import.

Keep generated smoke artifacts for debugging:

```bash
KEEP_SMOKE_ARTIFACTS=1 ./tests/smoke.sh
```

## Provider Adapters

Provider-specific logic lives in `providers/`.

Current adapters:

- `gridpane.sh`
- `legacy-mightybox.sh`
- `wordpress-package.sh`

Future adapters should follow the same shape:

- Detect layout from `.archive-index.txt`.
- Load provider-specific archive path globals.
- Extract only required paths into staging.
- Leave shared DB, wp-content, wp-config, WP-CLI, and verification behavior in `lib/`.

Potential future adapters:

- Kinsta
- WP Engine
- Cloudways
- cPanel
- Generic WordPress archive

## License

MIT. See `LICENSE`.

## WP Engine backup ZIPs

`restore` auto-detects a WP Engine backup containing `wp-content/mysql.sql`,
including a backup wrapped in one site directory. PHP 8.0 or newer with the
`zip` extension is required only for ZIP import. No Python dependency is added.
The layout follows [WP Engine's backup documentation](https://wpengine.com/support/restore/).

```bash
mb-migrator restore /path/to/site-backup.zip \
  --target-root=/srv/htdocs \
  --old-url=https://old.example.com --new-url=https://new.example.com \
  --search-replace --safety=enable
```

The adapter imports the database, plugins, themes, uploads, selected custom MU
plugins, and approved root files. It excludes WordPress core, source config,
cache drop-ins, server configuration, and known WPE MU plugins. URL replacement
uses the existing serialized-safe WP-CLI path. ZIP imports require explicit
`--old-url` when rewriting URLs. Archives with traversal paths, duplicate entries,
links, special files, or ambiguous database locations are rejected.

The managed archive relay requires full HTTP(S) source and destination URLs.
Its URL replacement and subsequent dry-run verification exclude the WordPress
users and usermeta tables, so migration does not rewrite account names, email
addresses or profile data. Other plugin data, including form settings, may
contain URLs and still needs customer review before release; this exclusion
does not establish that every form or integration works after migration.

## Relay through an intermediary

When the hosts cannot connect to each other, run this on a workstation that can
SSH to both. Set up trusted SSH host keys through normal SSH first. Both servers
and the intermediary need rsync. SSH uses local keys or your existing agent; it
does not copy private keys or agent access to either host.

Run the non-mutating compatibility preflight before transferring content. App
orchestrators should pass dedicated known-hosts files and consume the single JSON
result instead of parsing terminal prose:

```bash
mb-migrator relay-doctor user@source.example.com \
  --destination=user@destination.example.com \
  --source-root=/sites/example \
  --target-root=/srv/htdocs \
  --source-identity=/private/source-key \
  --destination-identity=/private/destination-key \
  --source-known-hosts=/private/source-known-hosts \
  --destination-known-hosts=/private/destination-known-hosts \
  --json
```

The preflight checks SSH access, source WordPress/database export capability,
multisite exclusion, destination root/tool/write readiness and destination free
space. It also requires a conservative new-install destination baseline: no
uploaded files, no additional users, and no more than the standard sample and
privacy content. A modified destination is blocked instead of merged. The
preflight does not collect files, export the database or mutate either site.
Use the same identity and known-hosts options for the subsequent `relay` run.

```bash
mb-migrator relay user@source.example.com \
  --source-root=/sites/example \
  --source-identity=/path/to/source-key \
  --destination=user@destination.example.com \
  --destination-identity=/path/to/destination-key \
  --target-root=/srv/htdocs \
  --new-url=https://new.example.com \
  --db-import=yes --mu-plugins=copy --root-extras=copy --safety=enable --yes
```

Command completion is not verified migration completion. Before presenting a
destination for review, run the independent receipt check with the same pinned
SSH identities and known-hosts files:

```bash
mb-migrator relay-verify user@source.example.com \
  --destination=user@destination.example.com \
  --source-root=/sites/example \
  --target-root=/srv/htdocs \
  --run-id=019a4dc8-d9ff-73f2-8e98-2e6905994c10 \
  --expected-url=https://new.example.com \
  --expected-safety=enabled \
  --source-identity=/private/source-key \
  --destination-identity=/private/destination-key \
  --source-known-hosts=/private/source-known-hosts \
  --destination-known-hosts=/private/destination-known-hosts \
  --json
```

The command returns non-zero unless WordPress bootstraps, home and siteurl match,
normalized post/page content and the complete uploads manifest match their source
SHA-256 digests, active plugin/theme state matches, an administrator account
exists, serialized old-URL matches are zero, public HTTPS succeeds, the exact
migration safety state matches, and the current rollback point is ready. The JSON
receipt contains only the run identity, booleans, counts, digests, the tool
version and a timestamp;
it never includes content, database rows, credentials, private paths or raw SSH
output. Administrator presence is not proof that a particular customer password
works, so the application still requires a real WordPress Admin login during
customer review.

Rerun the same command for catch-up. Each run exports a fresh full database.
Each successful import also records a new private rollback point as current; a
failed export or import cannot replace that marker with stale rollback evidence.
With `--run-id` (see below), a restore that starts clears the earlier marker.
Persistent private caches on the workstation and destination allow rsync to send
only changed file content, comparing checksums rather than only timestamps.
The destination cache is compared with the workstation cache before import;
verification failure stops the import. Source deletions are not propagated.
Relative safe symlinks are transferred; unsafe absolute links are skipped by the
relay transport. Use a portable archive if such links need legacy conversion.

Allow enough local disk space for the selected files plus the database. State
is stored under `~/.local/state/mb-migrator/relay` (or XDG_STATE_HOME); use
`--state-dir` to choose another volume. Destination state lives under its account's
`~/.local/state/mb-migrator/relay`. Caches contain private site data and remain
after success or failure. Remove them after verification and cutover. A lock
prevents concurrent runs against the same local cache; remove a stale lock only
after checking that its migration is no longer running.

## Private rollback and managed hosts

Before applying a restore, the migrator records newly added file paths and keeps
copies of overwritten files. Database imports back up the old database to the
same private directory unless `--skip-db-backup` was explicitly selected.
The report prints the rollback path. By default this is a private temporary
directory outside the web root. For durable storage, pass a new, unused
`--rollback-dir=/private/path/run-id` outside the document root. Temporary storage
may be removed by the host. Cleanup of the import stage never removes rollback
files. Keep enough free space for the database and overwritten files.

```bash
mb-migrator rollback --target-root=/srv/htdocs \
  --rollback-dir=/private/path/run-id
```

Pause writes before rollback. It restores the old database and overwritten files,
removes files added by the import, and retains migration safety state. Empty
created directories may remain. Config migration via `--migrate-config` uses its
existing separate config backups; the rollback command does not restore config.
Rollback is not a transaction and may be incomplete after an interrupted command;
keep the rollback directory and inspect any reported error before retrying.

Managed hosts are checked using a read-only database query rather than parsing
literal DB constants. WP-CLI runs from the document root and retains the host's
shared-core wrapper. Global plugin/theme flags precede commands. Known WPE MU
plugins and migrator safety files are excluded from source merges. Destination
symlinks, including nested managed paths, are preserved by default. Files are
compared by checksum so same-size, same-timestamp changes are still applied.

## Explicit migration safety and cutover

No new safety guard is installed unless `--safety=enable` is requested or the
operator runs `safety enable`. A restore preserves an existing guard and reports
its presence at completion. The guard blocks WordPress mail, ready cron jobs,
Action Scheduler workers, and WooCommerce Subscriptions automatic processing.
It does not block third-party services that send mail or charge independently.

```bash
mb-migrator safety enable --target-root=/srv/htdocs
mb-migrator safety status --target-root=/srv/htdocs
mb-migrator safety disable --target-root=/srv/htdocs \
  --live-url=https://www.example.com
```

Before releasing safety, disable renewal processing on the old host and finish
catch-up while writes are paused. DNS changes alone do not stop the old host's
background jobs. The release command requires the live URL to match WordPress
home and siteurl, asks for confirmation, updates the native Subscriptions live
URL when installed, and removes only the exact guard installed by this migrator.
It checks for any remaining Subscriptions staging override afterward. It never
silences the banner to conceal staging mode. Existing custom or legacy guards
must be inspected separately. No source host settings are changed automatically.

The portability and relay smoke suites use synthetic backups and isolated SSH
stand-ins. Run them alongside the existing regression suites:

```bash
bash tests/portability-smoke.sh
bash tests/relay-smoke.sh
```

### Backup ZIP content and normalization evidence

The archive route now parses posts/pages directly from the checksum-bound ZIP SQL
before any destination command, without executing that SQL. Verification compares
IDs, type, status, slug, title, body, excerpt, parent and menu order after the exact
source-to-destination URL substitution. Missing, additional or changed rows fail
both held and released verification. The sole additional-row exception is a new,
empty `post` auto-draft created by WordPress Dashboard's Quick Draft during admin
review (empty slug, body and excerpt, zero parent and menu order). Rows already
in the archive are never exempted; new drafts with content still fail. Receipts
expose only the archive content count and SHA-256.
This covers posts/pages, not arbitrary plugin tables or custom post types.

The supported SQL subset is a single backtick-quoted `*_posts` CREATE TABLE and
plain mysqldump INSERT VALUES rows with scalar values, including extended inserts
and escaped strings. Ambiguous tables, column-list inserts, unsupported quoting or
SQL modes, malformed/truncated data and over-limit input refuse before restore.
SQL and destination JSON are each bounded to 64 MiB, selected rows to 100,000,
and statement tokens to 1,000,000. No general SQL interpreter is used. A larger or
unsupported dump needs a reviewed adapter change or Guided Migration.

`lib/wp-engine-archive-rules.json` defines exact reviewed exclusions. Unknown MU
plugins/drop-ins and unreviewed names matching legacy cache exclusions are blocked;
they are never silently dropped or automatically allowed by a substring match.
The app must preview the same rule IDs and require matching `wp-engine-v1` outcomes
in the receipt. Source cache integrations are omitted; destination-owned equivalents
are retained. The catalog must stay synchronized with the app's
`MigrationArchiveNormalization::RULES` when adding a reviewed rule.

Existing receipts without content/normalization evidence are not upgraded by
asserting success. Do not rerun or synthesize a baseline for a retained failed
migration. These source changes do not authorize deployment or another import.

Reviewed provider exclusions cover `wpe-cache-plugin.php` and `wpe-cache-plugin/`,
`wpe-wp-sign-on-plugin.php` and `wpe-wp-sign-on-plugin/`, and
`wpengine-security-auditor.php` under `wp-content/mu-plugins/`. Each family reports
one exclusion rule, including both loader and supporting files. These exclusions
remove WP Engine caching integration, portal login, and security audit logging;
they do not delete WordPress users or database options. Destination caching and
admin access require separate acceptance. Similar names remain blocked.
`wpe-update-source-selector.php` and `wpe-update-source-selector/` are now an
explicit reviewed exclusion (`wpengine.mu.update-source-selector-v1`). The restore
screen discloses that destination update configuration takes over before the
customer types the restore confirmation. Customers needing their existing source
must use Guided Migration for a reviewed preservation plan. Do not promise a
specific mirror or WordPress.org: destination filters may select another source.
The imported `wpe_uss_site_preference` option is retained, not deleted or rewritten;
without the source selector it no longer controls routing. Other option data,
plugins, themes and users retain the existing migration policy. Exact loader and
directory boundaries only; lookalikes remain blocked. Future acceptance must check
destination updates and administrator access. This policy is not live-accepted and
requires a reviewed engine commit and matching app pin before rollout.

### Permalink preservation during relay verification

Relay preflight reports the source permalink mode (`plain`, `pretty`, or `unknown`
when it cannot be read). Independent relay verification requires the destination
mode and a SHA-256 comparison of the structure to match the source; the receipt
exposes only the mode and the comparison result, not the configured structure.
Different pretty-link formats are a verification failure even when both sites
use pretty permalinks.

After URL replacement, the destination keeps its imported permalink setting.
Pretty permalinks receive a soft rewrite-rule flush; plain permalinks skip it.
An unreadable setting or failed required flush stops the operation. Independent verification also selects one published page and requests its canonical
HTTPS URL on the exact destination origin, with a 15-second timeout and no
redirect following. It records only working/failed/not-tested and HTTP status;
no page content or URL enters the receipt. No published page is explicitly
not-tested. Control-plane receipt integration and live acceptance remain required
under MightyBox #2370.

### Managed shell file collection

Source collection and normalization scanning use regular temporary files with NUL-delimited directory entries, so managed SSH shells do not need `/dev/fd`. Root extras retain whitespace and newline characters; core files, migration artifacts, and root symlinks remain excluded. `tests/managed-shell-smoke.sh` exercises these boundaries; pass `--require-no-dev-fd` inside a restricted filesystem namespace to require the managed-shell condition. Relay verification and safety release use ordinary files and pipes on the remote host; profile argument construction runs on the intermediary.

## Experimental replacement restore

`archive-relay --replace-existing` explicitly overwrites an eligible destination.
Keep application admission disabled until the matching worker version and provider
acceptance are verified. The previous run must be fully released and cleaned.

Replacement first installs an HTTP hold and captures a bounded private database
and complete wp-content snapshot. The snapshot marker is written only after
verification. File replacement prunes obsolete content while preserving managed
symlinks and recognized platform plugins; the database is reset before import.
Existing file and directory permissions are preserved during replacement,
including platform-owned writable plugin/theme roots; new entries receive the
normal migration permissions. Replacement does not require owning those roots
or remove their sticky/group permission bits.
The existing snapshot budget is 1 GiB with additional free-space headroom.
External writers and direct database access must be stopped during replacement;
an HTTP hold does not stop already-running requests or external jobs.

A failed started restore retains its hold and evidence. Operator rollback verifies
the saved database hash and file inventory before restoring, and verifies recovered
files and a deterministic database export before removing the hold. Incomplete or
altered snapshots are rejected. Application reconciliation is separate: do not
clear a failed run or mark it successful simply because the CLI rollback returned.

`tests/replacement-smoke.sh` exercises simulated database failure and tampering.
`tests/archive-relay-smoke.sh` exercises the restore entry point.
`tests/replacement-real-db.sh` is an opt-in disposable-container test requiring
WordPress in `/opt/wordpress`, WP-CLI, MariaDB, PHP and rsync. It creates a private
database, applies partial replacement data, forces import failure and recovers two
successive snapshots. Never run it on an existing database or provider site.

### Verified previous-site recovery

A failed `--replace-existing` archive restore keeps the complete pre-replacement
snapshot and HTTP hold. `archive-recover` accepts the same pinned destination SSH
material, archive SHA-256, target root, run ID and expected HTTPS URL as verification.
It validates the retained helper bundle and snapshot, restores database and files,
and emits a bound `rolled_back` receipt only after comparison and HTTP checks pass.
A repeat after the durable restored marker verifies the recovered state without
re-importing the database. An interrupted hold release can finish only when the
hold still matches the retained helper. Missing, altered or incomplete evidence
fails closed and remains available for support review. The application must save
this proof before cleanup; cleanup failure must not cause another restore.

### Kinsta source normalization

`--normalization-profile=kinsta-v1` excludes the reviewed Kinsta MU plugin
loader (`mu-plugins/kinsta-mu-plugins.php`) and its implementation directory
(`mu-plugins/kinsta-mu-plugins`) from the transfer. Kinsta MU Plugins 3.8.0 uses
Kinsta-only cache endpoints and hosting controls; leave it installed on Kinsta.
Unknown MU plugins block this profile in preflight and again before transfer,
so custom functionality cannot silently disappear after an earlier check.
This profile does not enable Kinsta ZIP import or establish provider acceptance.
The application must still verify the exact source, destination and migration.

Relay stdin collectors quote each remote argument before invoking OpenSSH.
Provider rule delimiters and empty verification arguments must remain literal:
OpenSSH joins command arguments into a remote shell string. Relay smoke tests
model that shell boundary for both WP Engine and Kinsta profiles.

### Protected SSH replacement (0.1.8)

`relay-doctor --replace-existing` permits a populated destination after the
application has checked its migration history. `relay --replace-existing
--run-id=UUID` snapshots its database and mutable files before replacement and
binds recovery to that exact run. `relay-verify --replace-existing` additionally
validates the full snapshot. A failed replacement can use `relay-recover` with
the exact relay ID, run UUID, destination and expected URL. Recovery verifies
the retained snapshot, restores the previous site, and checks WordPress and
HTTPS. It retains evidence for caller-owned cleanup; retries after a verified
restore do not import the database again. This is replacement, not merging.

The current snapshot limit is 1 GiB combined database/content. Capacity checks
reserve additional restore space and refuse an unverified or oversized snapshot
before replacing content. Host-managed files remain protected.

### Recoverable SSH restores (0.1.19)

`relay --run-id=UUID` makes the restore survive the connection that started it,
for a first migration as well as a replacement. A first migration needs the same
restore policy as a replacement (database import, safety enabled, MU plugins and
root extras skipped) and takes the same complete snapshot before it changes the
destination; it still copies and imports as a first migration does.

- The importer runs on the destination with its output in a private file, so a
  dropped connection does not break it by itself. A host may still end it: WP
  Cloud was seen to do so shortly after the connection closed, which is what
  recovery is for.
- A first migration's rollback point becomes current only after the importer
  succeeds, on the destination itself. An unfinished import never verifies.
- `relay-recover` restores the snapshot, or reports
  `"verification_basis":"destination_unchanged"` when the restore stopped before
  the snapshot was complete and so changed nothing.
- The importer and recovery share one `flock` on the destination, held by their
  children too. While either is alive, `relay-recover` exits 75 with
  `"status":"busy"`. A destination without `flock` is refused before the restore.
- `relay-doctor --run-id=UUID` applies the snapshot limits, the leftover-hold and
  the `flock` requirements before anything is copied.

Runs started by 0.1.18 keep verifying, releasing and recovering with 0.1.19. A
first migration that 0.1.18 left unfinished has no snapshot to recover from.

### Managed SSH gateways and recovery (0.1.20)

The WP Cloud SSH gateway delivers a remote command's stderr on stdout, so a
harmless tool warning could become part of an answer. The remote commands whose
output `relay`, `archive-relay` and their doctor, verify and recover commands read
go through `lib/remote-answer.sh`: the remote host marks the
answer lines and the exit status, anything else goes to local stderr, and an
answer without its status is refused. Source preflight distinguishes a gateway
that returns no framed answer from one that cuts off a framed answer before its
status; neither response is accepted. A truncated preflight reports the last started, allowlisted check phase
when its marker was delivered. The framing process flushes each line so a
short-lived gateway can deliver that marker before a cutoff. Raw source values
and SSH output stay private. If no phase marker arrives, the doctor runs two
minimal, read-only checks over the same pinned SSH connection settings: an
inline command and a stdin-fed Bash command. It refuses the migration and
reports only which transport check failed. The source archive and database streams
cannot be marked, so the source holds their stderr and sends it only on failure.

`relay-recover` and `archive-recover` flush the object cache after restoring, so a
persistent cache cannot keep serving the import's options. Repeating a recovery of
a released site succeeds without comparing the live site with the snapshot again.
Runs started by 0.1.18 or 0.1.19 keep verifying, releasing and recovering.

### Large sites (0.1.21)

No step of the SSH relay runs a process per file or holds every post in memory:

- `relay-verify` hashes all uploads in one PHP process (the digest is unchanged)
  and reads posts and pages 200 rows at a time.
- A first migration copies loose files of `plugins`, `themes` and `uploads` in
  one `rsync`, and records added files without starting processes.
- `relay-doctor` refuses, before anything is copied, a source with more than
  200,000 files or 10 GiB in `wp-content/{plugins,themes,uploads}`, more than
  1 GiB of database data, or without WP-CLI and PHP, which verification needs.
- `relay` stops before touching the destination when its own machine cannot hold
  the staged copy.

Verification needs PHP CLI 7.0 or later on the source and the destination.
Runs started by earlier engines keep verifying, releasing and recovering.

### Kinsta downloadable ZIP

`archive-relay BACKUP.zip --provider=kinsta` accepts the native MyKinsta layout:
`public/` with WordPress files and exactly one root-level SQL export. It shares
private custody, destination hold, full replacement recovery, content/file
verification, release and cleanup with the WP Engine archive path. Only reviewed
Kinsta MU components are excluded. Unknown MU/drop-ins block before destination
commands. Source configuration and WordPress core are not imported. Keep the
original ZIP unchanged and pass its inspected SHA-256. App admission is gated
separately; local fixtures do not establish live provider acceptance.

### Rocket.net SSH profile

`rocket-net-v1` excludes only the reviewed `mu-plugins/cdn-cache-management.php` loader and `mu-plugins/cdn-cache-management/` family from the destination package. Source files and database options remain unchanged. Unknown top-level MU components block preflight and transfer; verification rejects residual reviewed provider components. Reviewed against CDN Cache Plugin 1.1.14; owned live acceptance is tracked separately in mightybox-io/mightybox#3995. This does not add Rocket.net ZIP support.


### Rocket.net native manual backups

`archive-relay BACKUP.zip --provider=rocket` accepts the reviewed native container:
`README.md`, `database_archive.sql.gz`, and `homedir_files.tar.gz`. The TAR must use
bounded USTAR records and contain one `HOME/public_html` WordPress installation.
Only its WordPress content, version evidence and database enter a temporary private
view. Home-directory SSH keys, SSO helpers and other account data are never copied.
The conventional `HOME/www -> public_html` alias is ignored; other links, special
files, duplicate paths, corruption, truncated streams and unsupported TAR formats
are rejected before destination commands. Unknown MU components remain blocked.
The original outer ZIP digest remains the verification and retained-state identity.
Temporary views are removed on normal completion or exception; worker scratch
requires capacity for both the nested expansion and view, with reserved headroom.
SQL evidence retains the existing 64 MiB limit. This format support does not certify
other plans, archive formats or site sizes; application admission must stay gated
until runtime and owned-fixture acceptance finish.

### Custom database prefixes in SSH packages

New SSH and portable exports record the source database prefix. Before a restore
changes destination files or prepares its rollback, the importer normalizes a
different prefix to the destination's existing prefix. The managed `wp-config.php`
is preserved. Only table identifiers and exact WordPress role/user metadata keys
change; stored email addresses, usernames, serialized values and plugin content
are not subject to a prefix search-and-replace.

Normalization requires a complete single-site WordPress schema and standard
SQL dump statements. Mixed namespaces, duplicate table names, multisite schemas,
unsupported statements and individual statements larger than 64 MiB fail before
restore. This handling applies to new portable/SSH packages with prefix metadata;
it does not establish custom-prefix support for native provider ZIPs or older
packages without that metadata. Live xCloud acceptance remains tracked in
mightybox-io/mightybox#4243.

Run `php tests/database-prefix-smoke.php` and
`bash tests/database-prefix-package.sh` for parser and importer integration checks.
`python3 tests/database-prefix-real-db.py` additionally requires Docker and runs
an isolated MariaDB container to check actual import, preserved values and
recovery after a partial SQL failure. No shared database is used.

### Generated xSpeed request log

SSH relay collection and media verification exclude only `wp-content/uploads/xspeed/hits.log`, which xSpeed regenerates during normal requests. Other files in that directory remain transferred and verified, including missing or modified uploads. This rule does not apply to native provider ZIP import or exclude the xSpeed plugin itself. Retained protected SSH copies can use the current verifier through the application recheck workflow; no import or evidence rewrite is required.


### xCloud Full Local Backup adapter (0.1.16)

`archive-relay --provider=xcloud` accepts a transport ZIP with exactly the original
`files.tar.gz` and `database.sql`. These are a matched xCloud Full Local Backup
pair, packaged without modifying their bytes. The UI handles this packaging.
The adapter bounds gzip/TAR expansion, validates GNU long names/checksums, rejects
links and ambiguous roots, and exposes only WordPress content and SQL. The SQL
limit is 64 MiB. The original transport digest remains the verification basis.

The reviewed xCloud MU auto-login and cache drop-ins are excluded. The xSpeed
plugin is retained, with only its generated `uploads/xspeed/hits.log` omitted.
Custom database prefixes are inferred from SQL declarations and normalized by the
existing identifier parser before mutation; values are not substring-replaced.
The standard protected replacement/recovery/release/cleanup lifecycle applies.
Application admission stays separately gated pending owned deployment acceptance.


### Protected native GridPane archive relay

The protected archive relay accepts `--provider=gridpane` with an original
GridPane `.tar.gz` export containing `htdocs/`, a single `database-*` MyDumper
dump, and completed dump metadata. The bounded adapter stages a private view;
it does not extract archive paths directly or copy GridPane server credentials.
It rejects unsupported TAR types, unsafe/colliding paths, incomplete gzip,
missing table schemas/data chunks and unreviewed MU components. SQL is bounded
to 64 MiB. MyDumper `_binary` quoted strings retain independent content evidence;
SQL modes that change quote or escape interpretation remain refused.

Archive digest binding, protected destination checks, recovery snapshots,
release verification and cleanup use the existing archive relay lifecycle.
This engine capability alone does not enable a provider in the hosting panel.

### Recoverable first archive imports and bounded content verification (0.1.24)

Protected archive relay imports now take the same complete, verified destination
snapshot as replacements before copying files or importing SQL. Compatibility
checks enforce the existing 1 GiB snapshot bound and reserve transfer, extraction
and snapshot disk space. The importer and recovery share `restore.lock`;
`pending-rollback` binds an interrupted attempt and `current-rollback` is published
only after the importer succeeds. A protocol-bound attempt stopped before mutation
can return `destination_unchanged`; missing snapshot evidence after mutation stays
blocked. Earlier attempts without that protocol never infer an unchanged site.

A terminal pre-copy failure reports unchanged only after cleaning staging created
exclusively by that attempt. Existing retained directories are never overwritten
or removed by a later attempt. Lost allocation responses remain ambiguous.

Archive content verification reads the destination in 200-row keyset batches and
streams newline-delimited rows into the immutable archive comparison. It rejects
truncated, duplicated, out-of-order, missing or altered content; only additional
empty WordPress Quick Draft posts retain their existing exception. This removes
the destination's aggregate 64 MiB JSON cap without increasing the independent
64 MiB archive SQL or 100,000 selected-row safety bounds. A 20,000-post regression
whose destination JSON exceeds 64 MiB runs under a 256 MiB verifier memory limit.
These local tests do not certify deployment throughput or larger upload limits.

Source SSH script checks use a constant `bash -s` remote command. The collector and its framed response wrapper travel through standard input, preserving quoting through managed gateways. Host-key verification and complete response/status validation remain required. Binary transfer commands are unchanged.

Preflight normalization includes up to 200 relative `unknown_component_paths` alongside the total unknown count. These are an inventory, not a safety assessment; a shorter list must be shown as incomplete. Source files are not modified by enumeration.

WP Engine SSH normalization recognizes the exact Seamless Login, Cache, Update Source Selector and Security Auditor loader/directory paths already excluded by the ZIP policy. Each SSH path has a distinct rule for preflight and receipt verification. ManageWP `0-worker.php` is not classified as WP Engine code and remains outside the reviewed hosting rules.
