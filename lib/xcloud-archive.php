<?php

declare(strict_types=1);

namespace App\Services\Migrations\Archives;

use RuntimeException;
use Throwable;
use ZipArchive;

/**
 * Bounded view of xCloud transport ZIP containing unchanged SQL and GNU/USTAR files backup.
 * Never extracts TAR paths. Only WordPress content, version and SQL enter the view.
 * Callers must continue to bind verification to the ORIGINAL archive digest.
 */
final class XcloudArchiveView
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
        $this->directory = sys_get_temp_dir().'/mb-xcloud-'.bin2hex(random_bytes(16));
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
                throw new RuntimeException('Invalid xCloud ZIP');
            }
            try {
                $expected = ['database.sql', 'files.tar.gz'];
                if ($outer->numFiles !== 2) {
                    throw new RuntimeException('Unexpected xCloud ZIP layout');
                }
                $names = [];
                for ($i = 0; $i < $outer->numFiles; $i++) {
                    $stat = $outer->statIndex($i);
                    if (! $stat || ! in_array($stat['name'], $expected, true) || isset($names[$stat['name']]) || $stat['encryption_method'] !== 0 || $stat['size'] > $maxBytes) {
                        throw new RuntimeException('Unexpected xCloud ZIP entry');
                    }
                    $outer->getExternalAttributesIndex($i, $os, $attributes);
                    $type = ($attributes >> 16) & 0170000;
                    if ($os === 3 && ! in_array($type, [0, 0100000], true)) {
                        throw new RuntimeException('Unsafe xCloud ZIP entry');
                    }
                    $names[$stat['name']] = true;
                }
                $sqlRemaining = min($maxBytes, 67108864);
                $sqlBudget = $sqlRemaining;
                $this->inflateEntry($outer, 'database.sql', $this->directory.'/database.sql', $sqlRemaining, false);
                $remaining = $maxBytes - ($sqlBudget - $sqlRemaining);
                $this->inflateEntry($outer, 'files.tar.gz', $this->directory.'/home.tar', $remaining);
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

    private function inflateEntry(ZipArchive $outer, string $name, string $target, int &$remaining, bool $gzip = true): void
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
                $data = $gzip ? @inflate_add($inflater, $chunk, ZLIB_SYNC_FLUSH) : $chunk;
                if ($data === false || strlen($data) > $remaining) {
                    throw new RuntimeException('Invalid or oversized nested archive');
                }
                $remaining -= strlen($data);
                if (fwrite($output, $data) !== strlen($data)) {
                    throw new RuntimeException('Archive staging write failed');
                }
                $ended = $gzip && inflate_get_status($inflater) === ZLIB_STREAM_END;
                if ($ended && inflate_get_read_len($inflater) !== $bytes) {
                    throw new RuntimeException('Trailing gzip data');
                }
            }
            $stat = $outer->statName($name);
            if (($gzip && ! $ended) || $bytes !== $stat['size'] || hash_final($crc) !== sprintf('%08x', $stat['crc'])) {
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
                        throw new RuntimeException("Orphan GNU long name");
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
                $prefix = substr($header, 257, 8) === "ustar\00000" ? rtrim(substr($header, 345, 155), "\0") : "";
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
                throw new RuntimeException('Expected one xCloud WordPress root');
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
            $root = $home.'/';
            $selected = [];
            $hasContent = false;
            foreach ($files as [$name, $offset, $size]) {
                if (! str_starts_with($name, $root)) {
                    continue;
                }
                $relative = substr($name, strlen($root));
                // Generated request telemetry changes while the destination is verified.
                if ($relative === 'wp-content/uploads/xspeed/hits.log') {
                    continue;
                }
                if ($relative !== 'wp-includes/version.php' && ! str_starts_with($relative, 'wp-content/')) {
                    continue;
                }
                $hasContent = $hasContent || str_starts_with($relative, 'wp-content/');
                $selected[] = ['public/'.$relative, $offset, $size];
            }
            if (! $hasContent) {
                throw new RuntimeException('xCloud WordPress content missing');
            }
            return ['entries' => $selected, 'count' => $count + 1];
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
