#!/usr/bin/env python3
"""Isolated MariaDB prefix import/rollback regression; no host ports or shared DB."""
import hashlib, pathlib, subprocess, tempfile, time, uuid
ROOT = pathlib.Path(__file__).resolve().parents[1]
name = 'mb-prefix-' + uuid.uuid4().hex[:12]
password = 'disposable-prefix-test'
def docker(*args, data=None, check=True):
    return subprocess.run(['docker', *args], input=data, text=True, capture_output=True, check=check)
def sql(query, check=True):
    return docker('exec', '-i', name, 'mariadb', '-uroot', '-p'+password, '--batch', '--skip-column-names', 'fixture', data=query, check=check)
with tempfile.TemporaryDirectory(prefix='mb-prefix-db-') as tmp:
    d = pathlib.Path(tmp)
    try:
        docker('run','-d','--rm','--network','none','--name',name,'--label','mightybox.test=4243','-e','MARIADB_ROOT_PASSWORD='+password,'-e','MARIADB_DATABASE=fixture','mariadb:11.4')
        for attempt in range(60):
            if sql('SELECT 1;',check=False).returncode == 0: break
            time.sleep(1)
        else: raise RuntimeError('Isolated database failed to start')
        baseline = "CREATE TABLE wp_posts(id int, value text); INSERT INTO wp_posts VALUES(99,'original destination');"
        sql(baseline)
        tables = ['commentmeta','comments','links','options','postmeta','posts','term_relationships','term_taxonomy','termmeta','terms','usermeta','users','xspeed_scores']
        source = ''
        for table in tables:
            columns = 'id int, value text'
            if table == 'options': columns = 'id int, option_name varchar(191) UNIQUE, option_value text'
            if table == 'usermeta': columns = 'id int, user_id int, meta_key varchar(191), meta_value text'
            if table == 'users': columns = 'id int, user_login varchar(191), user_email varchar(191)'
            source += f'DROP TABLE IF EXISTS `ymwe_{table}`;\nCREATE TABLE `ymwe_{table}` ({columns});\n'
        source += "INSERT INTO ymwe_posts VALUES(5,'ymwe_posts migration-test@example.test ymwe_username');\n"
        source += "INSERT INTO ymwe_users VALUES(1,'ymwe_username','ymwe_mail@example.test');\n"
        source += 'INSERT INTO ymwe_options VALUES(1,\'ymwe_user_roles\',\'a:1:{s:13:"administrator";b:1;}\');\n'
        source += 'INSERT INTO ymwe_usermeta VALUES(1,1,\'ymwe_capabilities\',\'a:1:{s:13:"administrator";b:1;}\'),(2,1,\'custom_key\',\'ymwe_capabilities\');\n'
        source += "INSERT INTO ymwe_xspeed_scores VALUES(1,'ymwe_posts unchanged');\n"
        (d/'source.sql').write_text(source)
        before = hashlib.sha256((d/'source.sql').read_bytes()).hexdigest()
        subprocess.run(['php',str(ROOT/'lib/database-prefix.php'),str(d/'source.sql'),str(d/'normalized.sql'),'ymwe_','wp_'],check=True)
        normalized = (d/'normalized.sql').read_text()
        sql(normalized)
        assert sql('SELECT value FROM wp_posts;').stdout.strip() == 'ymwe_posts migration-test@example.test ymwe_username'
        assert sql('SELECT user_login,user_email FROM wp_users;').stdout.strip() == 'ymwe_username\tymwe_mail@example.test'
        assert sql('SELECT option_name FROM wp_options;').stdout.strip() == 'wp_user_roles'
        assert sql("SELECT meta_key,meta_value FROM wp_usermeta WHERE id=1;").stdout.strip() == 'wp_capabilities\ta:1:{s:13:"administrator";b:1;}'
        assert sql("SELECT meta_value FROM wp_usermeta WHERE id=2;").stdout.strip() == 'ymwe_capabilities'
        assert sql('SELECT value FROM wp_xspeed_scores;').stdout.strip() == 'ymwe_posts unchanged'
        assert not any(t.startswith('ymwe_') for t in sql('SHOW TABLES;').stdout.split())
        assert hashlib.sha256((d/'source.sql').read_bytes()).hexdigest() == before
        # A real partial failure must be recoverable by the reset + snapshot import
        # sequence used by protected replacement recovery, including plugin tables.
        failed = sql(normalized+'INSERT INTO missing_failure_fixture VALUES(1);',check=False)
        assert failed.returncode != 0
        names = sql('SHOW TABLES;').stdout.split()
        sql('SET FOREIGN_KEY_CHECKS=0;'+''.join('DROP TABLE `'+t+'`;' for t in names)+baseline)
        assert sql('SHOW TABLES;').stdout.strip() == 'wp_posts'
        assert sql('SELECT value FROM wp_posts;').stdout.strip() == 'original destination'
        print('MariaDB prefix import, metadata, value preservation and partial-failure rollback passed')
    finally:
        docker('rm','-f',name,check=False)
