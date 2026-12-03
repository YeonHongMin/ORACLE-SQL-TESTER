--------------------------------------------------------------------------------
-- SQL-TESTER v1.4
-- 04_st_result_queries.sql
-- 쿼리 기반 결과 추출 — 리포트(HTML/TEXT)와 별도로 tbl_st_analysis 결과를
-- 운영 규모에 맞춰 쿼리로 뽑아내는 런북 스크립트.
--------------------------------------------------------------------------------
-- 실행 (Target DB, SQLTESTER):
--   cd src/target_db
--   sqlplus sqltester/<password>@<target_connect> @04_st_result_queries.sql
--
-- 배경:
--   운영 사례 — 120만 건 캡처 중 10만 건 plan_hash_value 변경,
--   그 중 2만 건은 buffer get/exec(실행당 버퍼) 증가로 튜닝 검토 필요.
--   리포트의 Go/No-Go와 같은 기준을 쿼리로 직접 추출한다.
--
-- 쿼리 목록:
--   Q1 퍼널 요약 (머신 리드 FUNNEL| 라인)      Q2 verdict 분포
--   Q3 튜닝 후보 (plan 변경 ∧ per-exec↑)       Q4 plan 동일 + per-exec↑
--   Q5 plan 변경 워치리스트                    Q6 실행 오류 분포
--   Q7 튜닝 우선순위 (절대 버퍼 증가량)         Q8 이중 회귀 (elapsed+buffer)
--   Q9 개선 TOP                                Q10 실행 횟수 변동
--   Q11 후보 SQL 원문                          Q12 세트 개요 대시보드
--   Q13 결론 (Go/No-Go 판정, CONCLUSION| 라인)
--
-- 필요 객체: vw_st_analysis_detail (01_install_target.sql이 생성)
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON
SET VERIFY OFF
SET LINES 220
SET PAGES 100

ACCEPT tuning_set_name CHAR PROMPT 'Tuning set name: '
ACCEPT min_pct NUMBER PROMPT 'Min buffer/exec increase pct for candidates [5]: ' DEFAULT 5
ACCEPT top_n NUMBER PROMPT 'Top N rows per list [30]: ' DEFAULT 30

COL sql_id            FORMAT A14
COL compare_verdict   FORMAT A22
COL src_ph            FORMAT 99999999999
COL tgt_ph            FORMAT 99999999999
COL src_buf_pe        FORMAT 9999999990.99
COL tgt_buf_pe        FORMAT 9999999990.99
COL perexec_pct       FORMAT 99999990.99
COL total_pct         FORMAT 99999990.99
COL elapsed_pct       FORMAT 99999990.99
COL exec_chg_pct      FORMAT 9999990.9
COL src_exec          FORMAT 999999999
COL tgt_exec          FORMAT 999999999
COL src_buf           FORMAT 99999999999
COL tgt_buf           FORMAT 99999999999
COL buf_delta         FORMAT 99999999999
COL plan_chg          FORMAT A8
COL sql_text_head     FORMAT A60
COL conclusion        FORMAT A80
COL error_type        FORMAT A24

PROMPT ============================================
PROMPT SQL-TESTER result extraction (query-based)
PROMPT Set: &tuning_set_name  |  min pct: &min_pct
PROMPT ============================================

--------------------------------------------------------------------------------
-- Q1. 퍼널 요약 (머신 리드 라인 + 사람 판독 테이블)
--     total → plan_changed → perexec_up → (plan_changed ∧ perexec_up)
--------------------------------------------------------------------------------
SELECT 'FUNNEL|' || tuning_set_name
       || '|' || COUNT(*)
       || '|' || SUM(CASE WHEN is_plan_changed = 'Y' THEN 1 ELSE 0 END)
       || '|' || SUM(CASE WHEN buffer_per_exec_change_pct >= &min_pct THEN 1 ELSE 0 END)
       || '|' || SUM(CASE WHEN is_plan_changed = 'Y'
                           AND buffer_per_exec_change_pct >= &min_pct THEN 1 ELSE 0 END)
       || '|' || SUM(CASE WHEN compare_verdict IN
                           ('LIO_REGRESS','PLAN_REGRESS','RUNTIME_REGRESS','ENV_FASTER_WORSE_SQL')
                          THEN 1 ELSE 0 END) AS machine_line
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
 GROUP BY tuning_set_name;

SELECT
    COUNT(*)                                                            AS total_analyzed,
    SUM(CASE WHEN is_plan_changed = 'Y' THEN 1 ELSE 0 END)              AS plan_changed,
    SUM(CASE WHEN buffer_per_exec_change_pct >= &min_pct
             THEN 1 ELSE 0 END)                                         AS perexec_up,
    SUM(CASE WHEN is_plan_changed = 'Y'
              AND buffer_per_exec_change_pct >= &min_pct
             THEN 1 ELSE 0 END)                                         AS tune_candidates,
    SUM(CASE WHEN compare_verdict IN
              ('LIO_REGRESS','PLAN_REGRESS','RUNTIME_REGRESS','ENV_FASTER_WORSE_SQL')
             THEN 1 ELSE 0 END)                                         AS regress_verdicts,
    SUM(CASE WHEN compare_verdict = 'IMPROVED' THEN 1 ELSE 0 END)       AS improved
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name';

--------------------------------------------------------------------------------
-- Q2. Verdict 분포 (리포트 KPI와 동일 기준)
--------------------------------------------------------------------------------
SELECT compare_verdict, COUNT(*) AS cnt
  FROM tbl_st_analysis
 WHERE tuning_set_name = '&tuning_set_name'
 GROUP BY compare_verdict
 ORDER BY 2 DESC, 1;

--------------------------------------------------------------------------------
-- Q3. 튜닝 검토 후보 — plan 변경 + 실행당 버퍼 증가 (운영 사례의 "2만 건" 버킷)
--------------------------------------------------------------------------------
SELECT sql_id,
       source_plan_hash  AS src_ph,
       target_plan_hash  AS tgt_ph,
       source_buffer_per_exec AS src_buf_pe,
       target_buffer_per_exec AS tgt_buf_pe,
       buffer_per_exec_change_pct AS perexec_pct,
       buffer_get_change_pct      AS total_pct,
       compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND is_plan_changed = 'Y'
   AND buffer_per_exec_change_pct >= &min_pct
 ORDER BY buffer_per_exec_change_pct DESC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q4. plan은 그대로인데 실행당 버퍼 증가 — 일량/인덱스/데이터 변화 신호
--------------------------------------------------------------------------------
SELECT sql_id,
       source_buffer_per_exec AS src_buf_pe,
       target_buffer_per_exec AS tgt_buf_pe,
       buffer_per_exec_change_pct AS perexec_pct,
       buffer_get_change_pct      AS total_pct,
       compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND NVL(is_plan_changed, 'N') = 'N'
   AND buffer_per_exec_change_pct >= &min_pct
 ORDER BY buffer_per_exec_change_pct DESC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q5. plan 변경 목록 (버퍼 무관 워치리스트)
--------------------------------------------------------------------------------
SELECT sql_id,
       source_plan_hash AS src_ph,
       target_plan_hash AS tgt_ph,
       buffer_per_exec_change_pct AS perexec_pct,
       compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND is_plan_changed = 'Y'
 ORDER BY buffer_per_exec_change_pct DESC NULLS LAST
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q6. 실행 오류 분포
--------------------------------------------------------------------------------
SELECT error_type, COUNT(*) AS cnt
  FROM tbl_execution_error
 WHERE tuning_set_name = '&tuning_set_name'
 GROUP BY error_type
 ORDER BY 2 DESC, 1;

--------------------------------------------------------------------------------
-- Q7. 튜닝 우선순위 TOP — 절대 버퍼 증가량 순 (비율 아닌 영향량 기준)
--------------------------------------------------------------------------------
SELECT sql_id,
       is_plan_changed AS plan_chg,
       source_buffer_gets AS src_buf,
       target_buffer_gets AS tgt_buf,
       target_buffer_gets - source_buffer_gets AS buf_delta,
       buffer_per_exec_change_pct AS perexec_pct,
       compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND target_buffer_gets > source_buffer_gets
 ORDER BY target_buffer_gets - source_buffer_gets DESC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q8. 이중 회귀 — 경과 시간·버퍼 동시 증가 (체감·일량 모두 악화)
--------------------------------------------------------------------------------
SELECT sql_id,
       buffer_per_exec_change_pct AS perexec_pct,
       elapsed_change_pct         AS elapsed_pct,
       compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND buffer_per_exec_change_pct >= &min_pct
   AND elapsed_change_pct >= &min_pct
 ORDER BY buffer_per_exec_change_pct DESC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q9. 개선 TOP — 개선 확인용 (역회귀 없는지 검토)
--------------------------------------------------------------------------------
SELECT sql_id,
       buffer_per_exec_change_pct AS perexec_pct,
       compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND compare_verdict = 'IMPROVED'
 ORDER BY buffer_per_exec_change_pct ASC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q10. 실행 횟수 변동 — 워크로드 형태 변화 신호
--------------------------------------------------------------------------------
SELECT sql_id,
       source_executions AS src_exec,
       target_executions AS tgt_exec,
       CASE WHEN NVL(source_executions, 0) = 0 THEN NULL
            ELSE ROUND((target_executions - source_executions)
                       / source_executions * 100, 1) END AS exec_chg_pct,
       buffer_per_exec_change_pct AS perexec_pct
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name'
   AND NVL(source_executions, 0) <> NVL(target_executions, 0)
 ORDER BY ABS(NVL(target_executions, 0) - NVL(source_executions, 0)) DESC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q11. 후보 SQL 원문 — 튜닝 검토 후보의 SOURCE SQL 본문(선두 100자)
--------------------------------------------------------------------------------
SELECT t.sql_id,
       DBMS_LOB.SUBSTR(t.sql_text, 100, 1) AS sql_text_head
  FROM tbl_tuning_set t
  JOIN vw_st_analysis_detail v
    ON v.tuning_set_name = t.tuning_set_name AND v.sql_id = t.sql_id
 WHERE t.tuning_set_name = '&tuning_set_name'
   AND t.execution_context = 'SOURCE'
   AND v.is_plan_changed = 'Y'
   AND v.buffer_per_exec_change_pct >= &min_pct
 ORDER BY v.buffer_per_exec_change_pct DESC
 FETCH FIRST &top_n ROWS ONLY;

--------------------------------------------------------------------------------
-- Q12. 세트 개요 — 모든 튜닝 세트 대시보드
--------------------------------------------------------------------------------
SELECT tuning_set_name,
       COUNT(*) AS analyzed,
       SUM(CASE WHEN is_plan_changed = 'Y' THEN 1 ELSE 0 END)          AS plan_changed,
       SUM(CASE WHEN is_performance_regress = 'Y' THEN 1 ELSE 0 END)   AS regress,
       TO_CHAR(MAX(analysis_date), 'YYYY-MM-DD HH24:MI')               AS last_analysis
  FROM tbl_st_analysis
 GROUP BY tuning_set_name
 ORDER BY 1;

--------------------------------------------------------------------------------
-- Q13. 결론 — Go/No-Go 판정 (docs/06-REPORT-KPI.md Decision 기준과 동일)
--------------------------------------------------------------------------------
SELECT 'CONCLUSION|' ||
       CASE
         WHEN SUM(CASE WHEN compare_verdict IN
                        ('LIO_REGRESS','PLAN_REGRESS','RUNTIME_REGRESS','ENV_FASTER_WORSE_SQL')
                       THEN 1 ELSE 0 END) > 0 THEN 'NO-GO'
         WHEN SUM(CASE WHEN is_performance_regress = 'Y' THEN 1 ELSE 0 END) > 0 THEN 'REVIEW'
         ELSE 'GO'
       END
       || '|regress=' ||
       SUM(CASE WHEN compare_verdict IN
                 ('LIO_REGRESS','PLAN_REGRESS','RUNTIME_REGRESS','ENV_FASTER_WORSE_SQL')
                THEN 1 ELSE 0 END)
       || '|tune_candidates=' ||
       SUM(CASE WHEN is_plan_changed = 'Y'
                 AND buffer_per_exec_change_pct >= &min_pct THEN 1 ELSE 0 END)
       || '|set=&tuning_set_name' AS conclusion
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = '&tuning_set_name';

PROMPT ============================================
PROMPT Extraction complete.
PROMPT Go/No-Go 기준: docs/06-REPORT-KPI.md (Decision · 승인 훅)
PROMPT ============================================
EXIT
