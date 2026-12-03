--------------------------------------------------------------------------------
-- SQL-TESTER: create least-privilege roles (optional — lab may keep SQLTESTER+DBA)
-- Run as SYSTEM (or DBA) on Source and/or Target:
--   cd src/shared
--   sqlplus system/<pass>@<connect> @02_create_st_roles.sql
-- Then as SQLTESTER:
--   sqlplus sqltester/<pass>@<connect> @02b_grant_st_role_objects.sql
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === Create roles ST_OPERATOR / ST_REVIEWER / ST_ADMIN ===

DECLARE
  PROCEDURE ens_role(p_name VARCHAR2) IS
    v_cnt NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_cnt FROM dba_roles WHERE role = p_name;
    IF v_cnt = 0 THEN
      EXECUTE IMMEDIATE 'CREATE ROLE ' || p_name;
      DBMS_OUTPUT.PUT_LINE('Created role ' || p_name);
    ELSE
      DBMS_OUTPUT.PUT_LINE('Role exists: ' || p_name);
    END IF;
  END;
BEGIN
  ens_role('ST_OPERATOR');
  ens_role('ST_REVIEWER');
  ens_role('ST_ADMIN');
END;
/

-- Session / basic (object grants are 02b)
GRANT CREATE SESSION TO ST_OPERATOR;
GRANT CREATE SESSION TO ST_REVIEWER;
GRANT CREATE SESSION TO ST_ADMIN;

PROMPT
PROMPT Next: connect as SQLTESTER and run 02b_grant_st_role_objects.sql
PROMPT Then: GRANT ST_OPERATOR TO <operator_user>;
PROMPT       GRANT ST_REVIEWER TO <readonly_user>;
PROMPT       GRANT ST_ADMIN TO <admin_user>;  -- optional elevated
EXIT
