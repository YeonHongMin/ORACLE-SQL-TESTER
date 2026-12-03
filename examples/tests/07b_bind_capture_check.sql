--------------------------------------------------------------------------------
-- examples/tests/07b_bind_capture_check.sql
-- Run as SQLTESTER on Source AFTER 07a and ST_CAPTURE_QUERY_STATS for ST_BIND_E2E.
-- v0.1.3: auto-assert ([PASS]/[FAIL] + fail=0 + RAISE) — wired into examples/06_logic_qa.sh.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET PAGES 80 LINES 200
COL sql_id FORMAT A13
COL hint FORMAT A24
COL bind_name FORMAT A12
COL bind_value FORMAT A32
COL dtype FORMAT A12
COL st FORMAT A12

SELECT 'BIND_SQL|' || COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name = 'ST_BIND_E2E' AND execution_context = 'SOURCE'
   AND (sql_text LIKE '%ST_BIND_E2E_NUM%'
     OR sql_text LIKE '%ST_BIND_E2E_DATE%'
     OR sql_text LIKE '%ST_BIND_E2E_VC%');

SELECT tuning_set_id, sql_id,
       CASE
         WHEN sql_text LIKE '%ST_BIND_E2E_NUM%' THEN 'num'
         WHEN sql_text LIKE '%ST_BIND_E2E_DATE%' THEN 'date'
         WHEN sql_text LIKE '%ST_BIND_E2E_VC%' THEN 'vc'
         ELSE 'other'
       END AS hint,
       bind_capture_status AS st,
       bind_placeholder_cnt AS ph,
       bind_captured_cnt AS cap
  FROM tbl_tuning_set
 WHERE tuning_set_name = 'ST_BIND_E2E' AND execution_context = 'SOURCE'
   AND (sql_text LIKE '%ST_BIND_E2E_NUM%'
     OR sql_text LIKE '%ST_BIND_E2E_DATE%'
     OR sql_text LIKE '%ST_BIND_E2E_VC%')
 ORDER BY 3;

SELECT t.sql_id,
       CASE
         WHEN t.sql_text LIKE '%ST_BIND_E2E_NUM%' THEN 'num'
         WHEN t.sql_text LIKE '%ST_BIND_E2E_DATE%' THEN 'date'
         WHEN t.sql_text LIKE '%ST_BIND_E2E_VC%' THEN 'vc'
         ELSE 'other'
       END AS hint,
       b.bind_name, b.bind_datatype_code, b.bind_datatype_name AS dtype,
       b.bind_value
  FROM tbl_tuning_set t
  JOIN tbl_bind_variables b ON b.tuning_set_id = t.tuning_set_id
 WHERE t.tuning_set_name = 'ST_BIND_E2E' AND t.execution_context = 'SOURCE'
   AND (t.sql_text LIKE '%ST_BIND_E2E_NUM%'
     OR t.sql_text LIKE '%ST_BIND_E2E_DATE%'
     OR t.sql_text LIKE '%ST_BIND_E2E_VC%')
 ORDER BY 2, b.bind_position;

SELECT 'HEALTH|' || NVL(bind_capture_status, 'NULL') || '|' || COUNT(*)
  FROM tbl_tuning_set
 WHERE tuning_set_name = 'ST_BIND_E2E' AND execution_context = 'SOURCE'
   AND (sql_text LIKE '%ST_BIND_E2E_NUM%'
     OR sql_text LIKE '%ST_BIND_E2E_DATE%'
     OR sql_text LIKE '%ST_BIND_E2E_VC%')
 GROUP BY bind_capture_status;

-- ================= auto assertions =================
DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_n    NUMBER;
  v_val  VARCHAR2(4000);

  PROCEDURE ok(p_id VARCHAR2, p_cond BOOLEAN, p_detail VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF p_cond THEN
      DBMS_OUTPUT.PUT_LINE('[PASS] '||p_id);
      v_pass := v_pass + 1;
    ELSE
      DBMS_OUTPUT.PUT_LINE('[FAIL] '||p_id||' '||p_detail);
      v_fail := v_fail + 1;
    END IF;
  END;

  FUNCTION bind_val(p_marker VARCHAR2, p_dtype VARCHAR2) RETURN VARCHAR2 IS
    v VARCHAR2(4000);
  BEGIN
    SELECT MAX(b.bind_value) INTO v
      FROM tbl_tuning_set t
      JOIN tbl_bind_variables b ON b.tuning_set_id = t.tuning_set_id
     WHERE t.tuning_set_name = 'ST_BIND_E2E' AND t.execution_context = 'SOURCE'
       AND t.sql_text LIKE '%'||p_marker||'%'
       AND b.bind_datatype_name = p_dtype;
    RETURN v;
  END;
BEGIN
  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_BIND_E2E' AND execution_context = 'SOURCE'
     AND (sql_text LIKE '%ST_BIND_E2E_NUM%'
       OR sql_text LIKE '%ST_BIND_E2E_DATE%'
       OR sql_text LIKE '%ST_BIND_E2E_VC%');
  ok('B1-SQLCOUNT', v_n = 3, 'got='||v_n);

  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_BIND_E2E' AND execution_context = 'SOURCE'
     AND bind_capture_status = 'COMPLETE'
     AND (sql_text LIKE '%ST_BIND_E2E_NUM%'
       OR sql_text LIKE '%ST_BIND_E2E_DATE%'
       OR sql_text LIKE '%ST_BIND_E2E_VC%');
  ok('B2-HEALTH-COMPLETE', v_n = 3, 'got='||v_n);

  v_val := bind_val('ST_BIND_E2E_DATE', 'DATE');
  ok('B3-DATE-CANONICAL', v_val = '2026-08-18 00:00:00', 'got='||v_val);

  v_val := bind_val('ST_BIND_E2E_VC', 'VARCHAR2');
  ok('B4-VARCHAR2', v_val = 'EAST', 'got='||v_val);

  v_val := bind_val('ST_BIND_E2E_NUM', 'NUMBER');
  ok('B5-NUMBER', v_val = '7', 'got='||v_val);

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'bind capture checks failed');
  END IF;
END;
/

EXIT
