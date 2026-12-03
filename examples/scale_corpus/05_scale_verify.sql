--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 05_scale_verify.sql (run as SQLTESTER on Target)
-- Runs ST_ANALYZE_PERFORMANCE on the synthetic scale set, then asserts the
-- extraction funnel (vw_st_analysis_detail) count-for-count against the
-- deterministic bucket expectations from 04_gen_scale_set.sql.
-- NOTE: per-exec assert threshold 19.5% = 20% bucket boundary minus
--       ROUND(tgt_buffer) tolerance.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

ACCEPT st_set      CHAR   PROMPT 'Tuning set name [ST_SCALE_SYNTH]: ' DEFAULT 'ST_SCALE_SYNTH'
ACCEPT st_n        NUMBER PROMPT 'Total SQL count [100000]: ' DEFAULT 100000
ACCEPT st_plan_pct NUMBER PROMPT 'Plan changed pct [10]: '    DEFAULT 10
ACCEPT st_pe_pct   NUMBER PROMPT 'Per-exec-up pct OF plan-changed [20]: ' DEFAULT 20
ACCEPT st_lio_pct  NUMBER PROMPT 'LIO-only pct [5]: '         DEFAULT 5
ACCEPT st_imp_pct  NUMBER PROMPT 'Improved pct [10]: '        DEFAULT 10
ACCEPT st_proc_pct NUMBER PROMPT 'Procedure-call pct [5]: '   DEFAULT 5

--------------------------------------------------------------------------------
-- 1) Analyze at scale (timed)
--------------------------------------------------------------------------------
DECLARE
  v_t0 TIMESTAMP := SYSTIMESTAMP;
BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name  => '&st_set',
    p_buffer_threshold => 5,
    p_compare_metric   => 'BUFFER',
    p_metric_threshold => 5);
  DBMS_OUTPUT.PUT_LINE('ANALYZE_ELAPSED_SEC|' ||
    ROUND(EXTRACT(MINUTE FROM (SYSTIMESTAMP - v_t0)) * 60 +
          EXTRACT(SECOND FROM (SYSTIMESTAMP - v_t0)), 1));
END;
/

--------------------------------------------------------------------------------
-- 1b) Analyze로 대량 적재된 tbl_st_analysis 통계 갱신
--     (뷰/추출 쿼리의 계획 품질 보장 — 미수집 시 카디널리티 오판으로 폭주)
--------------------------------------------------------------------------------
BEGIN
  DBMS_STATS.GATHER_TABLE_STATS(USER, 'TBL_TUNING_SET');
  DBMS_STATS.GATHER_TABLE_STATS(USER, 'TBL_ST_ANALYSIS');
  DBMS_OUTPUT.PUT_LINE('STATS_OK');
END;
/

--------------------------------------------------------------------------------
-- 2) Count-for-count assertions
--------------------------------------------------------------------------------
DECLARE
  v_thr        CONSTANT NUMBER := 19.5;   -- 20% bucket boundary - rounding tolerance
  v_n          NUMBER := &st_n;
  v_exp_analyzed  NUMBER;
  v_exp_plan      NUMBER;
  v_exp_a         NUMBER;
  v_exp_perexec   NUMBER;
  v_exp_proc      NUMBER;
  v_exp_ge512     NUMBER;
  v_exp_ge3000    NUMBER;
  v_exp_ge26000   NUMBER;
  v_act           NUMBER;
  v_fail          NUMBER := 0;

  PROCEDURE check_val (p_name IN VARCHAR2, p_exp IN NUMBER, p_act IN NUMBER) IS
  BEGIN
    IF NVL(p_act, -1) = p_exp THEN
      DBMS_OUTPUT.PUT_LINE('CHECK|' || p_name || '|exp=' || p_exp ||
                           '|act=' || p_act || '|PASS');
    ELSE
      DBMS_OUTPUT.PUT_LINE('CHECK|' || p_name || '|exp=' || p_exp ||
                           '|act=' || NVL(p_act, -1) || '|FAIL');
      v_fail := v_fail + 1;
    END IF;
  END;
BEGIN
  v_exp_analyzed := v_n;
  v_exp_plan     := v_n * &st_plan_pct / 100;
  v_exp_a        := v_n * &st_plan_pct * &st_pe_pct / 10000;
  v_exp_perexec  := v_exp_a + v_n * &st_lio_pct / 100;
  v_exp_proc     := v_n * &st_proc_pct / 100;
  -- large tiers: TRUNC so small/odd N still asserts cleanly (exact at N%1000=0)
  v_exp_ge512    := TRUNC(v_n / 20);    -- MOD(i,20)=0 tier (includes 100/1000 tiers)
  v_exp_ge3000   := TRUNC(v_n / 100);
  v_exp_ge26000  := TRUNC(v_n / 1000);

  SELECT COUNT(*) INTO v_act FROM tbl_st_analysis
   WHERE tuning_set_name = '&st_set';
  check_val('analyzed_rows', v_exp_analyzed, v_act);

  SELECT COUNT(*) INTO v_act FROM tbl_st_analysis
   WHERE tuning_set_name = '&st_set' AND is_plan_changed = 'Y';
  check_val('plan_changed', v_exp_plan, v_act);

  SELECT COUNT(*) INTO v_act FROM vw_st_analysis_detail
   WHERE tuning_set_name = '&st_set'
     AND is_plan_changed = 'Y'
     AND buffer_per_exec_change_pct >= v_thr;
  check_val('plan_changed_AND_perexec_up', v_exp_a, v_act);

  SELECT COUNT(*) INTO v_act FROM vw_st_analysis_detail
   WHERE tuning_set_name = '&st_set'
     AND buffer_per_exec_change_pct >= v_thr;
  check_val('perexec_up_total', v_exp_perexec, v_act);

  SELECT COUNT(*) INTO v_act FROM tbl_tuning_set
   WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE'
     AND sql_text LIKE 'BEGIN p_touch_orders%';
  check_val('procedure_call_rows', v_exp_proc, v_act);

  SELECT COUNT(*) INTO v_act FROM tbl_tuning_set
   WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE'
     AND DBMS_LOB.GETLENGTH(sql_text) >= 512;
  check_val('sql_ge_512B', v_exp_ge512, v_act);

  SELECT COUNT(*) INTO v_act FROM tbl_tuning_set
   WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE'
     AND DBMS_LOB.GETLENGTH(sql_text) >= 3000;
  check_val('sql_ge_3000B', v_exp_ge3000, v_act);

  SELECT COUNT(*) INTO v_act FROM tbl_tuning_set
   WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE'
     AND DBMS_LOB.GETLENGTH(sql_text) >= 26000;
  check_val('sql_ge_26000B', v_exp_ge26000, v_act);

  IF v_fail = 0 THEN
    DBMS_OUTPUT.PUT_LINE('VERIFY_RESULT|PASS');
  ELSE
    DBMS_OUTPUT.PUT_LINE('VERIFY_RESULT|FAIL|' || v_fail);
  END IF;
END;
/

--------------------------------------------------------------------------------
-- 3) Verdict distribution (informational)
--------------------------------------------------------------------------------
SELECT 'VERDICT|' || compare_verdict || '|' || COUNT(*)
  FROM tbl_st_analysis
 WHERE tuning_set_name = '&st_set'
 GROUP BY compare_verdict
 ORDER BY 1;

PROMPT Scale verify complete.
EXIT
