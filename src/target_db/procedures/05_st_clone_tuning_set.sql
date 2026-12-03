--------------------------------------------------------------------------------
-- ST_CLONE_TUNING_SET — copy SOURCE (+binds) to a new set name
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON
PROMPT Creating ST_CLONE_TUNING_SET...

CREATE OR REPLACE PROCEDURE ST_CLONE_TUNING_SET (
    p_source_set IN VARCHAR2,
    p_dest_set   IN VARCHAR2,
    p_copy_target IN VARCHAR2 DEFAULT 'N'  -- Y also copy TARGET rows
)
AS
  v_sql    NUMBER := 0;
  v_bind   NUMBER := 0;
  v_new    NUMBER;
  -- Flag as CHAR so it can be used in SQL (PL/SQL BOOLEAN is illegal in SQL)
  v_copy_t CHAR(1) := CASE
                        WHEN UPPER(TRIM(NVL(p_copy_target,'N'))) IN ('Y','YES','1') THEN 'Y'
                        ELSE 'N'
                      END;
BEGIN
  ST_BIND_UTIL.ensure_columns;
  IF p_source_set IS NULL OR p_dest_set IS NULL OR p_source_set = p_dest_set THEN
    RAISE_APPLICATION_ERROR(-20060, 'Invalid source/dest set names');
  END IF;

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = p_dest_set);
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = p_dest_set;
  DELETE FROM tbl_execution_error WHERE tuning_set_name = p_dest_set;
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = p_dest_set;

  FOR r IN (
    SELECT tuning_set_id, sql_id, sql_text, plan_hash_value, sql_exec_id,
           execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
           rows_processed, parse_calls, executions, last_active_time,
           is_executable, execution_status, error_message,
           bind_capture_status, bind_placeholder_cnt, bind_captured_cnt
      FROM tbl_tuning_set
     WHERE tuning_set_name = p_source_set
       AND (execution_context = 'SOURCE'
            OR (v_copy_t = 'Y' AND execution_context = 'TARGET'))
  ) LOOP
    v_new := seq_tuning_set_id.NEXTVAL;
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
      buffer_gets, rows_processed, parse_calls, executions, last_active_time,
      is_executable, execution_status, error_message,
      bind_capture_status, bind_placeholder_cnt, bind_captured_cnt,
      created_date, modified_date
    ) VALUES (
      v_new, p_dest_set, r.sql_id, r.sql_text, r.plan_hash_value,
      r.sql_exec_id, r.execution_context, r.elapsed_time, r.cpu_time, r.disk_reads,
      r.buffer_gets, r.rows_processed, r.parse_calls, r.executions, r.last_active_time,
      r.is_executable, r.execution_status, r.error_message,
      r.bind_capture_status, r.bind_placeholder_cnt, r.bind_captured_cnt,
      SYSTIMESTAMP, SYSTIMESTAMP
    );
    v_sql := v_sql + 1;

    IF r.execution_context = 'SOURCE' THEN
      INSERT INTO tbl_bind_variables (
        bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
        bind_datatype_code, bind_datatype_name, bind_value, bind_length, created_date
      )
      SELECT seq_bind_var_id.NEXTVAL, v_new, b.sql_id, b.bind_position, b.bind_name,
             b.bind_datatype_code, b.bind_datatype_name, b.bind_value, b.bind_length, SYSTIMESTAMP
        FROM tbl_bind_variables b
       WHERE b.tuning_set_id = r.tuning_set_id;
      v_bind := v_bind + SQL%ROWCOUNT;
    END IF;
  END LOOP;

  COMMIT;
  ST_BIND_UTIL.refresh_health(p_dest_set);
  DBMS_OUTPUT.PUT_LINE('Cloned '||p_source_set||' -> '||p_dest_set||
                       ' SQL='||v_sql||' binds='||v_bind);
END ST_CLONE_TUNING_SET;
/
SHOW ERRORS
PROMPT ST_CLONE_TUNING_SET created successfully.
