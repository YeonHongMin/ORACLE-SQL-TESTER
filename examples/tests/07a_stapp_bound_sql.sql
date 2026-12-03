--------------------------------------------------------------------------------
-- examples/tests/07a_stapp_bound_sql.sql
-- Run as STAPP on Source. Leaves peeked binds in V$SQL_BIND_CAPTURE.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

DECLARE
  v_id   NUMBER := 7;
  v_dt   DATE   := TO_DATE('08/18/2026 00:00:00', 'MM/DD/YYYY HH24:MI:SS');
  v_reg  VARCHAR2(20) := 'EAST';
  v_n    NUMBER;
  v_name VARCHAR2(60);
BEGIN
  DBMS_APPLICATION_INFO.SET_MODULE('ST_BIND_E2E', 'peek');
  -- Literals stay in sql_fulltext; nested-SQL comments are stripped by Oracle.
  SELECT COUNT(*)
    INTO v_n
    FROM st_orders
   WHERE customer_id = v_id
     AND 'ST_BIND_E2E_NUM' IS NOT NULL;

  SELECT COUNT(*)
    INTO v_n
    FROM st_orders
   WHERE order_date >= v_dt
     AND customer_id = v_id
     AND 'ST_BIND_E2E_DATE' IS NOT NULL;

  SELECT COUNT(*)
    INTO v_n
    FROM st_customers
   WHERE region = v_reg
     AND customer_id = v_id
     AND 'ST_BIND_E2E_VC' IS NOT NULL;

  DBMS_OUTPUT.PUT_LINE('BIND_E2E_RUN|n=' || v_n || '|name_len=' || NVL(LENGTH(v_name), 0));
  -- Leave module set so ST_CAPTURE_QUERY_STATS(p_module_like=>'ST_BIND_E2E') can find these cursors.
  -- Clearing here zeros V$SQL.module and breaks lab bind E2E capture.
END;
/

EXIT
