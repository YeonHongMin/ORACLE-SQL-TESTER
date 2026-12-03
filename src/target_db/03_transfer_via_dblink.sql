--------------------------------------------------------------------------------
-- SQL-TESTER: transfer SOURCE tuning set via DB Link (lab alternative to datapump)
-- Run as SQLTESTER on TARGET
-- Prerequisite: DB link ST_SRC_LINK -> source SQLTESTER
--
-- Notes:
--   - Do NOT use seq.NEXTVAL inside INSERT…SELECT from @dblink (ORA-02069).
--   - Do NOT SELECT remote CLOB into PL/SQL record (ORA-22992). Use INSERT…SELECT.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET VERIFY OFF

ACCEPT tuning_set_name CHAR PROMPT 'Tuning set name [ST_SET_001]: ' DEFAULT 'ST_SET_001'

PROMPT Transferring via ST_SRC_LINK...

DECLARE
  v_ts   VARCHAR2(128) := '&tuning_set_name';
  v_sql  NUMBER := 0;
  v_bind NUMBER := 0;
  v_new  NUMBER;
BEGIN
  DELETE FROM tbl_bind_variables
   WHERE tuning_set_id IN (
     SELECT tuning_set_id FROM tbl_tuning_set
      WHERE tuning_set_name = v_ts AND execution_context = 'SOURCE');
  DELETE FROM tbl_tuning_set
   WHERE tuning_set_name = v_ts AND execution_context = 'SOURCE';

  -- IDs only from remote (no CLOB in cursor)
  FOR r IN (
    SELECT tuning_set_id
      FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name = v_ts
       AND execution_context = 'SOURCE'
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

    -- Binds: remote SELECT without local sequence; bind one-by-one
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
  DBMS_OUTPUT.PUT_LINE('Transferred SQL=' || v_sql || ' binds=' || v_bind);
END;
/

PROMPT Transfer complete.
EXIT
