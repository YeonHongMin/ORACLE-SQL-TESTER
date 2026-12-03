--------------------------------------------------------------------------------
-- LAB ONLY: transfer via DB Link + execute/analyze/report (Target / SQLTESTER)
-- Placeholders __ST_*__ are substituted by 00_lab_e2e.sh from config_lab.env
-- Manual run: edit DEFINEs below (no machine paths hardcoded in repo intent)
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET VERIFY OFF
SET TIMING ON

DEFINE st_set = '__ST_SET__'
DEFINE st_dblink_using = '__ST_DBLINK_USING__'
DEFINE st_dblink_user  = '__ST_DBLINK_USER__'
DEFINE st_dblink_pass  = '__ST_DBLINK_PASS__'

PROMPT === Ensure DB Link ===
DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM user_db_links WHERE db_link = 'ST_SRC_LINK';
  IF v_cnt > 0 THEN
    EXECUTE IMMEDIATE 'DROP DATABASE LINK ST_SRC_LINK';
  END IF;
  EXECUTE IMMEDIATE
    'CREATE DATABASE LINK ST_SRC_LINK CONNECT TO ' || UPPER('&st_dblink_user') ||
    ' IDENTIFIED BY "&st_dblink_pass" USING ''&st_dblink_using''';
  DBMS_OUTPUT.PUT_LINE('Created ST_SRC_LINK -> &st_dblink_using');
END;
/

PROMPT === Transfer from Source ===
DECLARE
  v_ts   VARCHAR2(128) := '&st_set';
  v_sql  NUMBER := 0;
  v_bind NUMBER := 0;
  v_new  NUMBER;
BEGIN
  DELETE FROM tbl_bind_variables
   WHERE tuning_set_id IN (
     SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = v_ts);
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = v_ts;
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = v_ts;
  DELETE FROM tbl_execution_error WHERE tuning_set_name = v_ts;

  FOR r IN (
    SELECT tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
           sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
           buffer_gets, rows_processed, parse_calls, executions, last_active_time,
           is_executable, execution_status, error_message, created_date, modified_date
      FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name = v_ts AND execution_context = 'SOURCE'
  ) LOOP
    v_new := seq_tuning_set_id.NEXTVAL;
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
      buffer_gets, rows_processed, parse_calls, executions, last_active_time,
      is_executable, execution_status, error_message, created_date, modified_date
    ) VALUES (
      v_new, r.tuning_set_name, r.sql_id, r.sql_text, r.plan_hash_value,
      r.sql_exec_id, r.execution_context, r.elapsed_time, r.cpu_time, r.disk_reads,
      r.buffer_gets, r.rows_processed, r.parse_calls, r.executions, r.last_active_time,
      r.is_executable, r.execution_status, r.error_message, r.created_date, r.modified_date
    );
    v_sql := v_sql + 1;
    INSERT INTO tbl_bind_variables (
      bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
      bind_datatype_code, bind_datatype_name, bind_value, bind_length, created_date
    )
    SELECT seq_bind_var_id.NEXTVAL, v_new, b.sql_id, b.bind_position, b.bind_name,
           b.bind_datatype_code, b.bind_datatype_name, b.bind_value, b.bind_length, b.created_date
      FROM tbl_bind_variables@ST_SRC_LINK b
     WHERE b.tuning_set_id = r.tuning_set_id;
    v_bind := v_bind + SQL%ROWCOUNT;
  END LOOP;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('Transferred SQL=' || v_sql || ' binds=' || v_bind);
END;
/

PROMPT === EXECUTE ===
BEGIN
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => '&st_set',
    p_timeout_sec     => 15,
    p_commit_interval => 20,
    p_select_only     => 'Y'
  );
END;
/

PROMPT === ANALYZE ===
BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name   => '&st_set',
    p_buffer_threshold  => 5,
    p_elapsed_threshold => 0
  );
END;
/

PROMPT === REPORT ===
BEGIN
  ST_GENERATE_REPORT(
    p_tuning_set_name => '&st_set',
    p_report_format   => 'HTML',
    p_directory       => 'ST_REPORT_DIR',
    p_filename        => 'st_lab_001_report.html',
    p_top_n           => 20
  );
END;
/

PROMPT === SUMMARY ===
SELECT execution_context, NVL(execution_status,'NULL') status, COUNT(*) cnt
  FROM tbl_tuning_set WHERE tuning_set_name = '&st_set'
 GROUP BY execution_context, NVL(execution_status,'NULL')
 ORDER BY 1,2;

SELECT COUNT(*) analysis_rows FROM tbl_st_analysis WHERE tuning_set_name = '&st_set';
SELECT error_type, COUNT(*) FROM tbl_execution_error
 WHERE tuning_set_name = '&st_set' GROUP BY error_type ORDER BY 2 DESC;

EXIT
