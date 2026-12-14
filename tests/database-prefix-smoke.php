<?php
declare(strict_types=1);
require __DIR__.'/../lib/database-prefix.php';
$dir = sys_get_temp_dir().'/mb-prefix-'.bin2hex(random_bytes(8)); mkdir($dir,0700);
$tables = ['commentmeta','comments','links','options','postmeta','posts','term_relationships','term_taxonomy','termmeta','terms','usermeta','users','xspeed_scores'];
$schema = '';
foreach ($tables as $table) $schema .= "DROP TABLE IF EXISTS `ymwe_{$table}`;\nCREATE TABLE `ymwe_{$table}` (`id` int, `value` text);\n";
$literals = <<<'SQL'
INSERT INTO `ymwe_posts` VALUES (1,'ymwe_posts migration-test@example.test ymwe_username https://old.example/path');
INSERT INTO `ymwe_posts` VALUES (2,'a:1:{s:9:"ymwe_name";s:9:"ymwe_user";}');
INSERT INTO `ymwe_posts` VALUES (3,'multiline
CREATE TABLE `ymwe_fake` (id int);
DROP TABLE `ymwe_users`; -- remains content');
INSERT INTO `ymwe_posts` VALUES (4,'quote\'semi;backslash\\ymwe_posts');
INSERT INTO `ymwe_posts` VALUES (5,'doubled''quote;value');
/*!40000 ALTER TABLE `ymwe_posts` DISABLE KEYS */;
LOCK TABLES `ymwe_posts` WRITE, `ymwe_users` READ;
UNLOCK TABLES;
SQL;
function check(bool $ok, string $message): void { if (!$ok) throw new RuntimeException($message); }
try {
    file_put_contents($dir.'/in.sql',$schema.$literals);
    check(detectDatabasePrefix($dir.'/in.sql') === 'ymwe_', 'Prefix inference read a literal');
    normalizeDatabasePrefix($dir.'/in.sql',$dir.'/out.sql','ymwe_','wp_');
    $out=file_get_contents($dir.'/out.sql');
    foreach ($tables as $table) check(str_contains($out,"CREATE TABLE `wp_{$table}`"), 'Table missing: '.$table);
    file_put_contents($dir.'/literals.sql',$literals);
    foreach (prefixStatements($dir.'/literals.sql') as $statement) {
        foreach (prefixTokens($statement) as $token) if ($token[3] === 'value') check(str_contains($out,substr($statement,$token[1],$token[2])), 'Stored value changed');
    }
    check(str_contains($out,'ALTER TABLE `wp_posts` DISABLE KEYS'), 'Executable comment not normalized');
    check(str_contains($out,'LOCK TABLES `wp_posts` WRITE, `wp_users` READ'), 'Locks not normalized');
    check(str_contains($out,"WHERE BINARY meta_key='ymwe_capabilities'"), 'Capabilities metadata missing');
    check(str_contains($out,"WHERE BINARY option_name='ymwe_user_roles'"), 'Role metadata missing');
    check(!str_contains($out,'SET user_login'), 'User identities must not be rewritten');
    // Force quotes/comments across streaming read boundaries.
    foreach ([65533,65534,65535,65536,1048574] as $padding) {
        file_put_contents($dir.'/boundary.sql',str_repeat(' ', $padding).$schema.$literals);
        normalizeDatabasePrefix($dir.'/boundary.sql',$dir.'/boundary-out.sql','ymwe_','wp_');
        check(str_contains(file_get_contents($dir.'/boundary-out.sql'),"CREATE TABLE `ymwe_fake`"), 'Literal changed across chunk boundary');
        unlink($dir.'/boundary-out.sql');
    }
    $bad = [
        'foreign-table' => $schema."CREATE TABLE `alien_posts` (`id` int);",
        'duplicate' => $schema."CREATE TABLE `ymwe_posts` (`id` int);",
        'multisite' => $schema."CREATE TABLE `ymwe_blogs` (`id` int);",
        'incomplete' => "CREATE TABLE `ymwe_options` (`id` int);",
        'qualified' => $schema."INSERT INTO `other`.`ymwe_posts` VALUES (1);",
        'unknown-reference' => $schema."INSERT INTO `ymwe_undeclared` VALUES (1);",
        'trigger' => $schema."CREATE TRIGGER anything AFTER INSERT ON `ymwe_posts` FOR EACH ROW SET @a=1;",
        'quoting-mode' => $schema."SET SQL_MODE='NO_BACKSLASH_ESCAPES';",
        'conditional-statements' => $schema."/*!40000 SET @x=1; DROP TABLE `ymwe_posts` */;",
        'unterminated' => $schema."INSERT INTO `ymwe_posts` VALUES ('unclosed",
    ];
    foreach ($bad as $name=>$sql) {
        file_put_contents($dir.'/bad.sql',$sql);
        try {normalizeDatabasePrefix($dir.'/bad.sql',$dir.'/bad-out.sql','ymwe_','wp_'); throw new LogicException('Accepted '.$name);}
        catch (RuntimeException $e) {check(!file_exists($dir.'/bad-out.sql'),'Partial output leaked: '.$name);}
    }
    echo "Database prefix parser and preservation checks passed\n";
} finally {foreach (glob($dir.'/*') as $file) unlink($file); rmdir($dir);}
