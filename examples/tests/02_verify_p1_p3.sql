--------------------------------------------------------------------------------
-- Verification suite for P1–P3 features
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET TIMING ON

PROMPT === V1: Install/compile status ===
SELECT object_name, status FROM user_objects
 WHERE object_type='PROCEDURE'
   AND object_name IN (
     'ST_CAPTURE_QUERY_STATS','ST_CAPTURE_AWR_STATS','ST_CLONE_TUNING_SET',
     'ST_EXECUTE_TUNING_SET','ST_ANALYZE_PERFORMANCE','ST_GENERATE_REPORT')
 ORDER BY 1;

PROMPT === V2: Clone ST_TYPE_001 -> ST_TYPE_CLONE ===
BEGIN
  ST_CLONE_TUNING_SET('ST_TYPE_001', 'ST_TYPE_CLONE', 'N');
END;
/
SELECT execution_context, COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='ST_TYPE_CLONE' GROUP BY execution_context;

PROMPT === V3: EXPLAIN mode on clone ===
BEGIN
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_TYPE_CLONE' AND execution_context='TARGET';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='ST_TYPE_CLONE';
  COMMIT;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_TYPE_CLONE',
    p_timeout_sec     => 15,
    p_commit_interval => 50,
    p_select_only     => 'Y',
    p_exec_mode       => 'EXPLAIN'
  );
END;
/
SELECT execution_status, COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='ST_TYPE_CLONE' AND execution_context='TARGET'
 GROUP BY execution_status;

PROMPT === V4: Analyze with CPU metric ===
BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name  => 'ST_TYPE_CLONE',
    p_compare_metric   => 'CPU',
    p_metric_threshold => 5
  );
END;
/
SELECT COUNT(*) analysis_rows FROM tbl_st_analysis WHERE tuning_set_name='ST_TYPE_CLONE';

PROMPT === V5: TEXT report ===
BEGIN
  ST_GENERATE_REPORT(
    p_tuning_set_name => 'ST_TYPE_CLONE',
    p_report_format   => 'TEXT',
    p_directory       => 'ST_REPORT_DIR',
    p_filename        => 'st_type_clone.txt',
    p_top_n           => 10
  );
END;
/

PROMPT === V6: Q mode (query-portion) smoke on DML rows of clone ===
BEGIN
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_TYPE_CLONE' AND execution_context='TARGET';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='ST_TYPE_CLONE';
  COMMIT;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_TYPE_CLONE',
    p_timeout_sec     => 15,
    p_commit_interval => 50,
    p_select_only     => 'Q',
    p_exec_mode       => 'EXECUTE'
  );
END;
/
SELECT execution_status, COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='ST_TYPE_CLONE' AND execution_context='TARGET'
 GROUP BY execution_status;

PROMPT === V7: DISK metric analyze after Q run ===
BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name  => 'ST_TYPE_CLONE',
    p_compare_metric   => 'DISK',
    p_metric_threshold => 5
  );
END;
/
SELECT COUNT(*) disk_analysis_rows FROM tbl_st_analysis WHERE tuning_set_name='ST_TYPE_CLONE';

PROMPT === V8: AWR multi-merge smoke ===
PROMPT (AWR merge verified separately on Source)

EXIT
