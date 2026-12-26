<?php

declare(strict_types=1);

/** Explicit provider layout, shared by extraction and independent evidence readers. */
function providerZipLayout(ZipArchive $zip, string $provider): array
{
    if (!in_array($provider, ['wpengine', 'kinsta', 'rocket', 'xcloud', 'gridpane'], true)) throw new RuntimeException('Unsupported archive provider');
    if (in_array($provider, ['rocket', 'xcloud', 'gridpane'], true)) {
        foreach (['database.sql', 'public/wp-includes/version.php'] as $required) if ($zip->locateName($required) === false) throw new RuntimeException('Rocket layout unavailable');
        return ['root' => 'public/', 'sql' => 'database.sql', 'profile' => match ($provider) { 'gridpane' => 'gridpane-v1', 'xcloud' => 'xcloud-v1', default => 'rocket-net-v1' }];
    }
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

/** Retain the view owner until all ZipArchive reads have finished. */
function providerArchiveOpen(string $path, string $provider): array
{
    if ($provider === 'gridpane') {
        require_once __DIR__.'/gridpane-archive.php';
        $view = new \App\Services\Migrations\Archives\GridpaneArchiveView($path);
        return [$view->zip, $view];
    }
    if ($provider === 'xcloud') {
        require_once __DIR__.'/xcloud-archive.php';
        $view = new \App\Services\Migrations\Archives\XcloudArchiveView($path);
        return [$view->zip, $view];
    }
    if ($provider === 'rocket') {
        require_once __DIR__.'/rocket-archive.php';
        $view = new \App\Services\Migrations\Archives\RocketArchiveView($path);
        return [$view->zip, $view];
    }
    $zip = new ZipArchive();
    if ($zip->open($path, ZipArchive::RDONLY) !== true) throw new RuntimeException('Cannot open backup ZIP');
    return [$zip, null];
}
