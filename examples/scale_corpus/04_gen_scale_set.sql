--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 04_gen_scale_set.sql (run as SQLTESTER on Target)
-- Synthetic production-scale corpus: SOURCE + TARGET rows directly in
-- tbl_tuning_set with EXACT, deterministic bucket ratios so the analysis
-- funnel can be asserted count-for-count.
--
-- Production mapping (docs/07-RESULT-QUERY-EXTRACTION.md):
--   120만 캡처 → 10만 plan_hash_value 변경 → 그 중 2만 buffer get/exec 증가.
--   기본 비율: plan 변경 10% (st_plan_pct), 그 중 per-exec 증가 20% (st_pe_pct).
--
-- Buckets (m = MOD(i,100), boundaries are integer percents of N):
--   A  m < a_pct                       plan changed + per-exec buffer up  (tuning 후보)
--   B  m < plan_pct                   plan changed only
--   C  m < plan_pct + lio_pct         per-exec buffer up, same plan      (LIO 계열)
--   D  m < ... + imp_pct              improved
--   P  m < ... + proc_pct             user procedure call form, neutral
--   E  rest                           unchanged
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

ACCEPT st_set      CHAR   PROMPT 'Tuning set name [ST_SCALE_SYNTH]: ' DEFAULT 'ST_SCALE_SYNTH'
ACCEPT st_n        NUMBER PROMPT 'Total SQL count (multiple of 100) [100000]: ' DEFAULT 100000
ACCEPT st_plan_pct NUMBER PROMPT 'Plan changed pct [10]: '    DEFAULT 10
ACCEPT st_pe_pct   NUMBER PROMPT 'Per-exec-up pct OF plan-changed [20]: ' DEFAULT 20
ACCEPT st_lio_pct  NUMBER PROMPT 'LIO-only pct (no plan change) [5]: '    DEFAULT 5
ACCEPT st_imp_pct  NUMBER PROMPT 'Improved pct [10]: '        DEFAULT 10
ACCEPT st_proc_pct NUMBER PROMPT 'Procedure-call pct [5]: '   DEFAULT 5

DEFINE a_pct = "(&st_plan_pct * &st_pe_pct / 100)"

--------------------------------------------------------------------------------
-- Validate parameters (fail fast)
--------------------------------------------------------------------------------
DECLARE
  v_sum NUMBER;
BEGIN
  IF MOD(&st_n, 100) <> 0 THEN
    RAISE_APPLICATION_ERROR(-20101, 'st_n must be a multiple of 100');
  END IF;
  IF MOD(&st_plan_pct * &st_pe_pct, 100) <> 0 THEN
    RAISE_APPLICATION_ERROR(-20102,
      'st_plan_pct * st_pe_pct must be divisible by 100 (integer bucket)');
  END IF;
  v_sum := &st_plan_pct + &st_lio_pct + &st_imp_pct + &st_proc_pct;
  IF v_sum > 100 THEN
    RAISE_APPLICATION_ERROR(-20103, 'bucket pct sum exceeds 100: ' || v_sum);
  END IF;
  DBMS_OUTPUT.PUT_LINE('PARAMS_OK|n=&st_n|plan=&st_plan_pct|pe=&st_pe_pct' ||
                       '|lio=&st_lio_pct|imp=&st_imp_pct|proc=&st_proc_pct|a=&a_pct');
END;
/

--------------------------------------------------------------------------------
-- Deterministic large-SQL text builder (>=512B tiers incl. >20k sidecar zone)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION st_scale_text (p_i IN NUMBER, p_len IN NUMBER)
RETURN CLOB DETERMINISTIC AS
  v_clob  CLOB;
  v_head  VARCHAR2(200);
  v_token VARCHAR2(60) := ' AND ''p'' = ''p'' /* pad */';
BEGIN
  DBMS_LOB.CREATETEMPORARY(v_clob, TRUE);
  v_head := 'SELECT /* st_scale_' || p_i || ' */ COUNT(*) FROM dual WHERE 1=1';
  DBMS_LOB.WRITEAPPEND(v_clob, LENGTH(v_head), v_head);
  WHILE DBMS_LOB.GETLENGTH(v_clob) < p_len LOOP
    DBMS_LOB.WRITEAPPEND(v_clob, LENGTH(v_token), v_token);
  END LOOP;
  RETURN v_clob;
END st_scale_text;
/

SHOW ERRORS;

--------------------------------------------------------------------------------
-- Clean previous run of this set
--------------------------------------------------------------------------------
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = '&st_set');
  DELETE FROM tbl_st_analysis   WHERE tuning_set_name = '&st_set';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = '&st_set';
  DELETE FROM tbl_tuning_set    WHERE tuning_set_name = '&st_set';
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('CLEANED|&st_set');
END;
/

--------------------------------------------------------------------------------
-- SOURCE rows
--------------------------------------------------------------------------------
DECLARE
  v_t0 TIMESTAMP := SYSTIMESTAMP;
  v_rows NUMBER;
BEGIN
  INSERT /*+ APPEND */ INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
    buffer_gets, rows_processed, parse_calls, executions, last_active_time,
    is_executable, execution_status, created_date, modified_date)
  WITH gen AS (
    SELECT LEVEL AS i FROM dual CONNECT BY LEVEL <= &st_n
  ), calc AS (
    SELECT i,
           MOD(i, 100)                       AS m,
           10 + MOD(i, 91)                   AS e_s,
           50 + MOD(i, 951)                  AS b_s,
           CASE WHEN MOD(i, 1000) = 0 THEN 26000
                WHEN MOD(i, 100)  = 0 THEN 3000
                WHEN MOD(i, 20)   = 0 THEN 620
                ELSE 120 END                 AS txt_len
      FROM gen
  )
  SELECT seq_tuning_set_id.NEXTVAL,
         '&st_set',
         'sy' || LPAD(i, 11, '0'),
         CASE WHEN m >= &st_plan_pct + &st_lio_pct + &st_imp_pct
                   AND m <  &st_plan_pct + &st_lio_pct + &st_imp_pct + &st_proc_pct
              THEN TO_CLOB('BEGIN p_touch_orders(' || i || '); END;')
              ELSE st_scale_text(i, txt_len) END,
         500000 + i,
         NULL, 'SOURCE',
         (e_s * b_s) * 20,
         ROUND((e_s * b_s) * 20 / 2),
         MOD(i, 7),
         e_s * b_s,
         MOD(i, 100),
         1,
         e_s,
         SYSTIMESTAMP,
         'Y', NULL, SYSTIMESTAMP, SYSTIMESTAMP
    FROM calc;
  v_rows := SQL%ROWCOUNT;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('GEN_SOURCE|' || v_rows || '|' ||
    ROUND(EXTRACT(MINUTE FROM (SYSTIMESTAMP - v_t0)) * 60 +
          EXTRACT(SECOND FROM (SYSTIMESTAMP - v_t0)), 1) || 's');
END;
/

--------------------------------------------------------------------------------
-- TARGET rows (bucket-derived stats, execution_status = SUCCESS)
--------------------------------------------------------------------------------
DECLARE
  v_t0 TIMESTAMP := SYSTIMESTAMP;
  v_rows NUMBER;
BEGIN
  INSERT /*+ APPEND */ INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
    buffer_gets, rows_processed, parse_calls, executions, last_active_time,
    is_executable, execution_status, created_date, modified_date)
  WITH gen AS (
    SELECT LEVEL AS i FROM dual CONNECT BY LEVEL <= &st_n
  ), calc AS (
    SELECT i,
           MOD(i, 100)      AS m,
           10 + MOD(i, 91)  AS e_s,
           50 + MOD(i, 951) AS b_s,
           CASE WHEN MOD(i, 100) < &a_pct
                  THEN 1.20 + MOD(i, 51) / 100
                WHEN MOD(i, 100) < &st_plan_pct
                  THEN 0.90 + MOD(i, 15) / 100
                WHEN MOD(i, 100) < &st_plan_pct + &st_lio_pct
                  THEN 1.25 + MOD(i, 26) / 100
                WHEN MOD(i, 100) < &st_plan_pct + &st_lio_pct + &st_imp_pct
                  THEN 0.40 + MOD(i, 10) / 100
                ELSE 1 END   AS f,
           CASE WHEN MOD(i, 100) < &a_pct
                  THEN GREATEST(10 + MOD(i, 91) + MOD(i, 7) - 3, 1)
                ELSE 10 + MOD(i, 91) END AS e_t,
           CASE WHEN MOD(i, 1000) = 0 THEN 26000
                WHEN MOD(i, 100)  = 0 THEN 3000
                WHEN MOD(i, 20)   = 0 THEN 620
                ELSE 120 END AS txt_len
      FROM gen
  )
  SELECT seq_tuning_set_id.NEXTVAL,
         '&st_set',
         'sy' || LPAD(i, 11, '0'),
         CASE WHEN m >= &st_plan_pct + &st_lio_pct + &st_imp_pct
                   AND m <  &st_plan_pct + &st_lio_pct + &st_imp_pct + &st_proc_pct
              THEN TO_CLOB('BEGIN p_touch_orders(' || i || '); END;')
              ELSE st_scale_text(i, txt_len) END,
         500000 + i +
           CASE WHEN m < &a_pct THEN 1
                WHEN m < &st_plan_pct THEN 7
                ELSE 0 END,
         NULL, 'TARGET',
         ROUND(e_t * b_s * f) * 20,
         ROUND(ROUND(e_t * b_s * f) * 20 / 2),
         MOD(i, 7),
         ROUND(e_t * b_s * f),
         MOD(i, 100),
         1,
         e_t,
         SYSTIMESTAMP,
         'Y', 'SUCCESS', SYSTIMESTAMP, SYSTIMESTAMP
    FROM calc;
  v_rows := SQL%ROWCOUNT;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('GEN_TARGET|' || v_rows || '|' ||
    ROUND(EXTRACT(MINUTE FROM (SYSTIMESTAMP - v_t0)) * 60 +
          EXTRACT(SECOND FROM (SYSTIMESTAMP - v_t0)), 1) || 's');
END;
/

--------------------------------------------------------------------------------
-- Refresh optimizer stats (대규모 뷰/추출 쿼리 계획 품질 보장)
--------------------------------------------------------------------------------
BEGIN
  DBMS_STATS.GATHER_TABLE_STATS(USER, 'TBL_TUNING_SET');
  DBMS_STATS.GATHER_TABLE_STATS(USER, 'TBL_ST_ANALYSIS');
  DBMS_OUTPUT.PUT_LINE('STATS_OK');
END;
/

--------------------------------------------------------------------------------
-- Generation summary
--------------------------------------------------------------------------------
SELECT 'GEN_STAT|' || execution_context || '|' || COUNT(*) || '|maxlen=' ||
       MAX(DBMS_LOB.GETLENGTH(sql_text))
  FROM tbl_tuning_set
 WHERE tuning_set_name = '&st_set'
 GROUP BY execution_context;
SELECT 'GEN_LARGE|' ||
       SUM(CASE WHEN DBMS_LOB.GETLENGTH(sql_text) >= 512  THEN 1 ELSE 0 END) ||
       '|ge3000=' ||
       SUM(CASE WHEN DBMS_LOB.GETLENGTH(sql_text) >= 3000 THEN 1 ELSE 0 END) ||
       '|ge26000=' ||
       SUM(CASE WHEN DBMS_LOB.GETLENGTH(sql_text) >= 26000 THEN 1 ELSE 0 END) ||
       '|procform=' ||
       SUM(CASE WHEN sql_text LIKE 'BEGIN p_touch_orders%' THEN 1 ELSE 0 END)
  FROM tbl_tuning_set
 WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE';

DROP FUNCTION st_scale_text;

PROMPT Scale set generation complete.
EXIT
