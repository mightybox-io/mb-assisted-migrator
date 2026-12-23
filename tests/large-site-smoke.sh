#!/usr/bin/env bash
# The steps that once cost a process per file: the media and content inventories
# of verification, and the merge of loose files (mightybox#4811).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mb-large-site-test.XXXXXX")"
trap 'chmod -R u+rwX "$T" && rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/site/wp-content/uploads/2024/05" "$T/site/wp-content/uploads/xspeed"

# `wp eval` runs the verification's own PHP against a stand-in database of more
# posts than one batch, with the site URL in them.
cat > "$T/fake-wp.php" <<'PHP'
<?php
define('ARRAY_A', 'ARRAY_A');
function fixture_posts(): array {
    $posts = [];
    for ($i = 1; $i <= 450; $i++) {
        $posts[$i * 3] = ['ID' => (string) ($i * 3), 'post_type' => $i % 2 ? 'post' : 'page', 'post_status' => 'publish',
            'post_name' => "p-$i", 'post_title' => "Títle \"$i\" é€", 'post_content' => "<a href=\"https://site.example.test/x/$i\">\u{1F600}</a>\n\\",
            'post_excerpt' => '', 'post_parent' => '0', 'menu_order' => (string) ($i % 7)];
    }
    return $posts;
}
function get_option($name) { return $name === 'home' ? 'https://site.example.test/' : 'https://site.example.test'; }
function get_post_stati($args) { return ['trash' => 'trash', 'auto-draft' => 'auto-draft']; }
class FakeWpdb {
    public $posts = 'wp_posts';
    public $last_error = '';
    public $queries = 0;
    public function prepare($sql, $args) {
        if (substr_count($sql, '%s') + substr_count($sql, '%d') !== count($args)) { exit(9); }
        return [$sql, $args];
    }
    public function get_results($query, $format) {
        $this->queries++;
        if ((getenv('FAKE_DB_ERROR') ?: '') !== '' && $this->queries > 1) { $this->last_error = 'gone away'; return []; }
        [, $args] = $query;
        $last = end($args);
        return array_values(array_slice(array_filter(fixture_posts(), static function ($p) use ($last) { return $p['ID'] > $last; }), 0, 200));
    }
    public function flush() {}
}
$wpdb = new FakeWpdb();
if (($argv[1] ?? '') === 'reference') {
    // What the engine hashed before: the normalized list `wp post list` returned.
    $rows = array_values(array_map(static function ($p) {
        foreach (['ID', 'post_parent', 'menu_order'] as $k) { $p[$k] = (int) $p[$k]; }
        return array_map(static function ($v) { return is_string($v) ? str_replace('https://site.example.test', '__MB_SITE_URL__', $v) : $v; }, $p);
    }, fixture_posts()));
    echo count($rows), ' ', hash('sha256', json_encode($rows, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR)), "\n";
    exit;
}
eval($argv[1]);
PHP
cat > "$T/bin/wp" <<WP
#!/usr/bin/env bash
case "\$*" in
  *mb-content*) exec php "$T/fake-wp.php" "\${@: -1}" ;;
  *'option get home'*|*'option get siteurl'*) echo https://site.example.test ;;
  *'post list '*) exit 1 ;;
  *'user list '*) echo 1 ;;
  *) exit 0 ;;
esac
WP
chmod +x "$T/bin/wp"
export PATH="$T/bin:$PATH"

uploads="$T/site/wp-content/uploads"
printf one > "$uploads/a.jpg"
printf two > "$uploads/sp ace.jpg"
printf three > "$uploads/back\\slash.jpg"
printf four > "$uploads/é€ #;*?[1].jpg"
printf five > "$uploads/2024/05/$(printf 'new\nline').jpg"
printf six > "$uploads/-dash.jpg"
printf log > "$uploads/xspeed/hits.log"
ln -s a.jpg "$uploads/link.jpg"

verify() { bash "$ROOT_DIR/lib/remote-verification.sh" source "$T/site"; }
value() { awk -F= -v key="$1" '$1 == key {print $2}' <<< "$output"; }

# The digest is the one the earlier process-per-file pipeline produced.
old_digest="$(find "$uploads" -type f ! -path "$uploads/xspeed/hits.log" -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' file; do
  printf '%s\0%s\0' "${file#"$uploads"/}" "$(sha256sum "$file" | awk '{print $1}')"
done | sha256sum | awk '{print $1}')"
output="$(verify)"
[[ "$(value media_count)" == 6 && "$(value media_sha256)" == "$old_digest" ]] || { echo 'Media digest changed' >&2; exit 1; }
[[ "$(value content_count) $(value content_sha256)" == "$(php "$T/fake-wp.php" reference)" ]] || { echo 'Content digest is wrong' >&2; exit 1; }

refuses() {
  if verify > "$T/refused.log" 2>&1; then echo "Verification accepted $1" >&2; exit 1; fi
  grep -q "$2" "$T/refused.log" || { cat "$T/refused.log" >&2; exit 1; }
}
FAKE_DB_ERROR=1 refuses 'a lost database' 'content inventory is unavailable'
if [[ "$(id -u)" -ne 0 ]]; then
  chmod 000 "$uploads/a.jpg"
  refuses 'an unreadable file' 'media inventory is unavailable'
  chmod 644 "$uploads/a.jpg"
  chmod 000 "$uploads/2024"
  refuses 'an unreadable directory' 'media inventory is unavailable'
  chmod 755 "$uploads/2024"
fi
# A file that vanished, or turned into a link or pipe, after it was listed.
for change in 'rm -f' 'mkfifo_over' 'link_over'; do
  cat > "$T/bin/sort" <<SORT
#!/usr/bin/env bash
$(command -v sort) "\$@"
if [[ "\$*" == -z ]]; then
  case '$change' in
    'rm -f') rm -f "$uploads/sp ace.jpg" ;;
    mkfifo_over) rm -f "$uploads/sp ace.jpg"; mkfifo "$uploads/sp ace.jpg" ;;
    link_over) rm -f "$uploads/sp ace.jpg"; ln -s a.jpg "$uploads/sp ace.jpg" ;;
  esac
fi
SORT
  chmod +x "$T/bin/sort"
  refuses "a file changed by $change" 'media inventory is unavailable'
  rm -f "$T/bin/sort" "$uploads/sp ace.jpg"
  printf two > "$uploads/sp ace.jpg"
done
rm -rf "$uploads"
output="$(verify)"
[[ "$(value media_count)" == 0 && "$(value media_sha256)" == "$(printf '' | sha256sum | awk '{print $1}')" ]]

# Loose files are merged in one copy, saved and recorded like any other.
mkdir -p "$T/src/uploads/2024" "$T/dst/uploads" "$T/rollback/files"
: > "$T/rollback/added-files"
for name in a.jpg '#hash.jpg' ';semi.jpg' 'sp ace.jpg' 'back\slash.jpg' '*star?[1].jpg' same.jpg replaced.jpg 2024/n.jpg kept.jpg; do
  printf new > "$T/src/uploads/$name"
done
printf new > "$T/dst/uploads/same.jpg"
printf old > "$T/dst/uploads/replaced.jpg"
ln -s replaced.jpg "$T/dst/uploads/kept.jpg"
chmod 700 "$T/src/uploads"
chmod 750 "$T/dst/uploads"
(
  source "$ROOT_DIR/lib/util.sh"
  source "$ROOT_DIR/lib/rollback.sh"
  source "$ROOT_DIR/lib/wp-content.sh"
  ROLLBACK_DIR="$T/rollback" DRY_RUN=0
  merge_wp_content_subdir "$T/src" "$T/dst" uploads
) > "$T/merge.log"
for name in a.jpg '#hash.jpg' ';semi.jpg' 'sp ace.jpg' 'back\slash.jpg' '*star?[1].jpg' same.jpg replaced.jpg 2024/n.jpg; do
  [[ "$(cat "$T/dst/uploads/$name")" == new ]] || { echo "Not merged: $name" >&2; exit 1; }
done
[[ -L "$T/dst/uploads/kept.jpg" && "$(stat -c %a "$T/dst/uploads")" == 750 ]]
[[ "$(cat "$T/rollback/files/wp-content/uploads/replaced.jpg")" == old ]]
added="$(tr '\0' '\n' < "$T/rollback/added-files" | LC_ALL=C sort)"
[[ "$added" == "$(printf 'wp-content/uploads/%s\n' 2024/n.jpg a.jpg '#hash.jpg' ';semi.jpg' 'sp ace.jpg' 'back\slash.jpg' '*star?[1].jpg' | LC_ALL=C sort)" ]]
[[ -z "$(find "$T/dst" -name '.mb-migrator-*')" ]]

printf 'large site smoke test passed\n'
