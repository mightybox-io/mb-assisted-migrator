<?php

declare(strict_types=1);

/** Explicit provider layout, shared by extraction and independent evidence readers. */
function providerZipLayout(ZipArchive $zip, string $provider): array
{
    if (!in_array($provider, ['wpengine', 'kinsta'], true)) throw new RuntimeException('Unsupported archive provider');
    $names = []; $sql = [];
    for ($i = 0; $i < $zip->numFiles; $i++) {
        $name = $zip->getNameIndex($i);
        $names[$name] = true;
        if ($provider === 'kinsta' ? preg_match('~\A[^/]+\.sql\z~i', $name) : preg_match('~\A(.*)wp-content/mysql\.sql\z~', $name)) $sql[] = $name;
    }
    if (count($sql) !== 1) throw new RuntimeException('Expected one provider database export');
    if ($provider === 'kinsta') {
        if (!isset($names['public/wp-config.php'], $names['public/wp-includes/version.php'])) throw new RuntimeException('Kinsta public directory unavailable');
        foreach (array_keys($names) as $name) if (preg_match('~(?:^|/)wp-content/mysql\.sql\z~', $name)) throw new RuntimeException('Ambiguous provider layout');
        $root = 'public/';
    } else $root = substr($sql[0], 0, -strlen('wp-content/mysql.sql'));
    return ['root' => $root, 'sql' => $sql[0], 'profile' => $provider === 'kinsta' ? 'kinsta-v1' : 'wp-engine-v1'];
}
