--------------------------------------------------------------------------------
-- SQL-TESTER v1.4
-- 04_st_result_view.sql
-- vw_st_analysis_detail : 분석 결과를 SOURCE/TARGET 실행 통계와 조인해
--                         실행당(per-exec) 버퍼/경과 지표까지 제공하는 조회 전용 뷰.
--------------------------------------------------------------------------------
-- 목적(why):
--   운영 규모(예: 120만 캡처 → 10만 plan 변경 → 그 중 2만 buffer get/exec 증가)에서는
--   HTML 리포트만으로는 튜닝 검토 대상 추출이 어렵다.
--   리포트와 동일한 tbl_st_analysis 데이터를 쿼리로 뽑을 수 있게,
--   실행당 지표(buffer_gets / executions)를 함께 노출한다.
-- 주의:
--   - 조회 전용. 어떤 객체도 생성/변경하지 않는다 (SPM·baseline 쓰기 없음).
--   - buffer_get_change_pct는 "총량" 기준(ANALYZE 산출),
--     buffer_per_exec_change_pct는 "실행당" 기준(이 뷰 산출)이다.
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON
SET ECHO ON

PROMPT ============================================
PROMPT Creating vw_st_analysis_detail (read-only)
PROMPT ============================================

CREATE OR REPLACE VIEW vw_st_analysis_detail AS
SELECT
    a.analysis_id,
    a.tuning_set_name,
    a.sql_id,
    a.source_plan_hash,
    a.target_plan_hash,
    a.is_plan_changed,
    a.is_performance_regress,
    a.compare_verdict,
    -- 총량 지표 (ST_ANALYZE_PERFORMANCE 산출)
    a.source_buffer_gets,
    a.target_buffer_gets,
    a.buffer_get_change_pct,
    a.source_elapsed_time,
    a.target_elapsed_time,
    a.elapsed_change_pct,
    a.source_cpu_time,
    a.target_cpu_time,
    a.source_disk_reads,
    a.target_disk_reads,
    -- 실행 횟수 (tbl_tuning_set)
    s.executions                                            AS source_executions,
    t.executions                                            AS target_executions,
    -- 실행당(per-exec) 버퍼
    CASE WHEN NVL(s.executions, 0) > 0
         THEN ROUND(a.source_buffer_gets / s.executions, 2) END  AS source_buffer_per_exec,
    CASE WHEN NVL(t.executions, 0) > 0
         THEN ROUND(a.target_buffer_gets / t.executions, 2) END  AS target_buffer_per_exec,
    -- 실행당 버퍼 변화율 (%) — 양수 = 회귀
    CASE
        WHEN NVL(s.executions, 0) = 0 OR NVL(t.executions, 0) = 0 THEN NULL
        WHEN NVL(a.source_buffer_gets, 0) = 0 THEN
            CASE WHEN NVL(a.target_buffer_gets, 0) > 0 THEN 100 ELSE 0 END
        ELSE ROUND(
                 ( (a.target_buffer_gets / t.executions)
                   - (a.source_buffer_gets / s.executions) )
                 / (a.source_buffer_gets / s.executions) * 100, 2)
    END                                                     AS buffer_per_exec_change_pct,
    a.analysis_date
FROM tbl_st_analysis a
JOIN tbl_tuning_set s
       ON s.tuning_set_name    = a.tuning_set_name
      AND s.sql_id             = a.sql_id
      AND s.execution_context  = 'SOURCE'
JOIN (
        -- ST_ANALYZE_PERFORMANCE와 동일 TARGET 행 선택 (최신 SUCCESS/EXPLAIN).
        -- 상관 MAX 서브쿼리는 대규모에서 반복 스캔을 유발하므로
        -- 분석 함수 1회 스캔으로 대체 (운영 규모 필수).
        SELECT tuning_set_name, sql_id, executions
          FROM (
                SELECT t1.tuning_set_name, t1.sql_id, t1.executions,
                       ROW_NUMBER() OVER (
                         PARTITION BY t1.tuning_set_name, t1.sql_id
                         ORDER BY t1.tuning_set_id DESC
                       ) AS rn
                  FROM tbl_tuning_set t1
                 WHERE t1.execution_context = 'TARGET'
                   AND t1.execution_status IN ('SUCCESS', 'EXPLAIN')
               )
         WHERE rn = 1
     ) t
       ON t.tuning_set_name = a.tuning_set_name
      AND t.sql_id          = a.sql_id;

COMMENT ON TABLE vw_st_analysis_detail IS
  'SQL-TESTER analysis detail (read-only): per-exec buffer metrics for query-driven extraction';

SHOW ERRORS;

PROMPT vw_st_analysis_detail created successfully.
