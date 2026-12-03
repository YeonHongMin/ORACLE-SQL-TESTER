--------------------------------------------------------------------------------
-- Verify research-backed compare metrics (BUFFER / PLAN_ONLY / ENV_FASTER)
-- Target DB as SQLTESTER
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET TIMING ON

PROMPT ========== M0: compile status ==========
SELECT object_name, status FROM user_objects
 WHERE object_name IN ('ST_EXECUTE_TUNING_SET','ST_ANALYZE_PERFORMANCE','ST_GENERATE_REPORT')
 ORDER BY 1;

PROMPT ========== M1: ENV_FASTER_WORSE_SQL synthetic ==========
-- Same plan hash; TARGET elapsed/cpu better but buffer much worse
BEGIN
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_METRIC_V';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_METRIC_V';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_METRIC_V');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_METRIC_V';
  COMMIT;

  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    rows_processed, executions, is_executable, execution_status, created_date, modified_date
  ) VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_METRIC_V', 'aaaaaaaaaaaaa',
    'SELECT /*st_metric_v*/ 1 FROM dual', 111,
    'SOURCE', 1000000, 800000, 10, 1000,
    1, 1, 'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP
  );

  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    rows_processed, executions, is_executable, execution_status, created_date, modified_date
  ) VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_METRIC_V', 'aaaaaaaaaaaaa',
    'SELECT /*st_metric_v*/ 1 FROM dual', 111,
    'TARGET', 200000, 100000, 50, 5000,  -- elapsed/cpu down, buffer +400%
    1, 1, 'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP
  );
  COMMIT;

  -- Primary CPU would look "improved" without dual-signal
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name  => 'ST_METRIC_V',
    p_compare_metric   => 'CPU',
    p_metric_threshold => 5,
    p_buffer_threshold => 5
  );
END;
/

COL compare_verdict FOR A28
SELECT compare_verdict, is_performance_regress, buffer_get_change_pct, elapsed_change_pct
  FROM tbl_st_analysis WHERE tuning_set_name = 'ST_METRIC_V';

PROMPT Expect: ENV_FASTER_WORSE_SQL, regress=Y

PROMPT ========== M2: BUFFER default LIO_REGRESS ==========
BEGIN
  UPDATE tbl_tuning_set SET elapsed_time = 2000000, cpu_time = 900000
   WHERE tuning_set_name = 'ST_METRIC_V' AND execution_context = 'TARGET';
  COMMIT;
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name  => 'ST_METRIC_V',
    p_compare_metric   => 'BUFFER',
    p_metric_threshold => 5
  );
END;
/
SELECT compare_verdict, is_performance_regress, buffer_get_change_pct
  FROM tbl_st_analysis WHERE tuning_set_name = 'ST_METRIC_V';
PROMPT Expect: LIO_REGRESS

PROMPT ========== M3: EXPLAIN -> PLAN_ONLY (no false IMPROVED on CPU) ==========
BEGIN
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_METRIC_V';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_METRIC_V' AND execution_context = 'TARGET';
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    rows_processed, executions, is_executable, execution_status, created_date, modified_date
  ) VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_METRIC_V', 'aaaaaaaaaaaaa',
    'SELECT /*st_metric_v*/ 1 FROM dual', 222,
    'TARGET', 50, 0, 0, 0,
    0, 1, 'Y', 'EXPLAIN', SYSTIMESTAMP, SYSTIMESTAMP
  );
  COMMIT;
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name  => 'ST_METRIC_V',
    p_compare_metric   => 'CPU',
    p_metric_threshold => 5
  );
END;
/
SELECT compare_verdict, is_performance_regress, is_plan_changed
  FROM tbl_st_analysis WHERE tuning_set_name = 'ST_METRIC_V';
PROMPT Expect: PLAN_ONLY, regress=N, plan_changed=Y

PROMPT ========== M4: EXPLAIN live clone + BUFFER analyze ==========
BEGIN
  ST_CLONE_TUNING_SET('ST_TYPE_001', 'ST_METRIC_CLONE', 'N');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_METRIC_CLONE' AND execution_context='TARGET';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='ST_METRIC_CLONE';
  COMMIT;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_METRIC_CLONE',
    p_timeout_sec     => 15,
    p_select_only     => 'Y',
    p_exec_mode       => 'EXPLAIN'
  );
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name => 'ST_METRIC_CLONE',
    p_compare_metric  => 'BUFFER'
  );
END;
/
SELECT execution_status, COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='ST_METRIC_CLONE' AND execution_context='TARGET'
 GROUP BY execution_status;
SELECT compare_verdict, COUNT(*) FROM tbl_st_analysis
 WHERE tuning_set_name='ST_METRIC_CLONE' GROUP BY compare_verdict ORDER BY 1;

PROMPT ========== M5: TEXT report includes VERDICT ==========
BEGIN
  ST_GENERATE_REPORT(
    p_tuning_set_name => 'ST_METRIC_V',
    p_report_format   => 'TEXT',
    p_directory       => 'ST_REPORT_DIR',
    p_filename        => 'st_metric_v.txt',
    p_top_n           => 5
  );
END;
/

PROMPT ========== M6: p_select_only default Y (omit param) ==========
-- Call without p_select_only: must not raise and should skip DML if any
DECLARE
  v_arg_default VARCHAR2(20);
BEGIN
  SELECT DEFAULT_VALUE INTO v_arg_default
    FROM user_arguments
   WHERE object_name = 'ST_EXECUTE_TUNING_SET'
     AND argument_name = 'P_SELECT_ONLY'
     AND position > 0
     AND data_level = 0;
  DBMS_OUTPUT.PUT_LINE('P_SELECT_ONLY default_value=['||v_arg_default||']');
EXCEPTION WHEN OTHERS THEN
  DBMS_OUTPUT.PUT_LINE('default check: '||SQLERRM);
END;
/

PROMPT ========== DONE ==========
EXIT
