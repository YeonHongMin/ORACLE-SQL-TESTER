--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 00_create_stapp_user.sql
-- Creates (or refreshes) the STAPP corpus user.
--   STAPP     = application schema owning the workload corpus (tables/procs/data)
--   SQLTESTER = tuning-set repository (DBA) user — does NOT own workload data
-- Run as SYSTEM on Source AND Target.
-- Usage: sqlplus system/<pw>@<db> @00_create_stapp_user.sql <stapp_user> <stapp_pass>
-- NOTE: if a user with this name already exists, its password is refreshed.
--       The lab reserves the name STAPP for this script (do not reuse APP —
--       pre-existing schemas owned elsewhere stay untouched).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON
SET VERIFY OFF

DEFINE stapp_user = '&1'
DEFINE stapp_pass = '&2'

DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt
    FROM all_users WHERE username = UPPER('&stapp_user');
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE
      'CREATE USER &stapp_user IDENTIFIED BY "&stapp_pass" ' ||
      'DEFAULT TABLESPACE USERS QUOTA UNLIMITED ON USERS';
    DBMS_OUTPUT.PUT_LINE('STAPP_CREATED|&stapp_user');
  ELSE
    EXECUTE IMMEDIATE
      'ALTER USER &stapp_user IDENTIFIED BY "&stapp_pass"';
    DBMS_OUTPUT.PUT_LINE('STAPP_EXISTS_REFRESHED|&stapp_user');
  END IF;
END;
/

GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE,
      CREATE PROCEDURE, CREATE VIEW TO &stapp_user;

PROMPT STAPP user ready.
EXIT
