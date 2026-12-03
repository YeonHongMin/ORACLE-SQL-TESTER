--------------------------------------------------------------------------------
-- examples/tests/10_select_only_modes.sql
-- Assertive version of the mode matrix in 04_verify_large_and_plsql.sql.
-- Run as SQLTESTER on Target. Set ST_QA_SELMODE:
--   qa_sel  SELECT                 Y->SUCCESS   N->SUCCESS   Q->SUCCESS
--   qa_upd  UPDATE (no-op)         Y->SKIPPED   N->SUCCESS   Q->EXPLAIN
--   qa_blk  PL/SQL block           Y->SKIPPED   N->SUCCESS
--   qa_ins  INSERT..SELECT (no-op) Y->SKIPPED   N->SUCCESS   Q->SUCCESS (query portion)
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER select_only Y/N/Q mode matrix ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;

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

  PROCEDURE reset_target IS
  BEGIN
    DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_SELMODE';
    DELETE FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_QA_SELMODE' AND execution_context = 'TARGET';
    COMMIT;
  END;

  FUNCTION tgt_status(p_sql_id VARCHAR2) RETURN VARCHAR2 IS
    s VARCHAR2(40);
  BEGIN
    SELECT MAX(execution_status) INTO s FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_QA_SELMODE' AND execution_context = 'TARGET'
       AND sql_id = p_sql_id;
    RETURN s;
  END;
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_SELMODE');
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_SELMODE';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_SELMODE';
  COMMIT;

  FOR r IN (
    SELECT 'qa_sel' id, 'SELECT /*qa_selmode*/ 1 FROM dual' txt FROM dual UNION ALL
    SELECT 'qa_upd', 'UPDATE /*qa_selmode*/ st_doc_archive SET author = author WHERE 1 = 0' FROM dual UNION ALL
    SELECT 'qa_blk', 'BEGIN NULL; END;' FROM dual UNION ALL
    SELECT 'qa_ins', 'INSERT /*qa_selmode*/ INTO st_doc_archive (doc_id) SELECT -1 FROM dual WHERE 1 = 0' FROM dual
  ) LOOP
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, execution_context,
      elapsed_time, executions, is_executable)
    VALUES (
      seq_tuning_set_id.NEXTVAL, 'ST_QA_SELMODE', r.id, TO_CLOB(r.txt),
      'SOURCE', 1, 1, 'Y');
  END LOOP;
  COMMIT;

  -- mode Y: only SELECT runs
  reset_target;
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => 'ST_QA_SELMODE',
                        p_timeout_sec => 10, p_select_only => 'Y');
  ok('Y-SELECT-SUCCESS', tgt_status('qa_sel') = 'SUCCESS', 'got='||tgt_status('qa_sel'));
  ok('Y-UPDATE-SKIPPED', tgt_status('qa_upd') = 'SKIPPED_DML', 'got='||tgt_status('qa_upd'));
  ok('Y-PLSQL-SKIPPED',  tgt_status('qa_blk') = 'SKIPPED_DML', 'got='||tgt_status('qa_blk'));
  ok('Y-INSERT-SKIPPED', tgt_status('qa_ins') = 'SKIPPED_DML', 'got='||tgt_status('qa_ins'));

  -- mode N: everything runs
  reset_target;
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => 'ST_QA_SELMODE',
                        p_timeout_sec => 10, p_select_only => 'N');
  ok('N-SELECT-SUCCESS', tgt_status('qa_sel') = 'SUCCESS', 'got='||tgt_status('qa_sel'));
  ok('N-UPDATE-SUCCESS', tgt_status('qa_upd') = 'SUCCESS', 'got='||tgt_status('qa_upd'));
  ok('N-PLSQL-SUCCESS',  tgt_status('qa_blk') = 'SUCCESS', 'got='||tgt_status('qa_blk'));
  ok('N-INSERT-SUCCESS', tgt_status('qa_ins') = 'SUCCESS', 'got='||tgt_status('qa_ins'));

  -- mode Q: INSERT..SELECT runs its query portion; other DML -> EXPLAIN
  reset_target;
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => 'ST_QA_SELMODE',
                        p_timeout_sec => 10, p_select_only => 'Q');
  ok('Q-SELECT-SUCCESS', tgt_status('qa_sel') = 'SUCCESS', 'got='||tgt_status('qa_sel'));
  ok('Q-INSERT-QUERYPORTION', tgt_status('qa_ins') = 'SUCCESS', 'got='||tgt_status('qa_ins'));
  ok('Q-UPDATE-EXPLAIN', tgt_status('qa_upd') = 'EXPLAIN', 'got='||tgt_status('qa_upd'));

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_SELMODE');
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = 'ST_QA_SELMODE';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = 'ST_QA_SELMODE';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name = 'ST_QA_SELMODE';
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'select_only mode tests failed');
  END IF;
END;
/

EXIT
