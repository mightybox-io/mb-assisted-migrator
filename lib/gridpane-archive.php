<?php

declare(strict_types=1);

namespace App\Services\Migrations\Archives;

use RuntimeException;
use Throwable;
use ZipArchive;

/**
 * Bounded view of a native GridPane TAR.GZ export with MyDumper split SQL.
 * Never extracts TAR paths. Only WordPress content, version and SQL enter the view.
 * Callers must continue to bind verification to the ORIGINAL archive digest.
 */
final class GridpaneArchiveView
{
    public readonly ZipArchive $zip;

    public readonly int $expandedBytes;

    public readonly int $entryCount;

    private string $directory;

    private bool $opened = false;

    public function __construct(string $path, int $maxBytes = 26843545600, int $maxEntries = 100000)
    {
        if ($maxBytes < 1 || $maxEntries < 1) {
            throw new RuntimeException('Invalid archive budget');
        }
        $this->directory = sys_get_temp_dir().'/mb-gridpane-'.bin2hex(random_bytes(16));
        if (! mkdir($this->directory, 0700)) {
            throw new RuntimeException('Private archive staging unavailable');
        }
        $this->zip = new ZipArchive();
        try {
            // TAR plus canonical ZIP can coexist; leave headroom for the worker.
            $free = disk_free_space($this->directory);
            if ($free === false || $free < 134217728) {
                throw new RuntimeException('Archive staging capacity unavailable');
            }
            $maxBytes = min($maxBytes, (int) (($free - 134217728) / 3));
            $remaining = $maxBytes;
            $this->inflateArchive($path, $this->directory.'/home.tar', $remaining);
            $this->expandedBytes = $maxBytes - $remaining;
            $tar = $this->readTar($this->directory.'/home.tar', $maxEntries);
            $entries = $tar['entries'];
            $this->combineDatabase($tar['database']);
            $this->entryCount = $tar['count'];
            if ($this->zip->open($this->directory.'/view.zip', ZipArchive::CREATE | ZipArchive::EXCL) !== true) {
                throw new RuntimeException('Archive view unavailable');
            }
            $this->opened = true;
            if (! $this->zip->addFile($this->directory.'/database.sql', 'database.sql')) {
                throw new RuntimeException('Cannot stage database');
            }
            foreach ($entries as [$name, $offset, $size]) {
                // Zero-byte files need addFromString: addFile length=0 means whole file.
                $ok = $size === 0 ? $this->zip->addFromString($name, '') : $this->zip->addFile($this->directory.'/home.tar', $name, $offset, $size);
                if (! $ok || ! $this->zip->setCompressionName($name, ZipArchive::CM_STORE)) {
                    throw new RuntimeException('Cannot stage archive entry');
                }
            }
            if (! $this->zip->close()) {
                throw new RuntimeException('Cannot finish archive view');
            }
            $this->opened = false;
            if ($this->zip->open($this->directory.'/view.zip', ZipArchive::RDONLY) !== true) {
                throw new RuntimeException('Cannot read archive view');
            }
            $this->opened = true;
        } catch (Throwable $e) {
            $this->close();
            throw $e;
        }
    }

    private function inflateArchive(string $path, string $target, int &$remaining): void
    {
        $input = fopen($path, 'rb');
        $output = fopen($target, 'xb');
        if (! $input || ! $output) {
            throw new RuntimeException('Cannot stage GridPane archive');
        }
        chmod($target, 0600);
        $inflater = inflate_init(ZLIB_ENCODING_GZIP);
        $bytes = 0;
        $ended = false;
        try {
            while (! feof($input)) {
                $chunk = fread($input, 4096);
                if ($chunk === false) {
                    throw new RuntimeException('Cannot read archive');
                }
                if ($chunk === '') {
                    break;
                }
                if ($ended) {
                    throw new RuntimeException('Trailing gzip data');
                }
                $bytes += strlen($chunk);
                $data = @inflate_add($inflater, $chunk, ZLIB_SYNC_FLUSH);
                if ($data === false || strlen($data) > $remaining) {
                    throw new RuntimeException('Invalid or oversized archive');
                }
                $remaining -= strlen($data);
                if (fwrite($output, $data) !== strlen($data)) {
                    throw new RuntimeException('Archive staging write failed');
                }
                $ended = inflate_get_status($inflater) === ZLIB_STREAM_END;
                if ($ended && inflate_get_read_len($inflater) !== $bytes) {
                    throw new RuntimeException('Trailing gzip data');
                }
            }
            if (! $ended) {
                throw new RuntimeException('Incomplete gzip stream');
            }
        } finally {
            fclose($input);
            fclose($output);
        }
    }

    private static function number(string $field): int
    {
        $field = trim($field, " \0");
        if (! preg_match('/\A[0-7]{1,12}\z/', $field)) {
            throw new RuntimeException('Unsupported TAR number');
        }

        return intval($field, 8);
    }

    private function readTar(string $path, int $maxEntries): array
    {
        $stream = fopen($path, 'rb');
        if (! $stream) {
            throw new RuntimeException('Cannot read TAR');
        }
        $length = filesize($path);
        $seen = [];
        $files = [];
        $roots = [];
        $count = 0;
        $longName = null;
        try {
            while (true) {
                $header = fread($stream, 512);
                if (strlen($header) !== 512) {
                    throw new RuntimeException('Incomplete TAR');
                }
                if ($header === str_repeat("\0", 512)) {
                    if ($longName !== null) {
                        throw new RuntimeException('Orphan GNU long name');
                    }
                    if (fread($stream, 512) !== $header) {
                        throw new RuntimeException('Incomplete TAR terminator');
                    }
                    while (! feof($stream)) {
                        if (trim(fread($stream, 8192), "\0") !== '') {
                            throw new RuntimeException('Trailing TAR data');
                        }
                    }
                    if ($length % 512 !== 0) {
                        throw new RuntimeException('Incomplete TAR padding');
                    }
                    break;
                }
                if (++$count > $maxEntries) {
                    throw new RuntimeException('Too many TAR entries');
                }
                if (! in_array(substr($header, 257, 8), ["ustar\00000", "ustar  \0"], true)) {
                    throw new RuntimeException('Unsupported TAR format');
                }
                $checksum = self::number(substr($header, 148, 8));
                $checkHeader = substr_replace($header, str_repeat(' ', 8), 148, 8);
                if (array_sum(unpack('C*', $checkHeader)) !== $checksum) {
                    throw new RuntimeException('Invalid TAR checksum');
                }
                if ($header[156] === 'L') {
                    if ($longName !== null || rtrim(substr($header, 0, 100), "\0") !== '././@LongLink') {
                        throw new RuntimeException('Invalid GNU long name');
                    }
                    $size = self::number(substr($header, 124, 12));
                    if ($size < 2 || $size > 4096) {
                        throw new RuntimeException('Oversized GNU long name');
                    }
                    $data = fread($stream, (int) (ceil($size / 512) * 512));
                    if (strlen($data) !== (int) (ceil($size / 512) * 512) || $data[$size - 1] !== "\0" || trim(substr($data, $size), "\0") !== '') {
                        throw new RuntimeException('Invalid GNU long name');
                    }
                    $longName = substr($data, 0, $size - 1);

                    continue;
                }
                $name = $longName ?? rtrim(substr($header, 0, 100), "\0");
                $longName = null;
                $prefix = substr($header, 257, 8) === "ustar\00000" ? rtrim(substr($header, 345, 155), "\0") : '';
                if ($prefix !== '') {
                    $name = $prefix.'/'.$name;
                }
                $name = rtrim($name, '/');
                while (str_starts_with($name, './')) {
                    $name = substr($name, 2);
                }
                if ($name === '.' && $header[156] === '5' && self::number(substr($header, 124, 12)) === 0) {
                    continue;
                }
                if ($name === '' || preg_match('/[\x00-\x1f\x7f\\\\:]/', $name) || str_starts_with($name, '/') || preg_match('~(?:^|/)(?:\.|\.\.|)(?:/|$)~', $name)) {
                    throw new RuntimeException('Unsafe TAR path');
                }
                $key = strtolower($name);
                if (isset($seen[$key])) {
                    throw new RuntimeException('Duplicate TAR path');
                }
                $type = $header[156];
                $size = self::number(substr($header, 124, 12));
                if (! in_array($type, ["\0", '0', '5'], true) || (! in_array($type, ["\0", '0'], true) && $size !== 0)) {
                    throw new RuntimeException('Unsupported TAR entry');
                }
                foreach (explode('/', $key) as $part) {
                    $parent = isset($parent) ? $parent.'/'.$part : $part;
                    if (isset($seen[$parent]) && $seen[$parent] !== '5') {
                        throw new RuntimeException('TAR path conflicts with file');
                    }
                }
                unset($parent);
                $seen[$key] = $type;
                $offset = ftell($stream);
                $padded = (int) (ceil($size / 512) * 512);
                if ($padded > $length - $offset || fseek($stream, $padded, SEEK_CUR) !== 0) {
                    throw new RuntimeException('Incomplete TAR entry');
                }
                if (in_array($type, ["\0", '0'], true)) {
                    $files[] = [$name, $offset, $size];
                    if (preg_match('~\A([^/]+)/wp-includes/version\.php\z~', $name, $m)) {
                        $roots[$m[1]] = true;
                    }
                }
            }
            if (count($roots) !== 1) {
                throw new RuntimeException('Expected one GridPane WordPress root');
            }
            $home = array_key_first($roots);
            if ($home !== 'htdocs') {
                throw new RuntimeException('GridPane htdocs root missing');
            }
            $database = [];
            $databaseRoots = [];
            foreach ($files as [$name, $offset, $size]) {
                if (preg_match('~\Adatabase-[0-9]+/.+/~', $name)) {
                    throw new RuntimeException('Nested database layout');
                }
                if (preg_match('~\A(database-[0-9]+)/([^/]+)\z~', $name, $m)) {
                    $databaseRoots[$m[1]] = true;
                    $database[$m[2]] = [$offset, $size];
                }
            }
            if (count($databaseRoots) !== 1) {
                throw new RuntimeException('Expected one GridPane database');
            }
            foreach ($seen as $name => $type) {
                $first = explode('/', $name)[0];
                if ($first !== 'htdocs' && ! isset($databaseRoots[$first])
                    && ! preg_match('~\A[a-z0-9._-]+-archived-assets\z~', $first)
                    && ! in_array($name, ['gridpane-backup-export.readme', 'backup.dump.dir', 'table.prefix'], true)) {
                    throw new RuntimeException('Unexpected GridPane archive root');
                }
                $parent = dirname($name);
                while ($parent !== '.') {
                    if (isset($seen[$parent]) && $seen[$parent] !== '5') {
                        throw new RuntimeException('TAR path conflicts with file');
                    }
                    $parent = dirname($parent);
                }
            }
            $root = $home.'/';
            $selected = [];
            $hasContent = false;
            foreach ($files as [$name, $offset, $size]) {
                if (! str_starts_with($name, $root)) {
                    continue;
                }
                $relative = substr($name, strlen($root));
                // Generated request telemetry changes while the destination is verified.
                if ($relative !== 'wp-includes/version.php' && ! str_starts_with($relative, 'wp-content/')) {
                    continue;
                }
                $hasContent = $hasContent || str_starts_with($relative, 'wp-content/');
                $selected[] = ['public/'.$relative, $offset, $size];
            }
            if (! $hasContent) {
                throw new RuntimeException('GridPane WordPress content missing');
            }

            return ['entries' => $selected, 'count' => $count + 1, 'database' => $database];
        } finally {
            fclose($stream);
        }
    }

    private function combineDatabase(array $entries): void
    {
        $stream = fopen($this->directory.'/home.tar', 'rb');
        if (! $stream) {
            throw new RuntimeException('Database archive unavailable');
        }
        $budget = 67108864;
        $read = static function (string $name) use ($stream, $entries, &$budget): string {
            if (! isset($entries[$name])) {
                throw new RuntimeException('Missing database metadata');
            }
            [$offset, $size] = $entries[$name];
            if ($size > $budget || fseek($stream, $offset) !== 0) {
                throw new RuntimeException('Database budget exceeded');
            }
            $budget -= $size;
            $data = $size === 0 ? '' : stream_get_contents($stream, $size);
            if ($data === false || strlen($data) !== $size) {
                throw new RuntimeException('Incomplete database file');
            }

            return $data;
        };
        $output = null;
        try {
            $version = $read('.gp-dump-version');
            if (! str_contains($version, "gp_dump_key_version=2\n") || ! str_contains($version, "mydumper_generation=1\n")) {
                throw new RuntimeException('Unsupported GridPane dump version');
            }
            $metadata = $read('metadata');
            if (! preg_match('/^# Finished dump at: .+$/m', $metadata)) {
                throw new RuntimeException('Incomplete GridPane database dump');
            }
            $schemas = [];
            $data = [];
            $databases = [];
            foreach ($entries as $name => $_) {
                if (in_array($name, ['metadata', '.gp-dump-version'], true)) {
                    continue;
                }
                if (preg_match('/\A([A-Za-z0-9_]+)-schema-create\.sql\z/', $name, $m)) {
                    $databases[$m[1]] = true;

                    continue;
                }
                if (preg_match('/\A([A-Za-z0-9_]+)\.([A-Za-z0-9_]+)-schema\.sql\z/', $name, $m)) {
                    $databases[$m[1]] = true;
                    $schemas[$m[2]] = $name;

                    continue;
                }
                if (preg_match('/\A([A-Za-z0-9_]+)\.([A-Za-z0-9_]+)\.([0-9]{5})\.sql\z/', $name, $m)) {
                    $databases[$m[1]] = true;
                    $data[$m[2]][(int) $m[3]] = $name;

                    continue;
                }
                throw new RuntimeException('Unsupported MyDumper database file');
            }
            if (count($databases) !== 1 || $schemas === []) {
                throw new RuntimeException('Ambiguous GridPane database');
            }
            $database = array_key_first($databases);
            preg_match_all('/^\[`([^`]+)`\.`([^`]+)`\]$/m', $metadata, $declared, PREG_SET_ORDER);
            $declaredTables = [];
            foreach ($declared as $row) {
                if ($row[1] !== $database || isset($declaredTables[$row[2]])) {
                    throw new RuntimeException('Ambiguous table metadata');
                }
                $declaredTables[$row[2]] = true;
            }
            if (array_diff_key($declaredTables, $schemas) || array_diff_key($schemas, $declaredTables)) {
                throw new RuntimeException('Incomplete schema set');
            }
            if (array_diff(array_keys($data), array_keys($schemas))) {
                throw new RuntimeException('Data without schema');
            }
            $output = fopen($this->directory.'/database.sql', 'xb');
            if (! $output) {
                throw new RuntimeException('Cannot stage combined database');
            }
            chmod($this->directory.'/database.sql', 0600);
            $write = static function (string $text) use ($output): void {
                if (fwrite($output, $text) !== strlen($text)) {
                    throw new RuntimeException('Database staging write failed');
                }
            };
            ksort($schemas, SORT_STRING);
            foreach ($schemas as $table => $name) {
                $section = '[`'.$database.'`.`'.$table.'`]';
                if (! preg_match('/'.preg_quote($section, '/').'\s+real_table_name='.preg_quote($table, '/').'\s+rows\s*=\s*([0-9]+)\s/', $metadata, $m)) {
                    throw new RuntimeException('Missing MyDumper table metadata');
                }
                if ((int) $m[1] > 0 && empty($data[$table])) {
                    throw new RuntimeException('Missing table data');
                }
                $sql = $read($name);
                if (! preg_match('/^CREATE TABLE `'.preg_quote($table, '/').'`\s*\(/m', $sql)) {
                    throw new RuntimeException('Schema identity mismatch');
                }
                $write('DROP TABLE IF EXISTS `'.$table."`;\n".$sql."\n");
            }
            ksort($data, SORT_STRING);
            foreach ($data as $table => $chunks) {
                ksort($chunks, SORT_NUMERIC);
                if (array_keys($chunks) !== range(0, count($chunks) - 1)) {
                    throw new RuntimeException('Missing database chunk');
                }
                foreach ($chunks as $name) {
                    $sql = $read($name);
                    if (! preg_match('/^INSERT INTO `'.preg_quote($table, '/').'`(?:\s|\()/m', $sql)) {
                        throw new RuntimeException('Data identity mismatch');
                    }
                    $write($sql."\n");
                }
            }
        } finally {
            if (is_resource($output)) {
                fclose($output);
            } fclose($stream);
        }
    }

    public function close(): void
    {
        if ($this->opened) {
            $this->zip->close();
            $this->opened = false;
        }
        foreach (['view.zip', 'database.sql', 'home.tar'] as $file) {
            if (is_file($this->directory.'/'.$file)) {
                unlink($this->directory.'/'.$file);
            }
        }
        if (is_dir($this->directory)) {
            rmdir($this->directory);
        }
    }

    public function __destruct()
    {
        $this->close();
    }
}
