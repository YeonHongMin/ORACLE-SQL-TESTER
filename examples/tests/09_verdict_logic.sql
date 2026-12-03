--------------------------------------------------------------------------------
-- examples/tests/09_verdict_logic.sql
-- Assertive version of 03_verify_compare_metrics.sql (which stays human-eye).
-- Run as SQLTESTER on Target. Mirrors scenarios M1/M2/M3 with [PASS]/[FAIL].
-- Needs st_doc_archive (type_corpus/01) on Target for the V4 default check.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER verdict logic (compare metrics) ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_ver  VARCHAR2(40);
  v_reg  VARCHAR2(1);
  v_pc   VARCHAR2(1);
  v_n    NUMBER;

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

  PROCEDURE reset_set IS
  BEGIN
    DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_VERDICT';
    DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_VERDICT';
    DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
      SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_VERDICT');
    DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_VERDICT';
    COMMIT;
  END;

  PROCEDURE ins_pair(p_tgt_plan NUMBER, p_tgt_elapsed NUMBER, p_tgt_cpu NUMBER,
                     p_tgt_buffer NUMBER, p_tgt_status VARCHAR2) IS
  BEGIN
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
      rows_processed, executions, is_executable, execution_status,
      created_date, modified_date)
    VALUES (
      seq_tuning_set_id.NEXTVAL, 'ST_QA_VERDICT', 'qa_verd_0001',
      'SELECT /*qa_verdict*/ 1 FROM dual', 111,
      'SOURCE', 1000000, 800000, 10, 1000,
      1, 1, 'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP);
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
      rows_processed, executions, is_executable, execution_status,
      created_date, modified_date)
    VALUES (
      seq_tuning_set_id.NEXTVAL, 'ST_QA_VERDICT', 'qa_verd_0001',
      'SELECT /*qa_verdict*/ 1 FROM dual', p_tgt_plan,
      'TARGET', p_tgt_elapsed, p_tgt_cpu, 50, p_tgt_buffer,
      1, 1, 'Y', p_tgt_status, SYSTIMESTAMP, SYSTIMESTAMP);
    COMMIT;
  END;
BEGIN
  -- V1: same plan, CPU/elapsed better but buffer +400% -> ENV_FASTER_WORSE_SQL
  reset_set;
  ins_pair(111, 200000, 100000, 5000, 'SUCCESS');
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name => 'ST_QA_VERDICT',
    p_compare_metric => 'CPU', p_metric_threshold => 5, p_buffer_threshold => 5);
  SELECT compare_verdict, is_performance_regress INTO v_ver, v_reg
    FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_VERDICT';
  ok('V1-ENV_FASTER_WORSE_SQL', v_ver = 'ENV_FASTER_WORSE_SQL', 'got='||v_ver);
  ok('V1-REGRESS-Y', v_reg = 'Y', 'got='||v_reg);

  -- V2: same rows but elapsed/cpu now worse too, metric BUFFER -> LIO_REGRESS
  UPDATE tbl_tuning_set SET elapsed_time = 2000000, cpu_time = 900000
   WHERE tuning_set_name = 'ST_QA_VERDICT' AND execution_context = 'TARGET';
  COMMIT;
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name => 'ST_QA_VERDICT',
    p_compare_metric => 'BUFFER', p_metric_threshold => 5);
  SELECT compare_verdict INTO v_ver
    FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_VERDICT';
  ok('V2-LIO_REGRESS', v_ver = 'LIO_REGRESS', 'got='||v_ver);

  -- V3: TARGET row from EXPLAIN mode -> PLAN_ONLY, no false IMPROVED
  reset_set;
  ins_pair(222, 50, 0, 0, 'EXPLAIN');
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name => 'ST_QA_VERDICT',
    p_compare_metric => 'CPU', p_metric_threshold => 5);
  SELECT compare_verdict, is_performance_regress, is_plan_changed
    INTO v_ver, v_reg, v_pc
    FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_VERDICT';
  ok('V3-PLAN_ONLY', v_ver = 'PLAN_ONLY', 'got='||v_ver);
  ok('V3-NO-FALSE-REGRESS', v_reg = 'N', 'got='||v_reg);
  ok('V3-PLAN_CHANGED-Y', v_pc = 'Y', 'got='||v_pc);
  SELECT COUNT(*) INTO v_n FROM tbl_st_analysis
   WHERE tuning_set_name = 'ST_QA_VERDICT' AND compare_verdict LIKE '%IMPROVED%';
  ok('V3-NO-FALSE-IMPROVED', v_n = 0, 'got='||v_n);

  -- V4: p_select_only default behaves as 'Y' (omit the param; DML must be skipped)
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_VERDICT';
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, execution_context,
    elapsed_time, executions, is_executable)
  VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_QA_VERDICT', 'qa_verd_dflt',
    TO_CLOB('UPDATE /*qa_verdict*/ st_doc_archive SET author = author WHERE 1 = 0'),
    'SOURCE', 1, 1, 'Y');
  COMMIT;
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => 'ST_QA_VERDICT', p_timeout_sec => 10);
  BEGIN
    SELECT execution_status INTO v_ver FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_QA_VERDICT' AND execution_context = 'TARGET'
       AND sql_id = 'qa_verd_dflt';
    ok('V4-SELECT_ONLY-DEFAULT-Y', v_ver = 'SKIPPED_DML', 'got='||v_ver);
  EXCEPTION WHEN OTHERS THEN
    ok('V4-SELECT_ONLY-DEFAULT-Y', FALSE, SQLERRM);
  END;

  reset_set;

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'verdict logic tests failed');
  END IF;
END;
/

EXIT
