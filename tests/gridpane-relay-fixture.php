<?php
// Convert the synthetic relay ZIP into the native GridPane split-SQL TAR.GZ.
function gridpaneTestTar(string $name, string $data): string {
    $h=str_pad($name,100,"\0").sprintf('%07o',0644)."\0".sprintf('%07o',0)."\0".sprintf('%07o',0)."\0".sprintf('%011o',strlen($data))."\0".sprintf('%011o',0)."\0".str_repeat(' ',8).'0'.str_repeat("\0",100)."ustar\00000".str_repeat("\0",247);
    $h=substr_replace($h,sprintf('%06o',array_sum(unpack('C*',$h)))."\0 ",148,8);
    return $h.$data.str_repeat("\0",(512-strlen($data)%512)%512);
}
if (($argv[2] ?? '') === 'unknown') {
    $tar=gzdecode(file_get_contents($argv[1]));
    file_put_contents($argv[1],gzencode(substr($tar,0,-1024).gridpaneTestTar('htdocs/wp-content/mu-plugins/customer.php','custom').str_repeat("\0",1024)));exit;
}
$zip=new ZipArchive();$zip->open($argv[1]);$sql=$zip->getFromName('wp-content/mysql.sql');$tar='';
$sql=preg_replace_callback("/'([^']*)'/", static fn ($m) => '_binary '.chr(34).$m[1].chr(34), $sql);
for($i=0;$i<$zip->numFiles;$i++){
    $name=$zip->getNameIndex($i);
    if($name==='wp-content/mysql.sql'||str_starts_with($name,'wp-content/mu-plugins/')||$name==='wp-content/object-cache.php')continue;
    $tar.=gridpaneTestTar('htdocs/'.$name,$zip->getFromIndex($i));
}
$tar.=gridpaneTestTar('htdocs/wp-includes/version.php','version');
$tar.=gridpaneTestTar('htdocs/wp-content/mu-plugins/mu-gridpane-mailer.php','excluded');
$tar.=gridpaneTestTar('database-123/.gp-dump-version',"gp_dump_key_version=2\nmydumper_generation=1\n");
$metadata="# Started dump at: test\n";
foreach (['posts','commentmeta','comments','links','options','postmeta','term_relationships','term_taxonomy','termmeta','terms','usermeta','users'] as $suffix) {
    $rows=$suffix==='posts'?1:0;
    $metadata.="[`demo`.`wp_{$suffix}`]\nreal_table_name=wp_{$suffix}\nrows = {$rows}\n";
    $schema=$suffix==='posts'?explode("\n",$sql)[0]:"CREATE TABLE `wp_{$suffix}` (`id` int);";
    $tar.=gridpaneTestTar("database-123/demo.wp_{$suffix}-schema.sql",$schema."\n");
}
$tar.=gridpaneTestTar('database-123/demo.wp_posts.00000.sql',explode("\n",$sql)[1]."\n");
$tar.=gridpaneTestTar('database-123/metadata',$metadata."# Finished dump at: test\n");
$tar.=str_repeat("\0",1024);$zip->close();file_put_contents($argv[1],gzencode($tar));
