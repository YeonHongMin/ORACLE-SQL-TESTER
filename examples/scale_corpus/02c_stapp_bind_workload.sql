--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 02c_stapp_bind_workload.sql
-- Run as STAPP on Source. Generates DISTINCT SELECT statements that use
-- peeked binds (NUMBER / DATE / VARCHAR2) via EXECUTE IMMEDIATE … USING.
-- Unique literal markers (ST_BC_*) keep sql_id distinct while values are binds.
-- Leave module ST_BIND_CORPUS set for Capture p_module_like (do not clear).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

ACCEPT wl_from NUMBER PROMPT 'From i [1]: ' DEFAULT 1
ACCEPT wl_to   NUMBER PROMPT 'To i [200]: ' DEFAULT 200

DECLARE
  v_n    NUMBER;
  v_id   NUMBER;
  v_dt   DATE;
  v_reg  VARCHAR2(20);
  v_cnt  NUMBER := 0;
  v_from NUMBER := &wl_from;
  v_to   NUMBER := &wl_to;
BEGIN
  DBMS_APPLICATION_INFO.SET_MODULE('ST_BIND_CORPUS', 'wl');

  FOR i IN v_from .. v_to LOOP
    v_id  := MOD(i, 1000) + 1;
    v_dt  := DATE '2026-01-01' + MOD(i, 180);
    v_reg := CASE MOD(i, 5)
               WHEN 0 THEN 'EAST' WHEN 1 THEN 'WEST'
               WHEN 2 THEN 'NORTH' WHEN 3 THEN 'SOUTH'
               ELSE 'CENTRAL' END;

    -- shape 1: NUMBER bind
    EXECUTE IMMEDIATE
      'SELECT COUNT(*) FROM st_orders WHERE customer_id = :b1'
      || ' AND ''ST_BC_NUM_' || i || ''' IS NOT NULL'
      INTO v_n USING v_id;
    v_cnt := v_cnt + 1;

    -- shape 2: DATE + NUMBER
    EXECUTE IMMEDIATE
      'SELECT COUNT(*) FROM st_orders WHERE order_date >= :b1 AND customer_id = :b2'
      || ' AND ''ST_BC_DATE_' || i || ''' IS NOT NULL'
      INTO v_n USING v_dt, v_id;
    v_cnt := v_cnt + 1;

    -- shape 3: VARCHAR2 + NUMBER
    EXECUTE IMMEDIATE
      'SELECT COUNT(*) FROM st_customers WHERE region = :b1 AND customer_id = :b2'
      || ' AND ''ST_BC_VC_' || i || ''' IS NOT NULL'
      INTO v_n USING v_reg, v_id;
    v_cnt := v_cnt + 1;

    -- shape 4: NUMBER on products
    EXECUTE IMMEDIATE
      'SELECT COUNT(*) FROM st_products WHERE unit_price >= :b1'
      || ' AND ''ST_BC_PRC_' || i || ''' IS NOT NULL'
      INTO v_n USING (10 + MOD(i, 50));
    v_cnt := v_cnt + 1;

    -- shape 5: DATE only
    EXECUTE IMMEDIATE
      'SELECT COUNT(*) FROM st_orders WHERE order_date < :b1'
      || ' AND ''ST_BC_DT2_' || i || ''' IS NOT NULL'
      INTO v_n USING v_dt;
    v_cnt := v_cnt + 1;
  END LOOP;

  -- Keep module for Capture (clearing zeros V$SQL.module).
  DBMS_OUTPUT.PUT_LINE(
    'BIND_WL_OK|stmts=' || v_cnt || '|from=' || v_from || '|to=' || v_to);
END;
/

EXIT
