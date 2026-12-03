--------------------------------------------------------------------------------
-- examples/tests/05_bind_storage.sql
-- v0.1.1: DATE masks, placeholder health, canonical value_string.
-- Run: sqlplus sqltester/<pass>@<db> @examples/tests/05_bind_storage.sql
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER bind storage (v0.1.1) ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_d    DATE;
  v_iso  VARCHAR2(40);
  v_st   VARCHAR2(20);
  v_n    NUMBER;
  v_id   NUMBER;
  v_cur  INTEGER;
  v_rows INTEGER;
  v_got  DATE;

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
BEGIN
  ST_BIND_UTIL.ensure_columns;

  v_d := ST_BIND_UTIL.parse_bind_date('08/18/2026 13:45:01');
  ok('DATE-MMDD', v_d = TO_DATE('2026-08-18 13:45:01','YYYY-MM-DD HH24:MI:SS'),
     TO_CHAR(v_d,'YYYY-MM-DD HH24:MI:SS'));

  v_d := ST_BIND_UTIL.parse_bind_date('2026-08-18 13:45:01');
  ok('DATE-ISO', v_d = TO_DATE('2026-08-18 13:45:01','YYYY-MM-DD HH24:MI:SS'));

  v_iso := ST_BIND_UTIL.canonical_bind_value(NULL, 12, '08/18/2026 13:45:01');
  ok('CANON-DATE', v_iso = '2026-08-18 13:45:01', v_iso);

  ok('PH-NONE', ST_BIND_UTIL.count_distinct_bind_names(TO_CLOB('SELECT 1 FROM DUAL')) = 0);
  ok('PH-TWO', ST_BIND_UTIL.count_distinct_bind_names(
       TO_CLOB('SELECT x FROM t WHERE a=:aid AND b=:bid AND a=:aid')) = 2);

  ok('H-NONE', ST_BIND_UTIL.classify_bind_health(0, 0) = 'NONE');
  ok('H-MISS', ST_BIND_UTIL.classify_bind_health(2, 0) = 'MISSING');
  ok('H-PART', ST_BIND_UTIL.classify_bind_health(2, 1) = 'PARTIAL');
  ok('H-OK',   ST_BIND_UTIL.classify_bind_health(2, 2) = 'COMPLETE');

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_BIND_TEST');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_BIND_TEST';

  v_id := seq_tuning_set_id.NEXTVAL;
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, execution_context,
    elapsed_time, executions, is_executable, execution_status)
  VALUES (
    v_id, 'ST_BIND_TEST', 'aaaaaaaaaaaaa',
    TO_CLOB('SELECT 1 FROM dual WHERE d = :d'),
    'SOURCE', 1, 1, 'Y', 'SUCCESS');

  INSERT INTO tbl_bind_variables (
    bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
    bind_datatype_code, bind_datatype_name, bind_value, bind_length)
  VALUES (
    seq_bind_var_id.NEXTVAL, v_id, 'aaaaaaaaaaaaa', 1, ':D',
    12, 'DATE', '08/18/2026 13:45:01', 7);

  ST_BIND_UTIL.refresh_health('ST_BIND_TEST');
  SELECT bind_capture_status, bind_placeholder_cnt, bind_captured_cnt
    INTO v_st, v_n, v_rows
    FROM tbl_tuning_set WHERE tuning_set_id = v_id;
  ok('HEALTH-ROW', v_st = 'COMPLETE' AND v_n = 1 AND v_rows = 1,
     v_st||' '||v_n||'/'||v_rows);

  v_cur := DBMS_SQL.OPEN_CURSOR;
  DBMS_SQL.PARSE(v_cur, 'SELECT :d FROM dual', DBMS_SQL.NATIVE);
  DBMS_SQL.BIND_VARIABLE(v_cur, ':d',
    ST_BIND_UTIL.parse_bind_date('08/18/2026 13:45:01'));
  DBMS_SQL.DEFINE_COLUMN(v_cur, 1, v_got);
  v_rows := DBMS_SQL.EXECUTE(v_cur);
  IF DBMS_SQL.FETCH_ROWS(v_cur) > 0 THEN
    DBMS_SQL.COLUMN_VALUE(v_cur, 1, v_got);
  END IF;
  DBMS_SQL.CLOSE_CURSOR(v_cur);
  ok('REPLAY-DATE', v_got = TO_DATE('2026-08-18 13:45:01','YYYY-MM-DD HH24:MI:SS'),
     TO_CHAR(v_got,'YYYY-MM-DD HH24:MI:SS'));

  DELETE FROM tbl_bind_variables WHERE tuning_set_id = v_id;
  DELETE FROM tbl_tuning_set WHERE tuning_set_id = v_id;
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'bind storage tests failed');
  END IF;
END;
/

EXIT
