--------------------------------------------------------------------------------
-- examples/scale_corpus/06_sentinel_trace.sql
-- Trace sentinel workload SQL through the pipeline on Target.
-- For each sentinel marker: captured+transferred (SOURCE ctx) -> executed
-- (TARGET ctx) -> analyzed (tbl_st_analysis). Run as SQLTESTER on Target
-- AFTER 05_scale_regression.sh step 06. &1 = tuning set (default ST_SCALE_E2E).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

DEFINE P_SET = '&1'

PROMPT === sentinel trace: &1 ===

DECLARE
  v_fail NUMBER := 0;

  PROCEDURE chk(p_sentinel VARCHAR2, p_stage VARCHAR2, p_cond BOOLEAN,
                p_detail VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF p_cond THEN
      DBMS_OUTPUT.PUT_LINE('CHECK|'||p_sentinel||'|'||p_stage||'|PASS');
    ELSE
      DBMS_OUTPUT.PUT_LINE('CHECK|'||p_sentinel||'|'||p_stage||'|FAIL|'||p_detail);
      v_fail := v_fail + 1;
    END IF;
  END;

  PROCEDURE trace(p_marker VARCHAR2, p_min_len NUMBER DEFAULT 0) IS
    v_src  NUMBER;
    v_tgt  NUMBER;
    v_anl  NUMBER;
    v_len  NUMBER;
  BEGIN
    SELECT COUNT(*), NVL(MAX(DBMS_LOB.GETLENGTH(sql_text)), 0)
      INTO v_src, v_len
      FROM tbl_tuning_set
     WHERE tuning_set_name = '&P_SET' AND execution_context = 'SOURCE'
       AND sql_text LIKE '%'||p_marker||'%';
    chk(p_marker, 'TRANSFERRED', v_src > 0, 'src='||v_src);
    IF p_min_len > 0 THEN
      chk(p_marker, 'LARGE_LEN', v_len >= p_min_len, 'len='||v_len);
    END IF;

    SELECT COUNT(*) INTO v_tgt
      FROM tbl_tuning_set
     WHERE tuning_set_name = '&P_SET' AND execution_context = 'TARGET'
       AND sql_text LIKE '%'||p_marker||'%'
       AND execution_status IS NOT NULL;
    chk(p_marker, 'EXECUTED', v_tgt > 0, 'tgt='||v_tgt);

    SELECT COUNT(*) INTO v_anl
      FROM tbl_st_analysis a
     WHERE a.tuning_set_name = '&P_SET'
       AND EXISTS (SELECT 1 FROM tbl_tuning_set t
                    WHERE t.tuning_set_name = '&P_SET'
                      AND t.sql_id = a.sql_id
                      AND t.sql_text LIKE '%'||p_marker||'%');
    chk(p_marker, 'ANALYZED', v_anl > 0, 'anl='||v_anl);
  END;
-- Sentinels use the LAST workload chunk (i=1000): highest V$SQL survival odds.
BEGIN
  trace('wl1_1000 */');
  trace('wl7_1000 */');
  trace('wl20_1000 */');
  trace('stapp_large_1m_1', 1000000);

  IF v_fail = 0 THEN
    DBMS_OUTPUT.PUT_LINE('TRACE_RESULT|PASS');
  ELSE
    DBMS_OUTPUT.PUT_LINE('TRACE_RESULT|FAIL|'||v_fail);
  END IF;
END;
/

EXIT
