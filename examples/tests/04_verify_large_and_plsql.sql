--------------------------------------------------------------------------------
-- Verify large SQL (~1MB) + PL/SQL / procedure replay behavior
-- Run on TARGET as SQLTESTER
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET TIMING ON
SET LONG 10000000

PROMPT ========== L0: cleanup ==========
BEGIN
  DELETE FROM tbl_st_analysis WHERE tuning_set_name IN ('ST_LARGE_1MB','ST_PLSQL_V');
  DELETE FROM tbl_execution_error WHERE tuning_set_name IN ('ST_LARGE_1MB','ST_PLSQL_V');
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set
     WHERE tuning_set_name IN ('ST_LARGE_1MB','ST_PLSQL_V'));
  DELETE FROM tbl_tuning_set WHERE tuning_set_name IN ('ST_LARGE_1MB','ST_PLSQL_V');
  COMMIT;
END;
/

PROMPT ========== L1: build ~1MB SELECT into SOURCE ==========
DECLARE
  v_sql   CLOB;
  v_pad   VARCHAR2(32767) := RPAD('x', 32767, 'x');
  v_i     PLS_INTEGER;
  v_len   NUMBER;
  v_need  PLS_INTEGER;
BEGIN
  -- SELECT with ~1MB comment (parse/execute still cheap)
  DBMS_LOB.CREATETEMPORARY(v_sql, TRUE);
  DBMS_LOB.APPEND(v_sql, TO_CLOB('SELECT /*+ '));
  v_need := CEIL(1048576 / 32767);  -- ~32 chunks => ~1MB
  FOR v_i IN 1 .. v_need LOOP
    DBMS_LOB.APPEND(v_sql, v_pad);
  END LOOP;
  DBMS_LOB.APPEND(v_sql, TO_CLOB(' */ COUNT(*) c FROM dual'));

  v_len := DBMS_LOB.GETLENGTH(v_sql);
  DBMS_OUTPUT.PUT_LINE('Built SQL length=' || v_len);

  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    executions, is_executable, execution_status, created_date, modified_date
  ) VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_LARGE_1MB', 'largesql00001',
    v_sql, 1,
    'SOURCE', 500000, 400000, 0, 100,
    1, 'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP
  );
  COMMIT;
  DBMS_LOB.FREETEMPORARY(v_sql);
END;
/

SELECT tuning_set_name, sql_id, DBMS_LOB.GETLENGTH(sql_text) sql_len
  FROM tbl_tuning_set
 WHERE tuning_set_name='ST_LARGE_1MB' AND execution_context='SOURCE';

PROMPT ========== L2: EXECUTE large SELECT (same-DB) ==========
BEGIN
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_LARGE_1MB',
    p_timeout_sec     => 120,
    p_select_only     => 'Y',
    p_exec_mode       => 'EXECUTE'
  );
END;
/
SELECT execution_status, COUNT(*),
       MAX(DBMS_LOB.GETLENGTH(sql_text)) max_len
  FROM tbl_tuning_set
 WHERE tuning_set_name='ST_LARGE_1MB' AND execution_context='TARGET'
 GROUP BY execution_status;

SELECT error_type, SUBSTR(error_message,1,200) msg
  FROM tbl_execution_error WHERE tuning_set_name='ST_LARGE_1MB';

PROMPT ========== L3: EXPLAIN large SQL (expect fail if dyn SQL limit) ==========
BEGIN
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_LARGE_1MB' AND execution_context='TARGET';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='ST_LARGE_1MB';
  COMMIT;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_LARGE_1MB',
    p_timeout_sec     => 60,
    p_select_only     => 'Y',
    p_exec_mode       => 'EXPLAIN'
  );
END;
/
SELECT execution_status, COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='ST_LARGE_1MB' AND execution_context='TARGET'
 GROUP BY execution_status;
SELECT error_type, SUBSTR(error_message,1,200) FROM tbl_execution_error
 WHERE tuning_set_name='ST_LARGE_1MB' AND ROWNUM<=3;

PROMPT ========== L4: PL/SQL anonymous + CALL procedure ==========
BEGIN
  EXECUTE IMMEDIATE 'CREATE OR REPLACE PROCEDURE st_probe_proc AS BEGIN NULL; END;';
END;
/

BEGIN
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_PLSQL_V';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_PLSQL_V';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_PLSQL_V';
  COMMIT;

  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    executions, is_executable, execution_status, created_date, modified_date
  ) VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_PLSQL_V', 'plsqlanon0001',
    'BEGIN st_probe_proc; END;', 1,
    'SOURCE', 1000, 1000, 0, 10, 1, 'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP
  );
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    executions, is_executable, execution_status, created_date, modified_date
  ) VALUES (
    seq_tuning_set_id.NEXTVAL, 'ST_PLSQL_V', 'plsqlcall0001',
    'CALL st_probe_proc()', 1,
    'SOURCE', 1000, 1000, 0, 10, 1, 'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP
  );
  COMMIT;
END;
/

PROMPT L4a select_only default Y expect SKIPPED_DML
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => 'ST_PLSQL_V', p_timeout_sec => 10);
END;
/
SELECT sql_id, execution_status FROM tbl_tuning_set
 WHERE tuning_set_name='ST_PLSQL_V' AND execution_context='TARGET' ORDER BY 1;
SELECT error_type, COUNT(*) FROM tbl_execution_error
 WHERE tuning_set_name='ST_PLSQL_V' GROUP BY error_type;

PROMPT L4b select_only N try PL/SQL replay
BEGIN
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_PLSQL_V' AND execution_context='TARGET';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='ST_PLSQL_V';
  COMMIT;
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_PLSQL_V',
    p_timeout_sec     => 10,
    p_select_only     => 'N'
  );
END;
/
SELECT sql_id, execution_status, SUBSTR(error_message,1,120) err
  FROM tbl_tuning_set
 WHERE tuning_set_name='ST_PLSQL_V' AND execution_context='TARGET' ORDER BY 1;
SELECT error_type, SUBSTR(MAX(error_message),1,200) err
  FROM tbl_execution_error
 WHERE tuning_set_name='ST_PLSQL_V' GROUP BY error_type;

PROMPT ========== L5: Pack procedure VALID ==========
SELECT COUNT(*) has_pack FROM user_objects
 WHERE object_name='ST_PACK_TUNING_SET' AND status='VALID';

PROMPT ========== DONE ==========
EXIT
