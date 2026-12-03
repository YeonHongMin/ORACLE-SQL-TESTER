--------------------------------------------------------------------------------
-- examples/tests/08_bind_negative.sql
-- Bind negative paths, deterministic. Run as SQLTESTER on Target.
--   N1 placeholder, no binds        -> MISSING_BIND (health MISSING)
--   N2 2 placeholders, 1 bind       -> health PARTIAL, execute MISSING_BIND
--   N3 CLOB bind                    -> UNSUPPORTED_DATATYPE
--   N4 1 placeholder + NUMBER bind  -> SUCCESS (control)
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER bind negative paths ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_id   NUMBER;
  v_st   VARCHAR2(20);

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

  PROCEDURE add_sql(p_sql_id VARCHAR2, p_text VARCHAR2) IS
  BEGIN
    v_id := seq_tuning_set_id.NEXTVAL;
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, execution_context,
      elapsed_time, executions, is_executable)
    VALUES (
      v_id, 'ST_QA_BINDNEG', p_sql_id, TO_CLOB(p_text), 'SOURCE', 1, 1, 'Y');
  END;

  PROCEDURE add_bind(p_sql_id VARCHAR2, p_pos NUMBER, p_name VARCHAR2,
                     p_code NUMBER, p_dtype VARCHAR2, p_val VARCHAR2) IS
  BEGIN
    INSERT INTO tbl_bind_variables (
      bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
      bind_datatype_code, bind_datatype_name, bind_value, bind_length)
    VALUES (
      seq_bind_var_id.NEXTVAL, v_id, p_sql_id, p_pos, p_name,
      p_code, p_dtype, p_val, NVL(LENGTH(p_val), 0));
  END;

  FUNCTION tgt_status(p_sql_id VARCHAR2) RETURN VARCHAR2 IS
    s VARCHAR2(40);
  BEGIN
    SELECT MAX(execution_status) INTO s FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_QA_BINDNEG' AND execution_context = 'TARGET'
       AND sql_id = p_sql_id;
    RETURN s;
  END;

  FUNCTION health(p_sql_id VARCHAR2) RETURN VARCHAR2 IS
    s VARCHAR2(20);
  BEGIN
    SELECT bind_capture_status INTO s FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_QA_BINDNEG' AND execution_context = 'SOURCE'
       AND sql_id = p_sql_id;
    RETURN s;
  END;
BEGIN
  ST_BIND_UTIL.ensure_columns;
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_BINDNEG');
  DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_BINDNEG';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_BINDNEG';

  add_sql('qa_neg_miss', 'SELECT 1 FROM dual WHERE :A IS NOT NULL AND :B IS NOT NULL');
  add_sql('qa_neg_part', 'SELECT 1 FROM dual WHERE :A IS NOT NULL AND :B IS NOT NULL');
  add_bind('qa_neg_part', 1, ':A', 2, 'NUMBER', '5');
  add_sql('qa_neg_lob',  'SELECT 1 FROM dual WHERE :C IS NOT NULL');
  add_bind('qa_neg_lob', 1, ':C', 112, 'CLOB', 'lobval');
  add_sql('qa_neg_ok',   'SELECT 1 FROM dual WHERE :D IS NOT NULL');
  add_bind('qa_neg_ok',  1, ':D', 2, 'NUMBER', '42');
  COMMIT;

  ST_BIND_UTIL.refresh_health('ST_QA_BINDNEG');

  ST_EXECUTE_TUNING_SET(p_tuning_set_name => 'ST_QA_BINDNEG',
                        p_timeout_sec => 10, p_select_only => 'Y');

  ok('N1-MISSING_BIND', tgt_status('qa_neg_miss') = 'MISSING_BIND',
     'got='||tgt_status('qa_neg_miss'));
  ok('N1-HEALTH-MISSING', health('qa_neg_miss') = 'MISSING', 'got='||health('qa_neg_miss'));
  ok('N2-HEALTH-PARTIAL', health('qa_neg_part') = 'PARTIAL', 'got='||health('qa_neg_part'));
  ok('N2-MISSING_BIND', tgt_status('qa_neg_part') = 'MISSING_BIND',
     'got='||tgt_status('qa_neg_part'));
  ok('N3-UNSUPPORTED_DATATYPE', tgt_status('qa_neg_lob') = 'UNSUPPORTED_DATATYPE',
     'got='||tgt_status('qa_neg_lob'));
  ok('N4-CONTROL-SUCCESS', tgt_status('qa_neg_ok') = 'SUCCESS',
     'got='||tgt_status('qa_neg_ok'));

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_BINDNEG');
  DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_BINDNEG';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_BINDNEG';
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'bind negative tests failed');
  END IF;
END;
/

EXIT
