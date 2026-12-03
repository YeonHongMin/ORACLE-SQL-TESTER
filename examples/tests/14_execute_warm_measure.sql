--------------------------------------------------------------------------------
-- examples/tests/14_execute_warm_measure.sql
-- Target: p_warm_runs / p_measure_runs — discard warm, average measure,
-- executions column = measure_runs. EXPLAIN ignores warm/measure.
-- Run as SQLTESTER on Target.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER execute warm/measure ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_exec NUMBER;
  v_sts  VARCHAR2(40);
  v_bg   NUMBER;
  v_raised BOOLEAN;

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

  PROCEDURE seed_source IS
  BEGIN
    DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
      SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_WARM');
    DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_WARM';
    DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_WARM';
    DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_WARM';
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, execution_context,
      elapsed_time, executions, is_executable)
    VALUES (
      seq_tuning_set_id.NEXTVAL, 'ST_QA_WARM', 'qa_warm',
      TO_CLOB('SELECT /*qa_warm*/ COUNT(*) FROM dual'),
      'SOURCE', 1, 1, 'Y');
    COMMIT;
  END;

  PROCEDURE reset_target IS
  BEGIN
    DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_WARM';
    DELETE FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_QA_WARM' AND execution_context = 'TARGET';
    COMMIT;
  END;
BEGIN
  seed_source;

  -- warm=0 measure=1 → executions=1
  reset_target;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_QA_WARM',
    p_timeout_sec => 15, p_select_only => 'Y',
    p_warm_runs => 0, p_measure_runs => 1);
  SELECT MAX(executions), MAX(execution_status), MAX(buffer_gets)
    INTO v_exec, v_sts, v_bg
    FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_QA_WARM' AND execution_context = 'TARGET'
     AND sql_id = 'qa_warm';
  ok('W0M1-SUCCESS', v_sts = 'SUCCESS', 'sts='||v_sts);
  ok('W0M1-EXEC=1', v_exec = 1, 'exec='||v_exec);
  ok('W0M1-BUFFER', v_bg IS NOT NULL AND v_bg >= 0, 'bg='||v_bg);

  -- warm=1 measure=2 → executions=2 (metrics averaged over 2)
  reset_target;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_QA_WARM',
    p_timeout_sec => 15, p_select_only => 'Y',
    p_warm_runs => 1, p_measure_runs => 2);
  SELECT MAX(executions), MAX(execution_status)
    INTO v_exec, v_sts
    FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_QA_WARM' AND execution_context = 'TARGET'
     AND sql_id = 'qa_warm';
  ok('W1M2-SUCCESS', v_sts = 'SUCCESS', 'sts='||v_sts);
  ok('W1M2-EXEC=2', v_exec = 2, 'exec='||v_exec);

  -- EXPLAIN: ignore warm/measure; status EXPLAIN, executions stays 1
  reset_target;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_QA_WARM',
    p_timeout_sec => 15, p_select_only => 'Y',
    p_exec_mode => 'EXPLAIN',
    p_warm_runs => 3, p_measure_runs => 3);
  SELECT MAX(executions), MAX(execution_status)
    INTO v_exec, v_sts
    FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_QA_WARM' AND execution_context = 'TARGET'
     AND sql_id = 'qa_warm';
  ok('EXPLAIN-STATUS', v_sts = 'EXPLAIN', 'sts='||v_sts);
  ok('EXPLAIN-EXEC=1', v_exec = 1, 'exec='||v_exec);

  -- bad warm_runs
  v_raised := FALSE;
  BEGIN
    ST_EXECUTE_TUNING_SET(
      p_tuning_set_name => 'ST_QA_WARM',
      p_timeout_sec => 5, p_warm_runs => 6, p_measure_runs => 1);
  EXCEPTION
    WHEN OTHERS THEN
      v_raised := (SQLCODE = -20042);
  END;
  ok('BAD-WARM-RAISE', v_raised, 'expected -20042');

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_WARM');
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_WARM';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_WARM';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_WARM';
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('=== warm/measure summary: pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'warm/measure QA failed: '||v_fail);
  END IF;
END;
/
