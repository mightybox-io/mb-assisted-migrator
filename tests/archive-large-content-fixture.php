<?php
$dir = $argv[1];
$fields = ['ID','post_type','post_status','post_name','post_title','post_content','post_excerpt','post_parent','menu_order'];
$sql = fopen($dir.'/large.sql', 'wb');
$actual = fopen($dir.'/large.ndjson', 'wb');
fwrite($sql, 'CREATE TABLE `wp_posts` ('.implode(',', array_map(fn ($f) => '`'.$f.'` text', $fields)).");\n");
for ($i=1; $i<=20000; $i++) {
    $row = [(string)$i,'post','publish','post-'.$i,'Title '.$i,str_repeat('界', 600),'','0','0'];
    fwrite($sql, 'INSERT INTO `wp_posts` VALUES ('.implode(',', array_map(fn ($v) => "'".$v."'", $row)).");\n");
    fwrite($actual, json_encode(array_combine($fields, $row), JSON_THROW_ON_ERROR)."\n");
}
fclose($sql);
fclose($actual);
// The old single destination JSON exceeds its 64 MiB cap for this ordinary
// 20k-post fixture, although the SQL remains inside its separate safety bound.
if (filesize($dir.'/large.ndjson') <= 67108864) throw new RuntimeException('Fixture too small');
$z = new ZipArchive;
$z->open($dir.'/large.zip', ZipArchive::CREATE);
$z->addFile($dir.'/large.sql', 'wp-content/mysql.sql');
$z->addFromString('wp-content/mu-plugins/wpengine-common/test.php', 'excluded');
$z->close();
