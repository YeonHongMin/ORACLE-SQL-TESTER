--------------------------------------------------------------------------------
-- SQL-TESTER: create operator user + dedicated tablespaces
-- 00_create_sqltester_user.sql
--
-- Run from repo (relative):
--   cd src/shared
--   sqlplus system/<pass>@<source_connect> @00_create_sqltester_user.sql
--   sqlplus system/<pass>@<target_connect> @00_create_sqltester_user.sql
--
-- Directory OS path is on the DB server (oracle OS user must access it).
-- Pass your site path when prompted — do not rely on a hardcoded client path.
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET FEEDBACK ON
SET VERIFY OFF

DEFINE st_user = 'SQLTESTER'
DEFINE st_data_ts = 'ST_DATA'
DEFINE st_idx_ts  = 'ST_IDX'

ACCEPT st_pass CHAR PROMPT 'SQLTESTER password (required, no default): '
ACCEPT st_dir_path CHAR PROMPT 'OS path for ST_* Directory on THIS DB host [/tmp]: ' DEFAULT '/tmp'

BEGIN
  IF TRIM('&&st_pass') IS NULL THEN
    RAISE_APPLICATION_ERROR(-20010, 'SQLTESTER password is required (no default)');
  END IF;
END;
/

PROMPT ============================================================
PROMPT SQL-TESTER user + tablespace setup
PROMPT User: &&st_user
PROMPT Data TS: &&st_data_ts / Index TS: &&st_idx_ts
PROMPT Dir OS path: &&st_dir_path
PROMPT ============================================================

--------------------------------------------------------------------------------
-- 1. Dedicated tablespaces (idempotent, OMF if db_create_file_dest set)
--------------------------------------------------------------------------------
DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM dba_tablespaces WHERE tablespace_name = '&&st_data_ts';
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE
      'CREATE TABLESPACE &&st_data_ts'
      || ' DATAFILE SIZE 512M AUTOEXTEND ON NEXT 256M MAXSIZE UNLIMITED'
      || ' EXTENT MANAGEMENT LOCAL SEGMENT SPACE MANAGEMENT AUTO';
    DBMS_OUTPUT.PUT_LINE('Created tablespace &&st_data_ts');
  ELSE
    DBMS_OUTPUT.PUT_LINE('Tablespace &&st_data_ts already exists');
  END IF;

  SELECT COUNT(*) INTO v_cnt FROM dba_tablespaces WHERE tablespace_name = '&&st_idx_ts';
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE
      'CREATE TABLESPACE &&st_idx_ts'
      || ' DATAFILE SIZE 128M AUTOEXTEND ON NEXT 64M MAXSIZE UNLIMITED'
      || ' EXTENT MANAGEMENT LOCAL SEGMENT SPACE MANAGEMENT AUTO';
    DBMS_OUTPUT.PUT_LINE('Created tablespace &&st_idx_ts');
  ELSE
    DBMS_OUTPUT.PUT_LINE('Tablespace &&st_idx_ts already exists');
  END IF;
END;
/

--------------------------------------------------------------------------------
-- 2. User
--------------------------------------------------------------------------------
DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM dba_users WHERE username = UPPER('&&st_user');
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE
      'CREATE USER &&st_user IDENTIFIED BY "&&st_pass"'
      || ' DEFAULT TABLESPACE &&st_data_ts TEMPORARY TABLESPACE TEMP'
      || ' QUOTA UNLIMITED ON &&st_data_ts'
      || ' QUOTA UNLIMITED ON &&st_idx_ts';
    DBMS_OUTPUT.PUT_LINE('Created user &&st_user');
  ELSE
    EXECUTE IMMEDIATE 'ALTER USER &&st_user IDENTIFIED BY "&&st_pass"';
    EXECUTE IMMEDIATE
      'ALTER USER &&st_user DEFAULT TABLESPACE &&st_data_ts'
      || ' QUOTA UNLIMITED ON &&st_data_ts'
      || ' QUOTA UNLIMITED ON &&st_idx_ts';
    DBMS_OUTPUT.PUT_LINE('User &&st_user updated (password + default TS)');
  END IF;
END;
/

GRANT DBA TO &&st_user;
GRANT SELECT ANY DICTIONARY TO &&st_user;
GRANT EXECUTE ON SYS.DBMS_SQL TO &&st_user;
GRANT EXECUTE ON SYS.UTL_FILE TO &&st_user;

--------------------------------------------------------------------------------
-- 3. Directory objects (OS path = site-specific on DB host)
--------------------------------------------------------------------------------
CREATE OR REPLACE DIRECTORY ST_EXPORT_DIR AS '&&st_dir_path';
CREATE OR REPLACE DIRECTORY ST_IMPORT_DIR AS '&&st_dir_path';
CREATE OR REPLACE DIRECTORY ST_REPORT_DIR AS '&&st_dir_path';

GRANT READ, WRITE ON DIRECTORY ST_EXPORT_DIR TO &&st_user;
GRANT READ, WRITE ON DIRECTORY ST_IMPORT_DIR TO &&st_user;
GRANT READ, WRITE ON DIRECTORY ST_REPORT_DIR TO &&st_user;

PROMPT
PROMPT === Verify ===
SELECT username, account_status, default_tablespace
  FROM dba_users WHERE username = UPPER('&&st_user');

SELECT tablespace_name, status FROM dba_tablespaces
 WHERE tablespace_name IN ('&&st_data_ts','&&st_idx_ts') ORDER BY 1;

SELECT directory_name, directory_path FROM dba_directories
 WHERE directory_name LIKE 'ST_%'
 ORDER BY 1;

PROMPT
PROMPT Connect as: sqlplus &&st_user/<password>@<your_connect_string>
PROMPT Done.
EXIT
