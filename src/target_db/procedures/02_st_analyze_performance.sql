--------------------------------------------------------------------------------
-- SQL-TESTER v1.3
-- 02_st_analyze_performance.sql
-- Source vs Target 성능 비교 분석
--------------------------------------------------------------------------------
-- Cross-host guidance (see README.md §9):
--   Default metric BUFFER (logical I/O / SQL work) — safer across different servers.
--   Elapsed/CPU alone can look "faster" with a worse plan on faster hardware.
--   EXPLAIN trials: plan compare only (no runtime regress/improve).
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON;
SET ECHO ON;

PROMPT ============================================
PROMPT Creating ST_ANALYZE_PERFORMANCE (v1.3)
PROMPT ============================================

-- Column must exist before CREATE OR REPLACE (static MERGE references it)
DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt
    FROM user_tab_columns
   WHERE table_name = 'TBL_ST_ANALYSIS' AND column_name = 'COMPARE_VERDICT';
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE
      'ALTER TABLE tbl_st_analysis ADD (compare_verdict VARCHAR2(40))';
    DBMS_OUTPUT.PUT_LINE('Added column COMPARE_VERDICT');
  END IF;
END;
/

CREATE OR REPLACE PROCEDURE ST_ANALYZE_PERFORMANCE (
    p_tuning_set_name   IN VARCHAR2,
    p_buffer_threshold  IN NUMBER DEFAULT 5,    -- Buffer Get 증가율 임계값 (%)
    p_elapsed_threshold IN NUMBER DEFAULT 0,    -- Elapsed Time 증가율 임계값 (%)
    p_compare_metric    IN VARCHAR2 DEFAULT 'BUFFER', -- BUFFER|ELAPSED|CPU|DISK (cross-host: BUFFER)
    p_metric_threshold  IN NUMBER DEFAULT NULL  -- primary metric threshold; NULL=>buffer thr / legacy pair
)
AS
    v_analyze_count     NUMBER := 0;
    v_plan_change_count NUMBER := 0;
    v_regress_count     NUMBER := 0;
    v_improved_count    NUMBER := 0;
    v_env_faster_count  NUMBER := 0;
    v_plan_only_count   NUMBER := 0;
    v_start_time        TIMESTAMP := SYSTIMESTAMP;
    v_metric            VARCHAR2(20) := UPPER(TRIM(NVL(p_compare_metric, 'BUFFER')));
    v_metric_thr        NUMBER := NVL(p_metric_threshold, p_buffer_threshold);
    v_primary_pct       NUMBER;

    CURSOR c_analysis IS
        SELECT
            s.sql_id,
            s.tuning_set_name,
            s.plan_hash_value   AS src_plan,
            t.plan_hash_value   AS tgt_plan,
            s.elapsed_time      AS src_elapsed,
            t.elapsed_time      AS tgt_elapsed,
            s.cpu_time          AS src_cpu,
            t.cpu_time          AS tgt_cpu,
            s.buffer_gets       AS src_buffer,
            t.buffer_gets       AS tgt_buffer,
            s.disk_reads        AS src_disk,
            t.disk_reads        AS tgt_disk,
            t.execution_status  AS tgt_status
        FROM tbl_tuning_set s
        INNER JOIN (
            SELECT t1.tuning_set_id, t1.tuning_set_name, t1.sql_id,
                   t1.plan_hash_value, t1.elapsed_time, t1.cpu_time,
                   t1.buffer_gets, t1.disk_reads, t1.execution_status
              FROM tbl_tuning_set t1
             WHERE t1.tuning_set_name = p_tuning_set_name
               AND t1.execution_context = 'TARGET'
               AND t1.execution_status IN ('SUCCESS', 'EXPLAIN')
               AND t1.tuning_set_id = (
                     SELECT MAX(t2.tuning_set_id)
                       FROM tbl_tuning_set t2
                      WHERE t2.tuning_set_name = t1.tuning_set_name
                        AND t2.sql_id = t1.sql_id
                        AND t2.execution_context = 'TARGET'
                        AND t2.execution_status IN ('SUCCESS', 'EXPLAIN')
                   )
        ) t
            ON s.sql_id = t.sql_id
            AND s.tuning_set_name = t.tuning_set_name
        WHERE s.tuning_set_name = p_tuning_set_name
          AND s.execution_context = 'SOURCE'
          AND NVL(s.execution_status, 'SUCCESS') = 'SUCCESS';

BEGIN
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Performance Analysis Start (v1.3)');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Tuning Set: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('Buffer Threshold: ' || p_buffer_threshold || '%');
    DBMS_OUTPUT.PUT_LINE('Elapsed Threshold: ' || p_elapsed_threshold || '%');
    DBMS_OUTPUT.PUT_LINE('Compare Metric: ' || v_metric || ' (thr=' || v_metric_thr || '%)');
    DBMS_OUTPUT.PUT_LINE('Note: cross-host -> prefer BUFFER; Elapsed/CPU can mask worse plans');
    DBMS_OUTPUT.PUT_LINE('============================================');

    IF v_metric NOT IN ('ELAPSED', 'BUFFER', 'CPU', 'DISK') THEN
        RAISE_APPLICATION_ERROR(-20050, 'p_compare_metric must be BUFFER|ELAPSED|CPU|DISK');
    END IF;

    DELETE FROM tbl_st_analysis
    WHERE tuning_set_name = p_tuning_set_name;

    FOR r_anal IN c_analysis LOOP
        DECLARE
            v_buffer_change_pct  NUMBER;
            v_elapsed_change_pct NUMBER;
            v_cpu_change_pct     NUMBER;
            v_disk_change_pct    NUMBER;
            v_is_plan_changed    CHAR(1) := 'N';
            v_is_regress         CHAR(1) := 'N';
            v_verdict            VARCHAR2(40) := 'UNCHANGED';
            v_is_explain         BOOLEAN := (UPPER(NVL(r_anal.tgt_status, 'SUCCESS')) = 'EXPLAIN');
        BEGIN
            v_analyze_count := v_analyze_count + 1;

            IF NVL(r_anal.src_plan, 0) <> NVL(r_anal.tgt_plan, 0) THEN
                v_is_plan_changed := 'Y';
                v_plan_change_count := v_plan_change_count + 1;
            END IF;

            v_buffer_change_pct := CASE
                WHEN NVL(r_anal.src_buffer, 0) = 0 THEN
                    CASE WHEN NVL(r_anal.tgt_buffer, 0) > 0 THEN 100 ELSE 0 END
                ELSE
                    ROUND((NVL(r_anal.tgt_buffer, 0) - r_anal.src_buffer)
                          / r_anal.src_buffer * 100, 2)
            END;

            v_elapsed_change_pct := CASE
                WHEN NVL(r_anal.src_elapsed, 0) = 0 THEN
                    CASE WHEN NVL(r_anal.tgt_elapsed, 0) > 0 THEN 100 ELSE 0 END
                ELSE
                    ROUND((NVL(r_anal.tgt_elapsed, 0) - r_anal.src_elapsed)
                          / r_anal.src_elapsed * 100, 2)
            END;

            v_cpu_change_pct := CASE
                WHEN NVL(r_anal.src_cpu, 0) = 0 THEN
                    CASE WHEN NVL(r_anal.tgt_cpu, 0) > 0 THEN 100 ELSE 0 END
                ELSE
                    ROUND((NVL(r_anal.tgt_cpu, 0) - r_anal.src_cpu)
                          / r_anal.src_cpu * 100, 2)
            END;

            v_disk_change_pct := CASE
                WHEN NVL(r_anal.src_disk, 0) = 0 THEN
                    CASE WHEN NVL(r_anal.tgt_disk, 0) > 0 THEN 100 ELSE 0 END
                ELSE
                    ROUND((NVL(r_anal.tgt_disk, 0) - r_anal.src_disk)
                          / r_anal.src_disk * 100, 2)
            END;

            v_primary_pct := CASE v_metric
                WHEN 'BUFFER'  THEN v_buffer_change_pct
                WHEN 'CPU'     THEN v_cpu_change_pct
                WHEN 'DISK'    THEN v_disk_change_pct
                ELSE v_elapsed_change_pct
            END;

            -- EXPLAIN: plan signal only (CPU/buffer/disk often 0 → false "improved")
            IF v_is_explain THEN
                v_verdict := 'PLAN_ONLY';
                v_plan_only_count := v_plan_only_count + 1;
                IF v_is_plan_changed = 'Y' THEN
                    NULL; -- plan note only; not runtime regress
                END IF;
            ELSE
                -- Dual signal (cross-host): wall-clock better but LIO worse
                IF v_buffer_change_pct > p_buffer_threshold
                   AND (v_elapsed_change_pct < -p_buffer_threshold
                        OR v_cpu_change_pct < -p_buffer_threshold) THEN
                    v_verdict := 'ENV_FASTER_WORSE_SQL';
                    v_is_regress := 'Y';
                    v_regress_count := v_regress_count + 1;
                    v_env_faster_count := v_env_faster_count + 1;
                ELSIF v_is_plan_changed = 'Y'
                      AND v_buffer_change_pct > p_buffer_threshold THEN
                    v_verdict := 'PLAN_REGRESS';
                    v_is_regress := 'Y';
                    v_regress_count := v_regress_count + 1;
                ELSIF p_metric_threshold IS NULL AND v_metric = 'ELAPSED' THEN
                    -- Legacy same-host style: both buffer+elapsed worsen
                    IF v_buffer_change_pct > p_buffer_threshold
                       AND v_elapsed_change_pct > p_elapsed_threshold THEN
                        v_verdict := 'RUNTIME_REGRESS';
                        v_is_regress := 'Y';
                        v_regress_count := v_regress_count + 1;
                    ELSIF v_buffer_change_pct < -p_buffer_threshold
                          AND v_elapsed_change_pct < -p_elapsed_threshold THEN
                        v_verdict := 'IMPROVED';
                        v_improved_count := v_improved_count + 1;
                    ELSIF v_buffer_change_pct > p_buffer_threshold THEN
                        v_verdict := 'LIO_REGRESS';
                        v_is_regress := 'Y';
                        v_regress_count := v_regress_count + 1;
                    END IF;
                ELSE
                    IF v_primary_pct > v_metric_thr THEN
                        v_verdict := CASE
                            WHEN v_metric = 'BUFFER' THEN 'LIO_REGRESS'
                            ELSE 'RUNTIME_REGRESS'
                        END;
                        v_is_regress := 'Y';
                        v_regress_count := v_regress_count + 1;
                    ELSIF v_primary_pct < -v_metric_thr THEN
                        -- Do not call IMPROVED on ELAPSED/CPU if LIO got worse
                        IF v_metric IN ('ELAPSED', 'CPU')
                           AND v_buffer_change_pct > p_buffer_threshold THEN
                            v_verdict := 'ENV_FASTER_WORSE_SQL';
                            v_is_regress := 'Y';
                            v_regress_count := v_regress_count + 1;
                            v_env_faster_count := v_env_faster_count + 1;
                        ELSE
                            v_verdict := 'IMPROVED';
                            v_improved_count := v_improved_count + 1;
                        END IF;
                    ELSIF v_is_plan_changed = 'Y' THEN
                        v_verdict := 'PLAN_CHANGED';
                    END IF;
                END IF;
            END IF;

            MERGE INTO tbl_st_analysis a
            USING (SELECT p_tuning_set_name AS tuning_set_name,
                          r_anal.sql_id AS sql_id FROM DUAL) s
            ON (a.tuning_set_name = s.tuning_set_name AND a.sql_id = s.sql_id)
            WHEN MATCHED THEN
                UPDATE SET
                    a.source_plan_hash = r_anal.src_plan,
                    a.target_plan_hash = r_anal.tgt_plan,
                    a.source_elapsed_time = r_anal.src_elapsed,
                    a.target_elapsed_time = r_anal.tgt_elapsed,
                    a.source_cpu_time = r_anal.src_cpu,
                    a.target_cpu_time = r_anal.tgt_cpu,
                    a.source_buffer_gets = r_anal.src_buffer,
                    a.target_buffer_gets = r_anal.tgt_buffer,
                    a.source_disk_reads = r_anal.src_disk,
                    a.target_disk_reads = r_anal.tgt_disk,
                    a.buffer_get_change_pct = v_buffer_change_pct,
                    a.elapsed_change_pct = v_elapsed_change_pct,
                    a.is_plan_changed = v_is_plan_changed,
                    a.is_performance_regress = v_is_regress,
                    a.compare_verdict = v_verdict,
                    a.analysis_date = SYSTIMESTAMP
            WHEN NOT MATCHED THEN
                INSERT (analysis_id, tuning_set_name, sql_id,
                        source_plan_hash, target_plan_hash,
                        source_elapsed_time, target_elapsed_time,
                        source_cpu_time, target_cpu_time,
                        source_buffer_gets, target_buffer_gets,
                        source_disk_reads, target_disk_reads,
                        buffer_get_change_pct, elapsed_change_pct,
                        is_plan_changed, is_performance_regress,
                        compare_verdict, analysis_date)
                VALUES (seq_analysis_id.NEXTVAL, p_tuning_set_name, r_anal.sql_id,
                        r_anal.src_plan, r_anal.tgt_plan,
                        r_anal.src_elapsed, r_anal.tgt_elapsed,
                        r_anal.src_cpu, r_anal.tgt_cpu,
                        r_anal.src_buffer, r_anal.tgt_buffer,
                        r_anal.src_disk, r_anal.tgt_disk,
                        v_buffer_change_pct, v_elapsed_change_pct,
                        v_is_plan_changed, v_is_regress,
                        v_verdict, SYSTIMESTAMP);

        EXCEPTION WHEN OTHERS THEN
            DBMS_OUTPUT.PUT_LINE('Analysis Error (SQL_ID=' || r_anal.sql_id || '): ' || SQLERRM);
        END;
    END LOOP;

    COMMIT;

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Performance Analysis Complete');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Analyzed Queries: ' || v_analyze_count);
    DBMS_OUTPUT.PUT_LINE('Plan Changed: ' || v_plan_change_count);
    DBMS_OUTPUT.PUT_LINE('Performance Regression: ' || v_regress_count);
    DBMS_OUTPUT.PUT_LINE('ENV_FASTER_WORSE_SQL: ' || v_env_faster_count);
    DBMS_OUTPUT.PUT_LINE('PLAN_ONLY (EXPLAIN): ' || v_plan_only_count);
    DBMS_OUTPUT.PUT_LINE('Performance Improved: ' || v_improved_count);
    DBMS_OUTPUT.PUT_LINE('Elapsed: ' ||
        ROUND(EXTRACT(SECOND FROM (SYSTIMESTAMP - v_start_time)), 2) || ' sec');
    DBMS_OUTPUT.PUT_LINE('============================================');

    IF v_regress_count > 0 THEN
        DBMS_OUTPUT.PUT_LINE('');
        DBMS_OUTPUT.PUT_LINE('WARNING: ' || v_regress_count || ' queries flagged (check compare_verdict)!');
        DBMS_OUTPUT.PUT_LINE('Run ST_GENERATE_REPORT for detailed analysis.');
    END IF;

EXCEPTION WHEN OTHERS THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('ERROR: ' || SQLERRM);
    RAISE;
END ST_ANALYZE_PERFORMANCE;
/

SHOW ERRORS;

PROMPT ST_ANALYZE_PERFORMANCE created successfully.
