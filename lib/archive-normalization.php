<?php

declare(strict_types=1);
require_once __DIR__.'/provider-zip-layout.php';
try {
    if (!in_array($argc, [3, 4], true)) {
        throw new RuntimeException;
    }
    if (! hash_equals($argv[2], hash_file('sha256', $argv[1]))) {
        throw new RuntimeException;
    }
    $provider = $argv[3] ?? 'wpengine';
    [$zip, $archiveView] = providerArchiveOpen($argv[1], $provider);
    $layout = providerZipLayout($zip, $provider);
    $catalog = json_decode(file_get_contents(__DIR__.(match ($provider) { 'gridpane' => '/gridpane-archive-rules.json', 'xcloud' => '/xcloud-archive-rules.json', 'kinsta' => '/kinsta-archive-rules.json', 'rocket' => '/rocket-archive-rules.json', default => '/wp-engine-archive-rules.json' })), true, 512, JSON_THROW_ON_ERROR);
    $names = [];
    for ($i = 0; $i < $zip->numFiles; $i++) $names[] = $zip->getNameIndex($i);
    $roots = [$layout['root']];
    $rules = [];
    foreach ($names as $name) {
        if (substr($name, -1) === '/') {
            continue;
        }
        $prefix = $roots[0].'wp-content/';
        if (! str_starts_with($name, $prefix)) {
            continue;
        }
        $relative = substr($name, strlen($prefix));
        $known = false;
        foreach ($catalog as $path => $id) {
            if ($relative === $path || (! str_ends_with($path, '.php') && str_starts_with($relative, $path.'/'))) {
                $rules[$id] = true;
                $known = true;
                break;
            }
        }
        if (! $known && (str_starts_with($relative, 'mu-plugins/')
            || in_array($relative, ['db.php', 'sunrise.php', 'object-cache.php', 'advanced-cache.php', 'maintenance.php', 'db-error.php', 'install.php', 'php-error.php', 'fatal-error-handler.php'], true)
            || preg_match('~\Aplugins/[^/]*redis[^/]*object[^/]*cache[^/]*(?:/|$)~', $relative))) {
            throw new RuntimeException;
        }
    }
    ksort($rules, SORT_STRING);
    echo json_encode(['profile_id' => $layout['profile'], 'unknown_components_count' => 0, 'rules' => array_map(static fn ($id) => ['rule_id' => $id, 'outcome' => 'excluded_from_source'], array_keys($rules))], JSON_THROW_ON_ERROR)."\n";
} catch (Throwable $e) {
    fwrite(STDERR, "Archive normalization requires review; unknown components are blocked\n");
    exit(1);
}
