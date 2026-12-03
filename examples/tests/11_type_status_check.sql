--------------------------------------------------------------------------------
-- examples/tests/11_type_status_check.sql
-- Semantic check of the type corpus pipeline result (set ST_TYPE_001).
-- Run as SQLTESTER on Target AFTER type_corpus/01+02 (Source) + 03 (Target).
-- Deterministic labels (MISSING_BIND / PARTIAL / UNSUPPORTED_DATATYPE) are
-- covered by 08_bind_negative.sql — this file checks the type-corpus flow.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER type corpus semantic check (ST_TYPE_001) ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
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

  FUNCTION tgt_cnt(p_status VARCHAR2) RETURN NUMBER IS
    n NUMBER;
  BEGIN
    SELECT COUNT(*) INTO n FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_TYPE_001' AND execution_context = 'TARGET'
       AND execution_status = p_status;
    RETURN n;
  END;
BEGIN
  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_TYPE_001' AND execution_context = 'SOURCE';
  ok('T1-SOURCE-ROWS-PRESERVED', v_n > 0, 'source='||v_n);

  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_TYPE_001' AND execution_context = 'TARGET';
  ok('T2-TARGET-ROWS', v_n > 0, 'target='||v_n);

  ok('T3-SUCCESS', tgt_cnt('SUCCESS') > 0, 'success='||tgt_cnt('SUCCESS'));
  ok('T4-SKIPPED_DML', tgt_cnt('SKIPPED_DML') > 0, 'skipped='||tgt_cnt('SKIPPED_DML'));

  SELECT COUNT(*) INTO v_n FROM tbl_st_analysis
   WHERE tuning_set_name = 'ST_TYPE_001';
  ok('T5-ANALYSIS-ROWS', v_n > 0, 'analysis='||v_n);

  -- informational: full status distribution (HARNESS_SQL etc. environment-dependent)
  FOR r IN (
    SELECT NVL(execution_status, 'NULL') st, COUNT(*) n
      FROM tbl_tuning_set
     WHERE tuning_set_name = 'ST_TYPE_001' AND execution_context = 'TARGET'
     GROUP BY execution_status ORDER BY 1
  ) LOOP
    DBMS_OUTPUT.PUT_LINE('STATUS|'||r.st||'|'||r.n);
  END LOOP;

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'type corpus checks failed');
  END IF;
END;
/

EXIT
