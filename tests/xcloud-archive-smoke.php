<?php
require __DIR__.'/../lib/xcloud-archive.php';
function entry(string $name, string $data = '', string $type = '0', string $link = ''): string {
    $h = str_pad($name,100,"\0").sprintf('%07o',0644)."\0".sprintf('%07o',0)."\0".sprintf('%07o',0)."\0".sprintf('%011o',strlen($data))."\0".sprintf('%011o',0)."\0".str_repeat(' ',8).$type.str_pad($link,100,"\0")."ustar\00000".str_repeat("\0",247);
    $h=substr_replace($h,sprintf('%06o',array_sum(unpack('C*',$h)))."\0 ",148,8);
    return $h.$data.str_repeat("\0",(512-strlen($data)%512)%512);
}
$base=entry('demo','', '5').entry('demo/wp-includes/version.php','version').entry('demo/wp-content/uploads/evidence.txt','evidence').entry('demo/.ssh/authorized_keys','never-import-this');
$directory=sys_get_temp_dir().'/xcloud-tests-'.bin2hex(random_bytes(8));mkdir($directory,0700);
$count=0;
function check(string $label,string $tar,bool $accept=true,int $budget=1048576,int $entries=100,array $extra=[],?string $gzip=null): void {
 global $directory,$count;
 $path=$directory.'/fixture.zip';$z=new ZipArchive();$z->open($path,ZipArchive::CREATE|ZipArchive::OVERWRITE);
 $z->addFromString('database.sql','SQL');
 $z->addFromString('files.tar.gz',$gzip??gzencode($tar));foreach($extra as $n=>$v)$z->addFromString($n,$v);$z->close();
 $before=glob(sys_get_temp_dir().'/mb-xcloud-*');$v=null;$error=null;
 try{$v=new \App\Services\Migrations\Archives\XcloudArchiveView($path,$budget,$entries);}catch(Throwable $e){$error=$e;}
 if(($error===null)!==$accept)throw new RuntimeException($label.': unexpected '.($error?->getMessage()??'acceptance'));
 if($v){if($label==='generated log exclusion' && ($v->zip->locateName('public/wp-content/uploads/xspeed/hits.log')!==false || $v->zip->getFromName('public/wp-content/uploads/xspeed/keep.txt')!=='keep'))throw new RuntimeException('Telemetry exclusion affected customer content');if($v->zip->locateName('database.sql')===false||$v->zip->getFromName('public/wp-content/uploads/evidence.txt')!=='evidence')throw new RuntimeException('Content missing');for($i=0;$i<$v->zip->numFiles;$i++)if(str_contains($v->zip->getNameIndex($i),'.ssh'))throw new RuntimeException('Private home leaked');$v->close();}
 if(glob(sys_get_temp_dir().'/mb-xcloud-*')!==$before)throw new RuntimeException($label.': private scratch leaked');
 $count++;
}
try{
 $end=str_repeat("\0",1024);
 check('native shape',$base.$end);
 check('generated log exclusion',$base.entry('demo/wp-content/uploads/xspeed/hits.log','generated').entry('demo/wp-content/uploads/xspeed/keep.txt','keep').$end);
 $long='demo/wp-content/uploads/'.str_repeat('a',110).'.txt';
 check('GNU long name',$base.entry('././@LongLink',$long."\0",'L').entry('short','data').$end);
 check('orphan GNU name',$base.entry('././@LongLink',$long."\0",'L').$end,false);
 check('GNU traversal',$base.entry('././@LongLink',"demo/../escape\0",'L').entry('short','bad').$end,false);
 check('GNU nested name',$base.entry('././@LongLink',$long."\0",'L').entry('././@LongLink',$long."\0",'L').$end,false);
 check('traversal',$base.entry('demo/wp-content/../bad','bad').$end,false);
 check('absolute',$base.entry('/tmp/bad','bad').$end,false);
 check('duplicate',$base.entry('demo/wp-content/uploads/evidence.txt','bad').$end,false);
 check('case collision',$base.entry('demo/wp-content/uploads/EVIDENCE.txt','bad').$end,false);
 check('unknown symlink',$base.entry('demo/wp-content/link','','2','/etc/passwd').$end,false);
 check('hardlink',$base.entry('demo/wp-content/link','','1','elsewhere').$end,false);
 check('fifo',$base.entry('demo/wp-content/pipe','','6').$end,false);
 check('pax',$base.entry('demo/pax','metadata','x').$end,false);
 check('child before file',$base.entry('demo/conflict/child','data').entry('demo/conflict','data').$end,false);
 check('file before child',$base.entry('demo/conflict','data').entry('demo/conflict/child','data').$end,false);
 check('foreign home',$base.entry('other/file','data').$end,false);
 check('multiple roots',$base.entry('other/wp-includes/version.php','version').$end,false);
 check('truncated TAR',substr($base,0,-20),false);
 check('missing terminator',$base,false);
 check('trailing TAR',$base.$end.'not padding',false);
 $bad=$base;$bad[0]='X';check('checksum',$bad.$end,false);
 check('budget',$base.$end,false,100);
 check('entry limit',$base.$end,false,1048576,2);
 check('extra outer entry',$base.$end,false,1048576,100,['unexpected'=>'bad']);
 $gzip=gzencode($base.$end);
 check('truncated gzip','',false,1048576,100,[],substr($gzip,0,-4));
 check('trailing gzip','',false,1048576,100,[],$gzip.'junk');
 check('concatenated gzip','',false,1048576,100,[],$gzip.gzencode('second'));
 $gzip[strlen($gzip)-8]=chr(ord($gzip[strlen($gzip)-8])^1);check('gzip checksum','',false,1048576,100,[],$gzip);
 echo "$count Xcloud archive security checks passed\n";
}finally{unlink($directory.'/fixture.zip');rmdir($directory);}
