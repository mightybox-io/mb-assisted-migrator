<?php
require __DIR__.'/../lib/gridpane-archive.php';
function entry(string $name, string $data = '', string $type = '0', string $link = ''): string {
    $h = str_pad($name,100,"\0").sprintf('%07o',0644)."\0".sprintf('%07o',0)."\0".sprintf('%07o',0)."\0".sprintf('%011o',strlen($data))."\0".sprintf('%011o',0)."\0".str_repeat(' ',8).$type.str_pad($link,100,"\0")."ustar\00000".str_repeat("\0",247);
    $h=substr_replace($h,sprintf('%06o',array_sum(unpack('C*',$h)))."\0 ",148,8);
    return $h.$data.str_repeat("\0",(512-strlen($data)%512)%512);
}
$end=str_repeat("\0",1024);
$metadata="# Started dump at: test\n[`demo`.`wp_posts`]\nreal_table_name=wp_posts\nrows = 1\n# Finished dump at: test\n";
$files=['./htdocs/wp-includes/version.php'=>'version','./htdocs/wp-content/uploads/evidence.txt'=>'evidence','./demo-archived-assets/wp-config.php'=>'private-config','./database-123/.gp-dump-version'=>"gp_dump_key_version=2\nmydumper_generation=1\n",'./database-123/metadata'=>$metadata,'./database-123/demo.wp_posts-schema.sql'=>"CREATE TABLE `wp_posts` (`ID` bigint);\n",'./database-123/demo.wp_posts.00000.sql'=>"INSERT INTO `wp_posts` VALUES (1);\n"];
function fixture(array $files):string {global $end;$s=entry('.','','5');foreach($files as $n=>$v)$s.=entry($n,$v);return $s.$end;}
$directory=sys_get_temp_dir().'/gridpane-tests-'.bin2hex(random_bytes(8));mkdir($directory,0700);$count=0;
function check(string $label,string $tar,bool $accept=true,int $budget=1048576,int $entries=100,?string $gzip=null):void {
 global $directory,$count;$path=$directory.'/fixture.tar.gz';file_put_contents($path,$gzip??gzencode($tar));
 $before=glob(sys_get_temp_dir().'/mb-gridpane-*');$v=null;$error=null;
 try{$v=new \App\Services\Migrations\Archives\GridpaneArchiveView($path,$budget,$entries);}catch(Throwable $e){$error=$e;}
 if(($error===null)!==$accept)throw new RuntimeException($label.': unexpected '.($error?->getMessage()??'acceptance'));
 if($v){if($v->zip->getFromName('public/wp-content/uploads/evidence.txt')!=='evidence'||!str_contains($v->zip->getFromName('database.sql'),'INSERT INTO `wp_posts`'))throw new RuntimeException('Content missing');for($i=0;$i<$v->zip->numFiles;$i++)if(str_contains($v->zip->getNameIndex($i),'wp-config'))throw new RuntimeException('Configuration leaked');$v->close();}
 if(glob(sys_get_temp_dir().'/mb-gridpane-*')!==$before)throw new RuntimeException($label.': private scratch leaked');$count++;
}
try{
 $base=fixture($files);check('native export',$base);
 foreach(['../escape','/absolute','htdocs/../escape'] as $bad)check('unsafe path',$base=fixture($files+[$bad=>'bad']),false);
 $base=fixture($files);
 foreach(['2','1','6','x'] as $type)check('unsafe type',substr($base,0,-1024).entry('htdocs/bad','',''.$type).$end,false);
 check('duplicate',substr($base,0,-1024).entry('./htdocs/wp-content/uploads/evidence.txt','bad').$end,false);
 check('case collision',fixture($files+['htdocs/wp-content/uploads/EVIDENCE.txt'=>'bad']),false);
 check('budget',$base,false,100);check('entry limit',$base,false,1048576,2);
 check('checksum','X'.substr($base,1),false);check('missing terminator',substr($base,0,-1024),false);
 check('trailing tar',$base.'junk',false);
 $gzip=gzencode($base);check('truncated gzip','',false,1048576,100,substr($gzip,0,-4));check('trailing gzip','',false,1048576,100,$gzip.'junk');check('second gzip','',false,1048576,100,$gzip.gzencode('extra'));
 foreach(['./database-123/demo.wp_posts-schema.sql','./database-123/demo.wp_posts.00000.sql','./database-123/metadata','./database-123/.gp-dump-version'] as $missing){$f=$files;unset($f[$missing]);check('missing '.$missing,fixture($f),false);}
 $f=$files;$f['./database-123/metadata']=str_replace('# Finished dump at: test','',$metadata);check('incomplete dump',fixture($f),false);
 $f=$files;$f['./database-123/demo.wp_posts.00001.sql']=$f['./database-123/demo.wp_posts.00000.sql'];unset($f['./database-123/demo.wp_posts.00000.sql']);check('missing first chunk',fixture($f),false);
 check('unexpected db file',fixture($files+['./database-123/arbitrary.sql'=>'SQL']),false);
 check('nested db',fixture($files+['./database-123/nested/x.sql'=>'SQL']),false);
 check('multiple database directories',fixture($files+['./database-456/metadata'=>'bad']),false);

 $f=$files;$f['./database-123/metadata']=str_replace('rows = 1','rows = 2',$metadata);
 check('missing final chunk',fixture($f),false);
 $f['./database-123/demo.wp_posts.00001.sql']="INSERT INTO `wp_posts` VALUES (2);\n";
 check('complete two chunks',fixture($f));
 $f=$files;$f['./database-123/metadata']=str_replace('rows = 1','rows = 0',$metadata);
 check('unexpected rows',fixture($f),false);
 $f=$files;$f['./database-123/metadata']=str_replace('# Finished dump at: test',"[`demo`.`wp_options`]\nreal_table_name=wp_options\nrows = 2\n# Finished dump at: test",$metadata);
 $f['./database-123/demo.wp_options-schema.sql']="CREATE TABLE `wp_options` (`id` bigint);\n";
 $f['./database-123/demo.wp_options.00000.sql']="INSERT INTO `wp_options` VALUES (1);\n";
 check('non-post table missing final chunk',fixture($f),false);
 $f=$files;$f['./database-123/metadata']=str_replace('rows = 1','rows = 3',$metadata);
 $f['./database-123/demo.wp_posts.00000.sql']=<<<'SQL'
/*!40101 SET NAMES binary */;
INSERT INTO `wp_posts` VALUES
(1, _binary "a\"), (not a tuple);", 'it''s data', NULL),
(2, 'escaped\'quote', _binary "doubled""quote", -1.25e+3);
-- INSERT INTO `wp_posts` VALUES (999);
INSERT INTO `wp_posts` VALUES (3, 'multi
line (1),(2)', 0xCAFE, .5);
SQL;
 check('literal punctuation and multiline multiple inserts',fixture($f));
 $f=$files;$f['./database-123/demo.wp_posts.00000.sql'].="DELETE FROM `wp_posts`;\n";
 check('unexpected data mutation',fixture($f),false);
 $f=$files;$f['./database-123/demo.wp_posts.00000.sql']="/*!40101 SET SQL_MODE='ANSI_QUOTES' */;\n".$f['./database-123/demo.wp_posts.00000.sql'];
 check('ambiguous double quote mode',fixture($f),false);
 $f=$files;$f['./database-123/demo.wp_posts.00000.sql']="INSERT INTO `wp_posts` VALUES (_binary 1);\n";
 check('invalid binary introducer',fixture($f),false);
 $f=$files;$f['./database-123/demo.wp_posts.00000.sql']="INSERT INTO `wp_posts` VALUES ('unterminated);\n";
 check('unterminated literal',fixture($f),false);

 foreach (["/*M!100100 INSERT INTO `wp_posts` VALUES (2) */;", "/*!40101 SET NAMES binary; INSERT INTO `wp_posts` VALUES (2) */;"] as $hidden) {
  $f=$files;$f['./database-123/demo.wp_posts.00000.sql'].=$hidden."\n";
  check('executable comment cannot hide rows',fixture($f),false);
 }
 echo "$count GridPane archive checks passed\n";
}finally{unlink($directory.'/fixture.tar.gz');rmdir($directory);}
