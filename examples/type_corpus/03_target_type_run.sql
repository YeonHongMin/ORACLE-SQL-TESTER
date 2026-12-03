--------------------------------------------------------------------------------
-- Transfer type tuning set + execute/analyze (Target)
-- Uses ST_SRC_LINK — create if needed via lab e2e / config
-- Transfer uses INSERT…SELECT for CLOB; local seq only (no ORA-02069)
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET TIMING ON

DEFINE st_set = 'ST_TYPE_001'

DECLARE
  v_cnt  NUMBER;
  v_new  NUMBER;
  v_sql  NUMBER := 0;
  v_bind NUMBER := 0;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM user_db_links WHERE db_link LIKE 'ST_SRC_LINK%';
  IF v_cnt = 0 THEN
    RAISE_APPLICATION_ERROR(-20030, 'Create ST_SRC_LINK first (see examples/04_lab_run_target.sql)');
  END IF;

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = '&st_set');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = '&st_set';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = '&st_set';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = '&st_set';

  FOR r IN (
    SELECT tuning_set_id
      FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE'
  ) LOOP
    v_new := seq_tuning_set_id.NEXTVAL;

    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
      buffer_gets, rows_processed, parse_calls, executions, last_active_time,
      is_executable, execution_status, error_message, created_date, modified_date
    )
    SELECT v_new, t.tuning_set_name, t.sql_id, t.sql_text, t.plan_hash_value,
           t.sql_exec_id, 'SOURCE', t.elapsed_time, t.cpu_time, t.disk_reads,
           t.buffer_gets, t.rows_processed, t.parse_calls, t.executions, t.last_active_time,
           t.is_executable, t.execution_status, t.error_message, t.created_date, t.modified_date
      FROM tbl_tuning_set@ST_SRC_LINK t
     WHERE t.tuning_set_id = r.tuning_set_id;

    v_sql := v_sql + SQL%ROWCOUNT;

    FOR b IN (
      SELECT sql_id, bind_position, bind_name, bind_datatype_code,
             bind_datatype_name, bind_value, bind_length, created_date
        FROM tbl_bind_variables@ST_SRC_LINK
       WHERE tuning_set_id = r.tuning_set_id
    ) LOOP
      INSERT INTO tbl_bind_variables (
        bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
        bind_datatype_code, bind_datatype_name, bind_value, bind_length, created_date
      ) VALUES (
        seq_bind_var_id.NEXTVAL, v_new, b.sql_id, b.bind_position, b.bind_name,
        b.bind_datatype_code, b.bind_datatype_name, b.bind_value, b.bind_length, b.created_date
      );
      v_bind := v_bind + 1;
    END LOOP;
  END LOOP;

  COMMIT;
  DBMS_OUTPUT.PUT_LINE('Transferred SQL='||v_sql||' binds='||v_bind);
END;
/

BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => '&st_set', p_timeout_sec => 15,
                        p_commit_interval => 20, p_select_only => 'Y');
END;
/

BEGIN
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name => '&st_set', p_buffer_threshold => 5, p_elapsed_threshold => 0);
END;
/

SELECT execution_context, NVL(execution_status,'NULL') st, COUNT(*) cnt
  FROM tbl_tuning_set WHERE tuning_set_name='&st_set'
 GROUP BY execution_context, NVL(execution_status,'NULL') ORDER BY 1,2;

SELECT error_type, COUNT(*) FROM tbl_execution_error
 WHERE tuning_set_name='&st_set' GROUP BY error_type ORDER BY 2 DESC;

SELECT COUNT(*) analysis_rows FROM tbl_st_analysis WHERE tuning_set_name='&st_set';

EXIT
