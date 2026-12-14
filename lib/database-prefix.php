<?php
/** Normalize dump table identifiers, never replace substrings in stored values. */
declare(strict_types=1);

function prefixStatements(string $path): Generator
{
    $in = fopen($path, 'rb');
    if ($in === false) throw new RuntimeException('Cannot read database dump');
    $statement = ''; $state = ''; $escape = false;
    try {
        $pending = '';
        while (!feof($in)) {
            $chunk = fread($in, 65536);
            if ($chunk === false) throw new RuntimeException('Cannot read database dump');
            $line = $pending.$chunk;
            $length = strlen($line);
            $limit = feof($in) ? $length : max(0, $length - 2);
            for ($i = 0; $i < $limit; $i++) {
                $c = $line[$i]; $next = $line[$i + 1] ?? '';
                $statement .= $c;
                if (strlen($statement) > 67108864) throw new RuntimeException('SQL statement exceeds 64 MiB normalization limit');
                if ($state === 'line') { if ($c === "\n") $state = ''; continue; }
                if ($state === 'comment') {
                    if ($c === '*' && $next === '/') { $statement .= '/'; $i++; $state = ''; }
                    continue;
                }
                if ($state !== '') {
                    if ($escape) { $escape = false; continue; }
                    if ($c === '\\') { $escape = true; continue; }
                    if ($c === $state) $state = '';
                    continue;
                }
                if ($c === "'" || $c === '"' || $c === '`') { $state = $c; continue; }
                if ($c === '#' || ($c === '-' && $next === '-' && ctype_space($line[$i + 2] ?? ' '))) { $state = 'line'; continue; }
                if ($c === '/' && $next === '*') { $statement .= '*'; $i++; $state = 'comment'; continue; }
                if ($c === ';') { yield $statement; $statement = ''; }
            }
            $pending = substr($line, $i);
        }
        if ($state !== '' && $state !== 'line') throw new RuntimeException('Unterminated SQL token');
        if (trim($statement) !== '') yield $statement;
    } finally { fclose($in); }
}

/** Tokens carry source offsets so literals and formatting remain byte-identical. */
function prefixTokens(string $sql): array
{
    $tokens = []; $n = strlen($sql);
    for ($i = 0; $i < $n;) {
        $c = $sql[$i];
        if (ctype_space($c)) { $i++; continue; }
        if ($c === '#' || (substr($sql, $i, 2) === '--' && ctype_space($sql[$i + 2] ?? ' '))) { $i = ($end = strpos($sql, "\n", $i)) === false ? $n : $end + 1; continue; }
        if (substr($sql, $i, 2) === '/*') {
            $end = strpos($sql, '*/', $i + 2);
            if ($end === false) throw new RuntimeException('Unterminated SQL comment');
            if (preg_match('/\A\/\*![0-9]*\s*/', substr($sql, $i, min(32, $n - $i)), $m)) {
                $start = $i + strlen($m[0]);
                foreach (prefixTokens(substr($sql, $start, $end - $start)) as $token) { $token[1] += $start; $tokens[] = $token; }
            }
            $i = $end + 2; continue;
        }
        $start = $i;
        if ($c === "'" || $c === '"' || $c === '`') {
            $i++;
            while ($i < $n) {
                if ($sql[$i] === '\\') { $i += 2; continue; }
                if ($sql[$i] === $c) {
                    if (($sql[$i + 1] ?? '') === $c) { $i += 2; continue; }
                    $i++; break;
                }
                $i++;
            }
            $raw = substr($sql, $start, $i - $start);
            $tokens[] = [$c === '`' ? substr($raw, 1, -1) : '', $start, $i - $start, $c === '`' ? 'id' : 'value'];
        } elseif (ctype_alnum($c) || $c === '_') {
            $i += strspn($sql, 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$', $i);
            $tokens[] = [substr($sql, $start, $i - $start), $start, $i - $start, 'word'];
        } else { $tokens[] = [$c, $i, 1, 'symbol']; $i++; }
    }
    return $tokens;
}

function prefixTablePositions(array $t): array
{
    if ($t === [] || $t[0][0] === ';') return [];
    $word = static fn(int $i): string => strtoupper($t[$i][0] ?? '');
    $first = $word(0); $positions = [];
    foreach ($t as $i => $token) {
        if ($token[0] === ';' && $i !== count($t) - 1) throw new RuntimeException('Embedded executable SQL statements are unsupported');
    }
    if ($first === 'SET') {
        foreach ($t as $token) if ($token[3] === 'word' && in_array(strtoupper($token[0]), ['PREPARE','EXECUTE'], true)) throw new RuntimeException('Dynamic SQL is unsupported');
    }
    if ($first === 'CREATE' && $word(1) === 'TABLE') {
        $positions[] = $word(2) === 'IF' ? 5 : 2;
        foreach ($t as $i => $token) if ($token[3] === 'word' && strtoupper($token[0]) === 'REFERENCES') $positions[] = $i + 1;
    } elseif ($first === 'DROP' && $word(1) === 'TABLE') {
        $positions[] = $word(2) === 'IF' ? 4 : 2;
        // A single dump statement per table is required for bounded rewriting.
        foreach ($t as $token) if ($token[0] === ',') throw new RuntimeException('Multi-table DROP is unsupported');
    } elseif (($first === 'INSERT' || $first === 'REPLACE') && $word(1) === 'INTO') {
        $positions[] = 2;
    } elseif ($first === 'ALTER' && $word(1) === 'TABLE') {
        if ($word(3) !== 'ENABLE' && $word(3) !== 'DISABLE') throw new RuntimeException('Only dump key toggles are supported');
        $positions[] = 2;
    } elseif ($first === 'LOCK' && $word(1) === 'TABLES') {
        $positions[] = 2;
        foreach ($t as $i => $token) if ($token[0] === ',') $positions[] = $i + 1;
    } elseif (!in_array($first, ['SET', 'UNLOCK', 'START', 'COMMIT'], true)) {
        throw new RuntimeException('Unsupported SQL statement for prefix normalization');
    }
    foreach ($positions as $i) {
        if (!isset($t[$i]) || !in_array($t[$i][3], ['id', 'word'], true)
            || !preg_match('/\A[A-Za-z0-9_]{1,64}\z/D', $t[$i][0]) || ($t[$i + 1][0] ?? '') === '.') {
            throw new RuntimeException('Unsupported table identifier');
        }
    }
    return $positions;
}

function normalizeDatabasePrefix(string $input, string $output, string $source, string $target): void
{
    foreach ([$source, $target] as $prefix) if (!preg_match('/\A[A-Za-z0-9_]{1,40}\z/D', $prefix)) throw new RuntimeException('Invalid database prefix');
    if ($source === $target) throw new RuntimeException('Normalization requires different prefixes');
    if (file_exists($output) || is_link($output)) throw new RuntimeException('Normalization output already exists');
    $map = [];
    foreach (prefixStatements($input) as $statement) {
        $tokens = prefixTokens($statement); $positions = prefixTablePositions($tokens);
        if (strtoupper($tokens[0][0] ?? '') === 'SET' && preg_match('/NO_BACKSLASH_ESCAPES|ANSI_QUOTES/i', $statement)) throw new RuntimeException('Unsupported SQL quoting mode');
        if (strtoupper($tokens[0][0] ?? '') !== 'CREATE') continue;
        $name = $tokens[$positions[0]][0];
        if (!str_starts_with($name, $source) || strlen($name) <= strlen($source)) throw new RuntimeException('Dump contains tables outside the source prefix');
        $new = $target.substr($name, strlen($source));
        if (strlen($new) > 64 || isset($map[$name]) || in_array(strtolower($new), array_map('strtolower', $map), true)) throw new RuntimeException('Duplicate or invalid normalized table name');
        $map[$name] = $new;
    }
    foreach (['commentmeta','comments','links','options','postmeta','posts','term_relationships','term_taxonomy','termmeta','terms','usermeta','users'] as $suffix) {
        if (!isset($map[$source.$suffix])) throw new RuntimeException('Incomplete single-site WordPress schema');
    }
    if (isset($map[$source.'blogs']) || isset($map[$source.'sitemeta'])) throw new RuntimeException('Multisite prefix normalization is unsupported');
    $out = fopen($output, 'xb');
    if ($out === false) throw new RuntimeException('Cannot create normalized dump');
    chmod($output, 0600);
    try {
        foreach (prefixStatements($input) as $statement) {
            $tokens = prefixTokens($statement); $positions = prefixTablePositions($tokens); $edits = [];
            foreach ($positions as $i) {
                $token = $tokens[$i];
                if (!isset($map[$token[0]])) throw new RuntimeException('SQL references an undeclared source table');
                $edits[] = [$token[1], $token[2], '`'.$map[$token[0]].'`'];
            }
            usort($edits, static fn(array $a, array $b): int => $b[0] <=> $a[0]);
            foreach ($edits as [$offset,$length,$replacement]) $statement = substr_replace($statement, $replacement, $offset, $length);
            if (fwrite($out, $statement) !== strlen($statement)) throw new RuntimeException('Cannot write normalized dump');
        }
        // Exact WordPress namespace keys only. Values, serialized role definitions,
        // user identities, email addresses and arbitrary plugin metadata are untouched.
        $tail = "\nUPDATE `{$target}options` SET option_name='{$target}user_roles' WHERE BINARY option_name='{$source}user_roles';\n";
        foreach (['capabilities','user_level','user-settings','user-settings-time','dashboard_quick_press_last_post_id'] as $suffix) {
            $tail .= "UPDATE `{$target}usermeta` SET meta_key='{$target}{$suffix}' WHERE BINARY meta_key='{$source}{$suffix}';\n";
        }
        if (fwrite($out, $tail) !== strlen($tail)) throw new RuntimeException('Cannot write normalized metadata');
        fclose($out);
    } catch (Throwable $e) { fclose($out); unlink($output); throw $e; }
}

/** Infer one WordPress namespace from parsed table declarations, never stored text. */
function detectDatabasePrefix(string $input): string
{
    $prefixes = [];
    foreach (prefixStatements($input) as $statement) {
        $tokens = prefixTokens($statement);
        if (strtoupper($tokens[0][0] ?? '') !== 'CREATE') continue;
        $positions = prefixTablePositions($tokens);
        $name = $tokens[$positions[0]][0] ?? '';
        if (preg_match('/\A([A-Za-z0-9_]{1,40})posts\z/', $name, $match)) $prefixes[$match[1]] = true;
    }
    if (count($prefixes) !== 1) throw new RuntimeException('Cannot identify one WordPress database prefix');
    return array_key_first($prefixes);
}

if (realpath($_SERVER['SCRIPT_FILENAME'] ?? '') === __FILE__) {
    try {
        if ($argc === 3 && $argv[1] === 'detect') { echo detectDatabasePrefix($argv[2]); exit; }
        if ($argc !== 5) throw new RuntimeException('Usage: database-prefix.php INPUT OUTPUT SOURCE_PREFIX TARGET_PREFIX');
        normalizeDatabasePrefix($argv[1], $argv[2], $argv[3], $argv[4]);
    } catch (Throwable $e) { fwrite(STDERR, '[database-prefix:error] '.$e->getMessage()."\n"); exit(1); }
}
