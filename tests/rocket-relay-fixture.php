<?php
// Convert the relay's synthetic ZIP into the authentic nested Rocket container shape.
function rocketTestTar(string $name, string $data): string {
    $h=str_pad($name,100,"\0").sprintf('%07o',0644)."\0".sprintf('%07o',0)."\0".sprintf('%07o',0)."\0".sprintf('%011o',strlen($data))."\0".sprintf('%011o',0)."\0".str_repeat(' ',8).'0'.str_repeat("\0",100)."ustar\00000".str_repeat("\0",247);
    $h=substr_replace($h,sprintf('%06o',array_sum(unpack('C*',$h)))."\0 ",148,8);
    return $h.$data.str_repeat("\0",(512-strlen($data)%512)%512);
}
if (($argv[2] ?? '') === 'unknown') {
 $z=new ZipArchive();$z->open($argv[1]);$tar=gzdecode($z->getFromName('homedir_files.tar.gz'));
 $z->addFromString('homedir_files.tar.gz',gzencode(substr($tar,0,-1024).rocketTestTar('demo/public_html/wp-content/mu-plugins/customer.php','custom').str_repeat("\0",1024)));$z->close();exit;
}
$zip=new ZipArchive();$zip->open($argv[1]);$sql=$zip->getFromName('wp-content/mysql.sql');$tar='';
for($i=0;$i<$zip->numFiles;$i++){
 $name=$zip->getNameIndex($i);
 if($name==='wp-content/mysql.sql'||str_starts_with($name,'wp-content/mu-plugins/')||$name==='wp-content/object-cache.php')continue;
 $tar.=rocketTestTar('demo/public_html/'.$name,$zip->getFromIndex($i));
}
$tar.=rocketTestTar('demo/public_html/wp-includes/version.php','version');
$tar.=rocketTestTar('demo/public_html/wp-content/mu-plugins/cdn-cache-management.php','excluded');
$tar.=rocketTestTar('demo/public_html/wp-content/mu-plugins/cdn-cache-management/cache.php','excluded');
$tar.=str_repeat("\0",1024);$zip->close();
$out=new ZipArchive();$out->open($argv[1],ZipArchive::OVERWRITE);$out->addFromString('README.md','fixture');$out->addFromString('database_archive.sql.gz',gzencode($sql));$out->addFromString('homedir_files.tar.gz',gzencode($tar));$out->close();
