#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# Execute the real WP-CLI exporter with a bounded database double, including
# the second page and a database failure after the first page.
cat > "$T/export.php" <<'PHP'
<?php
const ARRAY_A = 'ARRAY_A';
$wpdb = new class {
    public string $posts = 'wp_posts';
    public string $last_error = '';
    public int $last = 0;
    public int $calls = 0;
    public function prepare(string $sql, int $last): string {
        if (!str_contains($sql, 'LIMIT 200') || !str_contains($sql, 'ORDER BY ID ASC')) throw new RuntimeException('Unbounded query');
        $this->last = $last;
        return $sql;
    }
    public function get_results(string $sql, string $format): array {
        ++$this->calls;
        if (getenv('FAIL_SECOND') && $this->calls === 2) { $this->last_error = 'database disconnected'; return []; }
        $rows = [];
        for ($id = $this->last + 1; $id <= min(401, $this->last + 200); ++$id) $rows[] = ['ID' => $id, 'post_title' => 'Post '.$id];
        return $rows;
    }
    public function flush(): void {}
};
require $argv[1];
if ($wpdb->calls !== 3 || $wpdb->last !== 400) throw new RuntimeException('Pagination incomplete');
PHP
php "$T/export.php" "$ROOT_DIR/lib/archive-content-export.php" > "$T/export.ndjson"
[[ "$(wc -l < "$T/export.ndjson")" -eq 401 ]]
if FAIL_SECOND=1 php -d display_errors=stderr "$T/export.php" "$ROOT_DIR/lib/archive-content-export.php" > "$T/partial.ndjson" 2>/dev/null; then exit 1; fi
[[ "$(wc -l < "$T/partial.ndjson")" -eq 200 ]]
php "$ROOT_DIR/tests/archive-evidence-fixture.php" "$T"
sha="$(sha256sum "$T/backup.zip" | cut -d' ' -f1)"
for name in actual dashboard corrupt empty replaced-with-scratch scratch-ID scratch-post_content; do
  php -r 'foreach(json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR) as $row) echo json_encode($row,JSON_THROW_ON_ERROR),"\n";' "$T/$name.json" > "$T/$name.ndjson"
  if php "$ROOT_DIR/lib/archive-content.php" verify-stream "$T/backup.zip" "$sha" https://source.test https://destination.test < "$T/$name.ndjson" > "$T/result" 2>/dev/null; then
    [[ "$name" == actual || "$name" == dashboard ]] || { echo "Unexpected accepted content: $name" >&2; exit 1; }
  else
    [[ "$name" != actual && "$name" != dashboard ]] || exit 1
  fi
done
cat "$T/actual.ndjson" "$T/actual.ndjson" > "$T/duplicate.ndjson"
if php "$ROOT_DIR/lib/archive-content.php" verify-stream "$T/backup.zip" "$sha" https://source.test https://destination.test < "$T/duplicate.ndjson" 2>/dev/null; then exit 1; fi
php "$ROOT_DIR/tests/archive-large-content-fixture.php" "$T"
sha="$(sha256sum "$T/large.zip" | cut -d' ' -f1)"
php -d memory_limit=256M "$ROOT_DIR/lib/archive-content.php" verify-stream "$T/large.zip" "$sha" https://source.test https://destination.test < "$T/large.ndjson" > "$T/result"
grep -qx content_count=20000 "$T/result"
echo 'Streaming content verification passed for 20000 posts under 256 MiB PHP memory limit'
