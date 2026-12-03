--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 02_stapp_workload.sql
-- Workload driver (run as STAPP on Source).
-- Populates V$SQL with a corpus of DISTINCT statements:
--   * 20 SQL shapes × range (default 1..1000)
--   * 4 user-procedure call forms × range
-- Large SQL is 02b_stapp_large.sql (capture immediately after).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

ACCEPT wl_from NUMBER PROMPT 'From i [1]: ' DEFAULT 1
ACCEPT wl_to   NUMBER PROMPT 'To i [1000]: ' DEFAULT 1000

DECLARE
  v_n         NUMBER;
  v_txt       VARCHAR2(200);
  v_small     NUMBER := 0;
  v_proc      NUMBER := 0;
BEGIN
  ------------------------------------------------------------------
  -- Small shapes + user procedure calls (distinct literal per i)
  ------------------------------------------------------------------
  FOR i IN &wl_from .. &wl_to LOOP
    EXECUTE IMMEDIATE
      'SELECT /* wl1_' || i || ' */ COUNT(*) FROM st_orders o ' ||
      'JOIN st_order_items d ON d.order_id = o.order_id ' ||
      'WHERE o.customer_id = ' || (MOD(i, 1000) + 1)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl2_' || i || ' */ COUNT(*) FROM st_orders ' ||
      'WHERE order_status = ''' || CHR(65 + MOD(i, 5)) ||
      ''' AND order_date >= DATE ''2026-01-01'' + ' || MOD(i, 180)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl3_' || i || ' */ SUM(d.qty) FROM st_order_items d ' ||
      'JOIN st_products p ON p.product_id = d.product_id ' ||
      'WHERE p.category = ''CAT_' || MOD(i, 10) || ''''
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl4_' || i || ' */ cust_name FROM st_customers ' ||
      'WHERE customer_id = ' || (MOD(i, 1000) + 1)
      INTO v_txt;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl5_' || i || ' */ MAX(s) FROM (' ||
      'SELECT SUM(amount) s FROM st_order_items WHERE qty > ' || MOD(i, 9) ||
      ' GROUP BY product_id)'
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl6_' || i || ' */ COUNT(*) FROM st_customers c ' ||
      'WHERE c.region = ''' ||
      CASE MOD(i, 5) WHEN 0 THEN 'EAST' WHEN 1 THEN 'WEST'
                     WHEN 2 THEN 'NORTH' WHEN 3 THEN 'SOUTH'
                     ELSE 'CENTRAL' END ||
      ''' AND c.segment = ' || MOD(i, 8)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl7_' || i || ' */ AVG(o.channel) FROM st_orders o ' ||
      'WHERE o.customer_id BETWEEN ' || (MOD(i, 900) + 1) ||
      ' AND ' || (MOD(i, 900) + 50)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl8_' || i || ' */ COUNT(*) FROM st_products p ' ||
      'WHERE p.unit_price >= ' || (10 + MOD(i, 50)) ||
      ' AND p.category = ''CAT_' || MOD(i, 10) || ''''
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl9_' || i || ' */ COUNT(*) FROM st_order_items d ' ||
      'WHERE d.amount > ' || (50 + MOD(i, 200)) ||
      ' AND d.product_id = ' || (MOD(i, 200) + 1)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl10_' || i || ' */ COUNT(*) FROM st_orders o ' ||
      'WHERE EXISTS (SELECT 1 FROM st_order_items d ' ||
      'WHERE d.order_id = o.order_id AND d.qty >= ' || (MOD(i, 5) + 1) || ') ' ||
      'AND o.channel = ' || MOD(i, 4)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl11_' || i || ' */ COUNT(*) FROM (' ||
      'SELECT ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY order_id) rn ' ||
      'FROM st_orders WHERE channel = ' || MOD(i, 4) || ') z WHERE z.rn = 1'
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl12_' || i || ' */ COUNT(*) FROM st_orders o ' ||
      'WHERE NOT EXISTS (SELECT 1 FROM st_order_items d ' ||
      'WHERE d.order_id = o.order_id AND d.qty > ' || MOD(i, 9) || ') ' ||
      'AND o.customer_id = ' || (MOD(i, 1000) + 1)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl13_' || i || ' */ COUNT(*) FROM (' ||
      'SELECT customer_id FROM st_orders WHERE channel = ' || MOD(i, 4) ||
      ' UNION ALL SELECT customer_id FROM st_customers WHERE segment = ' ||
      MOD(i, 8) || ')'
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl14_' || i || ' */ COUNT(*) FROM st_orders ' ||
      'WHERE customer_id IN (SELECT customer_id FROM st_customers ' ||
      'WHERE region = ''' ||
      CASE MOD(i, 5) WHEN 0 THEN 'EAST' WHEN 1 THEN 'WEST'
                     WHEN 2 THEN 'NORTH' WHEN 3 THEN 'SOUTH'
                     ELSE 'CENTRAL' END || ''') ' ||
      'AND channel = ' || MOD(i, 4)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl15_' || i || ' */ COUNT(*) FROM st_orders o ' ||
      'JOIN st_customers c ON c.customer_id = o.customer_id ' ||
      'JOIN st_order_items d ON d.order_id = o.order_id ' ||
      'WHERE c.segment = ' || MOD(i, 8) || ' AND d.qty >= ' || (MOD(i, 5) + 1)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl16_' || i || ' */ SUM(DECODE(order_status,''A'',1,0)) FROM st_orders ' ||
      'WHERE TRUNC(order_date) >= DATE ''2026-01-01'' + ' || MOD(i, 180)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl17_' || i || ' */ COUNT(*) FROM st_products p ' ||
      'WHERE p.unit_price > (SELECT AVG(unit_price) FROM st_products ' ||
      'WHERE category = ''CAT_' || MOD(i, 10) || ''')'
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl18_' || i || ' */ COUNT(*) FROM st_order_items ' ||
      'HAVING SUM(amount) > ' || (100 + MOD(i, 500)) ||
      ' AND COUNT(*) > ' || MOD(i, 20)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl19_' || i || ' */ COUNT(*) FROM st_customers c ' ||
      'LEFT JOIN st_orders o ON o.customer_id = c.customer_id ' ||
      'AND o.channel = ' || MOD(i, 4) || ' WHERE c.segment = ' || MOD(i, 8)
      INTO v_n;
    v_small := v_small + 1;

    EXECUTE IMMEDIATE
      'SELECT /* wl20_' || i || ' */ COUNT(*) FROM st_orders o ' ||
      'WHERE o.order_date BETWEEN DATE ''2026-01-01'' + ' || MOD(i, 100) ||
      ' AND DATE ''2026-01-01'' + ' || (MOD(i, 100) + 30) ||
      ' AND o.order_status = ''' || CHR(65 + MOD(i, 5)) || ''''
      INTO v_n;
    v_small := v_small + 1;

    -- named procedures: anonymous block + CALL
    EXECUTE IMMEDIATE
      'BEGIN p_touch_orders(' || (MOD(i, 1000) + 1) || '); END;';
    v_proc := v_proc + 1;

    EXECUTE IMMEDIATE
      'CALL p_price_check(' || (MOD(i, 200) + 1) || ', 9999)';
    v_proc := v_proc + 1;

    -- generated procedures (1000 objects): BEGIN + CALL, rotating names
    EXECUTE IMMEDIATE
      'BEGIN p_stapp_' || LPAD(TO_CHAR(MOD(i - 1, 1000) + 1), 4, '0') ||
      '(' || (MOD(i, 1000) + 1) || '); END;';
    v_proc := v_proc + 1;

    EXECUTE IMMEDIATE
      'CALL p_stapp_' || LPAD(TO_CHAR(MOD(i, 1000) + 1), 4, '0') ||
      '(' || (MOD(i, 200) + 1) || ')';
    v_proc := v_proc + 1;
  END LOOP;

  DBMS_OUTPUT.PUT_LINE('WORKLOAD_OK|from=&wl_from|to=&wl_to|small=' || v_small ||
                       '|proc=' || v_proc);
END;
/

PROMPT Workload complete.
EXIT
