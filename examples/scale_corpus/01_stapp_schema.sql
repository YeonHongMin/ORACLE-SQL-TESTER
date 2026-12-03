--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 01_stapp_schema.sql
-- Workload corpus schema (run as STAPP on Source AND Target).
-- Deterministic seed data (no DBMS_RANDOM) so Source and Target hold
-- identical rows — required for meaningful replay/comparison.
-- Includes USER PROCEDURES (corpus must cover stored-procedure calls).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

PROMPT === STAPP corpus schema: drop old objects ===
BEGIN
  FOR r IN (SELECT object_name FROM user_objects WHERE object_type = 'PROCEDURE') LOOP
    EXECUTE IMMEDIATE 'DROP PROCEDURE ' || r.object_name;
  END LOOP;
  FOR r IN (SELECT table_name FROM user_tables) LOOP
    EXECUTE IMMEDIATE 'DROP TABLE ' || r.table_name || ' CASCADE CONSTRAINTS';
  END LOOP;
  DBMS_OUTPUT.PUT_LINE('OLD_OBJECTS_DROPPED');
END;
/

PROMPT === Tables ===
CREATE TABLE st_customers (
  customer_id  NUMBER        PRIMARY KEY,
  cust_name    VARCHAR2(60)  NOT NULL,
  region       VARCHAR2(20)  NOT NULL,
  segment      NUMBER        NOT NULL
);

CREATE TABLE st_products (
  product_id   NUMBER        PRIMARY KEY,
  prod_name    VARCHAR2(80)  NOT NULL,
  category     VARCHAR2(30)  NOT NULL,
  unit_price   NUMBER        NOT NULL
);

CREATE TABLE st_orders (
  order_id     NUMBER        PRIMARY KEY,
  customer_id  NUMBER        NOT NULL REFERENCES st_customers(customer_id),
  order_date   DATE          NOT NULL,
  order_status VARCHAR2(1)   NOT NULL,
  channel      NUMBER        NOT NULL
);

CREATE TABLE st_order_items (
  item_id      NUMBER        PRIMARY KEY,
  order_id     NUMBER        NOT NULL REFERENCES st_orders(order_id),
  product_id   NUMBER        NOT NULL REFERENCES st_products(product_id),
  qty          NUMBER        NOT NULL,
  amount       NUMBER        NOT NULL
);

CREATE INDEX st_orders_cust_i   ON st_orders(customer_id);
CREATE INDEX st_orders_status_i ON st_orders(order_status, order_date);
CREATE INDEX st_items_order_i   ON st_order_items(order_id);
CREATE INDEX st_items_prod_i    ON st_order_items(product_id);

PROMPT === Deterministic seed ===
INSERT INTO st_customers
SELECT LEVEL,
       'CUST_' || LEVEL,
       CASE MOD(LEVEL, 5) WHEN 0 THEN 'EAST' WHEN 1 THEN 'WEST'
                          WHEN 2 THEN 'NORTH' WHEN 3 THEN 'SOUTH'
                          ELSE 'CENTRAL' END,
       MOD(LEVEL, 8)
  FROM dual CONNECT BY LEVEL <= 1000;

INSERT INTO st_products
SELECT LEVEL,
       'PROD_' || LEVEL,
       'CAT_' || MOD(LEVEL, 10),
       ROUND(10 + MOD(LEVEL, 990) + MOD(LEVEL, 100) / 100, 2)
  FROM dual CONNECT BY LEVEL <= 200;

INSERT INTO st_orders
SELECT LEVEL,
       MOD(LEVEL - 1, 1000) + 1,
       DATE '2026-01-01' + MOD(LEVEL, 200),
       CHR(65 + MOD(LEVEL, 5)),
       MOD(LEVEL, 4)
  FROM dual CONNECT BY LEVEL <= 5000;

INSERT INTO st_order_items
SELECT LEVEL,
       MOD(LEVEL - 1, 5000) + 1,
       MOD(LEVEL - 1, 200) + 1,
       MOD(LEVEL, 9) + 1,
       ROUND((MOD(LEVEL, 9) + 1) * (10 + MOD(LEVEL, 90)), 2)
  FROM dual CONNECT BY LEVEL <= 20000;

COMMIT;

PROMPT === User procedures (named + generated p_stapp_NNNN) ===
-- Public GitHub/TPC corpora do not ship thousands of Oracle procedures.
-- Generate 1000 distinct STAPP procedures (SELECT-only, deterministic).
CREATE OR REPLACE PROCEDURE p_touch_orders (p_customer_id IN NUMBER) AS
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt
    FROM st_orders WHERE customer_id = p_customer_id;
END p_touch_orders;
/

CREATE OR REPLACE PROCEDURE p_price_check (p_product_id IN NUMBER, p_cap IN NUMBER) AS
  v_price NUMBER;
BEGIN
  SELECT unit_price INTO v_price
    FROM st_products WHERE product_id = p_product_id;
  IF v_price > p_cap THEN
    NULL; -- over-cap branch (no-op, deterministic)
  END IF;
EXCEPTION
  WHEN NO_DATA_FOUND THEN NULL;
END p_price_check;
/

SHOW ERRORS;

DECLARE
  v_n    PLS_INTEGER := 1000;
  v_sql  CLOB;
  v_name VARCHAR2(30);
  v_body VARCHAR2(1000);
  v_ok   NUMBER := 0;
BEGIN
  FOR i IN 1..v_n LOOP
    v_name := 'P_STAPP_' || LPAD(TO_CHAR(i), 4, '0');
    v_body := CASE MOD(i, 10)
      WHEN 0 THEN
        'SELECT COUNT(*) INTO v FROM st_orders WHERE customer_id = p_id'
      WHEN 1 THEN
        'SELECT COUNT(*) INTO v FROM st_products WHERE product_id = MOD(p_id-1,200)+1'
      WHEN 2 THEN
        'SELECT COUNT(*) INTO v FROM st_customers WHERE customer_id = MOD(p_id-1,1000)+1'
      WHEN 3 THEN
        'SELECT COUNT(*) INTO v FROM st_order_items WHERE product_id = MOD(p_id-1,200)+1'
      WHEN 4 THEN
        'SELECT NVL(SUM(qty),0) INTO v FROM st_order_items WHERE order_id = MOD(p_id-1,5000)+1'
      WHEN 5 THEN
        'SELECT COUNT(*) INTO v FROM st_orders o WHERE o.channel = MOD(p_id,4)'
      WHEN 6 THEN
        'SELECT COUNT(*) INTO v FROM st_orders o WHERE EXISTS (SELECT 1 FROM st_order_items d WHERE d.order_id=o.order_id) AND o.customer_id=MOD(p_id-1,1000)+1'
      WHEN 7 THEN
        'SELECT COUNT(*) INTO v FROM st_customers c WHERE c.segment = MOD(p_id,8)'
      WHEN 8 THEN
        'SELECT COUNT(*) INTO v FROM st_products p WHERE p.category = ''CAT_''||MOD(p_id,10)'
      ELSE
        'SELECT COUNT(*) INTO v FROM st_orders WHERE order_status = CHR(65+MOD(p_id,5))'
    END;
    v_sql := 'CREATE OR REPLACE PROCEDURE ' || v_name ||
             ' (p_id IN NUMBER) AS v NUMBER; BEGIN ' || v_body || '; END;';
    EXECUTE IMMEDIATE v_sql;
    v_ok := v_ok + 1;
  END LOOP;
  DBMS_OUTPUT.PUT_LINE('STAPP_PROC_GEN|' || v_ok);
END;
/

PROMPT === Gather stats ===
BEGIN
  DBMS_STATS.GATHER_SCHEMA_STATS(ownname => USER, estimate_percent => 100);
  DBMS_OUTPUT.PUT_LINE('STATS_OK');
END;
/

SELECT 'STAPP_TBL|' || table_name || '|' || num_rows
  FROM user_tables ORDER BY 1;
SELECT 'STAPP_PROC_CNT|' || COUNT(*)
  FROM user_objects WHERE object_type = 'PROCEDURE' AND status = 'VALID';
SELECT 'STAPP_PROC_INV|' || COUNT(*)
  FROM user_objects WHERE object_type = 'PROCEDURE' AND status <> 'VALID';

PROMPT STAPP schema ready.
EXIT
