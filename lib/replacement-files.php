<?php
declare(strict_types=1);
// Stable inventory of the private snapshot. Never follow managed symlinks.
$root = realpath($argv[1] ?? '') ?: throw new RuntimeException('Snapshot unavailable');
$items = [];
$bytes = 0;
$sizeOnly = ($argv[2] ?? '') === '--bytes';
$walk = function (string $directory) use (&$walk, &$items, &$bytes, $sizeOnly, $root): void {
    foreach (new DirectoryIterator($directory) as $entry) {
        if ($entry->isDot()) continue;
        $path = $entry->getPathname();
        $relative = substr($path, strlen($root) + 1);
        if ($entry->isLink()) $items[$relative] = ['link', readlink($path)];
        elseif ($entry->isDir()) { $items[$relative] = ['directory', $entry->getPerms() & 0777]; $walk($path); }
        elseif ($entry->isFile()) {
            $bytes += $entry->getSize();
            if (!$sizeOnly) $items[$relative] = ['file', hash_file('sha256', $path), $entry->getPerms() & 0777];
        }
        else throw new RuntimeException('Unsupported snapshot entry');
    }
};
$walk($root);
if ($sizeOnly) { echo $bytes, "\n"; exit; }
ksort($items, SORT_STRING);
echo json_encode($items, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES), "\n";
