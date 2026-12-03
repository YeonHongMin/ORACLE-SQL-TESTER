--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 03a_stapp_grants.sql (run as STAPP, Source AND Target)
-- Replay runs as SQLTESTER; captured text is unqualified, so SQLTESTER
-- needs SELECT on corpus tables + EXECUTE on corpus procedures
-- (paired with private synonyms created by 03b as SQLTESTER).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET VERIFY OFF
SET FEEDBACK OFF

GRANT SELECT ON st_customers   TO sqltester;
GRANT SELECT ON st_products    TO sqltester;
GRANT SELECT ON st_orders      TO sqltester;
GRANT SELECT ON st_order_items TO sqltester;

DECLARE
  v_n NUMBER := 0;
BEGIN
  FOR r IN (
    SELECT object_name FROM user_objects
     WHERE object_type = 'PROCEDURE'
  ) LOOP
    EXECUTE IMMEDIATE 'GRANT EXECUTE ON ' || r.object_name || ' TO sqltester';
    v_n := v_n + 1;
  END LOOP;
  DBMS_OUTPUT.PUT_LINE('GRANTS_OK|tables=4|procs=' || v_n);
END;
/

PROMPT STAPP grants done.
EXIT
