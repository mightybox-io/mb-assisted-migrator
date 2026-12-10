<?php

declare(strict_types=1);

namespace App\Services\Migrations\Archives;

use RuntimeException;
use Throwable;
use ZipArchive;

/**
 * Bounded view of Rocket's native ZIP containing a gzip SQL and USTAR home backup.
 * Never extracts TAR paths. Only WordPress content, version and SQL enter the view.
 * Callers must continue to bind verification to the ORIGINAL archive digest.
 */
final class RocketArchiveView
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
        $this->directory = sys_get_temp_dir().'/mb-rocket-'.bin2hex(random_bytes(16));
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
            $outer = new ZipArchive();
            if ($outer->open($path, ZipArchive::RDONLY | ZipArchive::CHECKCONS) !== true) {
                throw new RuntimeException('Invalid Rocket ZIP');
            }
            try {
                $expected = ['README.md', 'database_archive.sql.gz', 'homedir_files.tar.gz'];
                if ($outer->numFiles !== 3) {
                    throw new RuntimeException('Unexpected Rocket ZIP layout');
                }
                $names = [];
                for ($i = 0; $i < $outer->numFiles; $i++) {
                    $stat = $outer->statIndex($i);
                    if (! $stat || ! in_array($stat['name'], $expected, true) || isset($names[$stat['name']]) || $stat['encryption_method'] !== 0 || $stat['size'] > $maxBytes) {
                        throw new RuntimeException('Unexpected Rocket ZIP entry');
                    }
                    $outer->getExternalAttributesIndex($i, $os, $attributes);
                    $type = ($attributes >> 16) & 0170000;
                    if ($os === 3 && ! in_array($type, [0, 0100000], true)) {
                        throw new RuntimeException('Unsafe Rocket ZIP entry');
                    }
                    $names[$stat['name']] = true;
                }
                $sqlRemaining = min($maxBytes, 67108864);
                $sqlBudget = $sqlRemaining;
                $this->inflateEntry($outer, 'database_archive.sql.gz', $this->directory.'/database.sql', $sqlRemaining);
                $remaining = $maxBytes - ($sqlBudget - $sqlRemaining);
                $this->inflateEntry($outer, 'homedir_files.tar.gz', $this->directory.'/home.tar', $remaining);
            } finally {
                $outer->close();
            }
            $this->expandedBytes = $maxBytes - $remaining;
            $tar = $this->readTar($this->directory.'/home.tar', $maxEntries);
            $entries = $tar['entries'];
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

    private function inflateEntry(ZipArchive $outer, string $name, string $target, int &$remaining): void
    {
        $input = $outer->getStream($name);
        $output = fopen($target, 'xb');
        if (! $input || ! $output) {
            throw new RuntimeException('Cannot read nested archive');
        }
        chmod($target, 0600);
        $inflater = inflate_init(ZLIB_ENCODING_GZIP);
        $crc = hash_init('crc32b');
        $bytes = 0;
        $ended = false;
        try {
            while (! feof($input)) {
                // Small chunks bound a single inflater output before budget validation.
                $chunk = fread($input, 4096);
                if ($chunk === false) {
                    throw new RuntimeException('Cannot read nested archive');
                }
                if ($chunk === '') {
                    break;
                }
                if ($ended) {
                    throw new RuntimeException('Trailing gzip data');
                }
                hash_update($crc, $chunk);
                $bytes += strlen($chunk);
                $data = @inflate_add($inflater, $chunk, ZLIB_SYNC_FLUSH);
                if ($data === false || strlen($data) > $remaining) {
                    throw new RuntimeException('Invalid or oversized nested archive');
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
            $stat = $outer->statName($name);
            if (! $ended || $bytes !== $stat['size'] || hash_final($crc) !== sprintf('%08x', $stat['crc'])) {
                throw new RuntimeException('Incomplete nested archive');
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
        $aliases = [];
        $count = 0;
        try {
            while (true) {
                $header = fread($stream, 512);
                if (strlen($header) !== 512) {
                    throw new RuntimeException('Incomplete TAR');
                }
                if ($header === str_repeat("\0", 512)) {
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
                if (substr($header, 257, 8) !== "ustar\00000") {
                    throw new RuntimeException('Unsupported TAR format');
                }
                $checksum = self::number(substr($header, 148, 8));
                $checkHeader = substr_replace($header, str_repeat(' ', 8), 148, 8);
                if (array_sum(unpack('C*', $checkHeader)) !== $checksum) {
                    throw new RuntimeException('Invalid TAR checksum');
                }
                $name = rtrim(substr($header, 0, 100), "\0");
                $prefix = rtrim(substr($header, 345, 155), "\0");
                if ($prefix !== '') {
                    $name = $prefix.'/'.$name;
                }
                $name = rtrim($name, '/');
                if ($name === '' || preg_match('/[\x00-\x1f\x7f\\\\:]/', $name) || str_starts_with($name, '/') || preg_match('~(?:^|/)(?:\.|\.\.|)(?:/|$)~', $name)) {
                    throw new RuntimeException('Unsafe TAR path');
                }
                $key = strtolower($name);
                if (isset($seen[$key])) {
                    throw new RuntimeException('Duplicate TAR path');
                }
                $type = $header[156];
                $size = self::number(substr($header, 124, 12));
                if (! in_array($type, ["\0", '0', '5', '2'], true) || (! in_array($type, ["\0", '0'], true) && $size !== 0)) {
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
                if ($type === '2') {
                    $aliases[$name] = rtrim(substr($header, 157, 100), "\0");
                }
                if (in_array($type, ["\0", '0'], true)) {
                    $files[] = [$name, $offset, $size];
                    if (preg_match('~\A([^/]+)/public_html/wp-includes/version\.php\z~', $name, $m)) {
                        $roots[$m[1]] = true;
                    }
                }
            }
            if (count($roots) !== 1) {
                throw new RuntimeException('Expected one Rocket WordPress root');
            }
            $home = array_key_first($roots);
            foreach ($seen as $name => $type) {
                if ($name !== strtolower($home) && ! str_starts_with($name, strtolower($home).'/')) {
                    throw new RuntimeException('Unexpected TAR home');
                }
                // Check reverse ordering too: a child may precede its non-directory parent.
                $parent = dirname($name);
                while ($parent !== '.') {
                    if (isset($seen[$parent]) && $seen[$parent] !== '5') {
                        throw new RuntimeException('TAR path conflicts with file');
                    }
                    $parent = dirname($parent);
                }
            }
            foreach ($aliases as $name => $target) {
                if ($name !== $home.'/www' || $target !== 'public_html') {
                    throw new RuntimeException('Unsupported TAR link');
                }
            }
            $root = $home.'/public_html/';
            $selected = [];
            $hasContent = false;
            foreach ($files as [$name, $offset, $size]) {
                if (! str_starts_with($name, $root)) {
                    continue;
                }
                $relative = substr($name, strlen($root));
                if ($relative !== 'wp-includes/version.php' && ! str_starts_with($relative, 'wp-content/')) {
                    continue;
                }
                $hasContent = $hasContent || str_starts_with($relative, 'wp-content/');
                $selected[] = ['public/'.$relative, $offset, $size];
            }
            if (! $hasContent) {
                throw new RuntimeException('Rocket WordPress content missing');
            }
            $this->entryCount = $count + 1;

            return $selected;
        } finally {
            fclose($stream);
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
