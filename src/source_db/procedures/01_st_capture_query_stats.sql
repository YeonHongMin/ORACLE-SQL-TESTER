--------------------------------------------------------------------------------
-- SQL-TESTER v1.2
-- 01_st_capture_query_stats.sql
-- V$SQL에서 쿼리 및 바인드 변수 수집
--------------------------------------------------------------------------------
-- 실행 위치: SOURCE DB
-- 실행: sqlplus ... @src/source_db/procedures/01_st_capture_query_stats.sql
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON;
SET ECHO ON;

PROMPT ============================================
PROMPT Creating ST_CAPTURE_QUERY_STATS (v1.2)
PROMPT ============================================

CREATE OR REPLACE PROCEDURE ST_CAPTURE_QUERY_STATS (
    p_tuning_set_name IN VARCHAR2 DEFAULT 'DEFAULT_SET',
    p_days            IN NUMBER   DEFAULT 1,
    p_min_elapsed_ms  IN NUMBER   DEFAULT 100,
    p_max_rows        IN NUMBER   DEFAULT 1000,
    p_exclude_schemas IN VARCHAR2 DEFAULT 'SYS,SYSTEM,DBSNMP,SYSMAN,OUTLN,MDSYS,ORDSYS,EXFSYS,WMSYS,APPQOSSYS,APEX_030200,APEX_040000,APEX_040100,APEX_040200,APEX_050000,CTXSYS,XDB,ORDDATA,OLAPSYS,LBACSYS,DVSYS,GSMADMIN_INTERNAL',
    p_include_schemas IN VARCHAR2 DEFAULT NULL,
    p_module_like     IN VARCHAR2 DEFAULT NULL,  -- e.g. 'MyApp%'
    p_action_like     IN VARCHAR2 DEFAULT NULL,  -- e.g. 'batch%'
    -- load_option: INSERT | MERGE (기본 MERGE)
    p_load_option     IN VARCHAR2 DEFAULT 'MERGE',
    -- update_option: REPLACE | ACCUMULATE (기본 ACCUMULATE)
    p_update_option   IN VARCHAR2 DEFAULT 'ACCUMULATE'
)
AS
    v_capture_count     NUMBER := 0;
    v_bind_count        NUMBER := 0;
    v_error_count       NUMBER := 0;
    v_skip_count        NUMBER := 0;
    v_start_time        TIMESTAMP := SYSTIMESTAMP;
    v_sql_text          CLOB;
    v_tuning_set_id     NUMBER;
    v_min_elapsed_us    NUMBER;
    v_bind_dtype_name   VARCHAR2(30);
    v_bind_canon        VARCHAR2(4000);
    v_load_opt          VARCHAR2(20) := UPPER(TRIM(NVL(p_load_option, 'MERGE')));
    v_upd_opt           VARCHAR2(20) := UPPER(TRIM(NVL(p_update_option, 'ACCUMULATE')));
    v_exists            NUMBER;

    --------------------------------------------------------------------------------
    -- v1.2 수정: 서브쿼리로 감싸서 ORDER BY 적용 후 ROWNUM
    -- Oracle에서 ROWNUM은 ORDER BY보다 먼저 적용되므로 서브쿼리 필수
    --------------------------------------------------------------------------------
    CURSOR c_sql_list IS
        SELECT *
        FROM (
            SELECT
                s.sql_id,
                s.sql_fulltext,
                s.plan_hash_value,
                s.elapsed_time,
                s.cpu_time,
                s.disk_reads,       -- v1.2: 정확한 컬럼명 (NOT physical_read_total_count)
                s.buffer_gets,      -- v1.2: 정확한 컬럼명 (NOT logical_reads)
                s.rows_processed,
                s.parse_calls,
                s.executions,
                s.last_active_time,
                s.parsing_schema_name
            FROM v$sql s
            WHERE s.elapsed_time >= v_min_elapsed_us
              AND s.last_active_time >= SYSDATE - p_days
              -- 시스템 쿼리 제외
              AND s.sql_text NOT LIKE '%v$%'
              AND s.sql_text NOT LIKE '%V$%'
              AND s.sql_text NOT LIKE 'EXPLAIN %'
              AND s.sql_text NOT LIKE '%DBMS_%'
              AND s.sql_text NOT LIKE '%UTL_%'
              AND s.sql_text NOT LIKE '%SYS.%'
              AND s.sql_text NOT LIKE '/* SQL Analyze%'
              AND s.sql_text NOT LIKE '%OPT_DYN_SAMP%'
              -- Meta tables (sql_text may be upper/lower) — never replay into the harness
              AND UPPER(s.sql_text) NOT LIKE '%TBL_TUNING_SET%'
              AND UPPER(s.sql_text) NOT LIKE '%TBL_BIND_VARIABLES%'
              AND UPPER(s.sql_text) NOT LIKE '%TBL_ST_ANALYSIS%'
              AND UPPER(s.sql_text) NOT LIKE '%TBL_EXECUTION_ERROR%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_CAPTURE_QUERY_STATS%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_CAPTURE_AWR_STATS%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_EXECUTE_TUNING_SET%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_ANALYZE_PERFORMANCE%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_MERGE_TUNING_SET%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_PACK_TUNING_SET%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_UNPACK_TUNING_SET%'
              AND UPPER(s.sql_text) NOT LIKE '%ST_GENERATE_REPORT%'
              -- 스키마 제외
              AND s.parsing_schema_name NOT IN (
                  SELECT TRIM(REGEXP_SUBSTR(p_exclude_schemas, '[^,]+', 1, LEVEL))
                  FROM DUAL
                  CONNECT BY REGEXP_SUBSTR(p_exclude_schemas, '[^,]+', 1, LEVEL) IS NOT NULL
              )
              -- 스키마 포함 (선택): NULL이면 미적용
              AND (
                  p_include_schemas IS NULL
                  OR TRIM(p_include_schemas) IS NULL
                  OR s.parsing_schema_name IN (
                      SELECT UPPER(TRIM(REGEXP_SUBSTR(p_include_schemas, '[^,]+', 1, LEVEL)))
                      FROM DUAL
                      CONNECT BY REGEXP_SUBSTR(p_include_schemas, '[^,]+', 1, LEVEL) IS NOT NULL
                  )
              )
              AND (p_module_like IS NULL OR TRIM(p_module_like) IS NULL
                   OR NVL(s.module, CHR(0)) LIKE p_module_like)
              AND (p_action_like IS NULL OR TRIM(p_action_like) IS NULL
                   OR NVL(s.action, CHR(0)) LIKE p_action_like)
              AND s.sql_id IS NOT NULL
              AND s.executions > 0
              -- SELECT, INSERT, UPDATE, DELETE, MERGE + PL/SQL block(47) + CALL(170)
              -- 프로시저 호출은 EXECUTE 단계에서 p_select_only가 제어 (Y=skip, N=실행)
              AND s.command_type IN (2, 3, 6, 7, 189, 47, 170)
            ORDER BY s.elapsed_time DESC
        )
        WHERE ROWNUM <= p_max_rows;

    --------------------------------------------------------------------------------
    -- 바인드 변수 커서
    -- Best child = most captured binds, then latest last_captured (ACS-aware).
    -- VALUE_ANYDATA preferred; value_string is fallback (DATE often MM/DD/YYYY).
    --------------------------------------------------------------------------------
    CURSOR c_bind_list(p_sql_id VARCHAR2) IS
        SELECT
            b.position AS bind_position,
            b.name AS bind_name,
            b.datatype AS bind_datatype_code,
            b.value_string AS bind_value_string,
            b.value_anydata AS bind_anydata,
            b.max_length
        FROM v$sql_bind_capture b
        WHERE b.sql_id = p_sql_id
          AND b.child_number = (
              SELECT child_number FROM (
                  SELECT child_number,
                         SUM(CASE WHEN was_captured = 'YES' THEN 1 ELSE 0 END) AS cap_cnt,
                         MAX(last_captured) AS last_cap
                    FROM v$sql_bind_capture
                   WHERE sql_id = p_sql_id
                   GROUP BY child_number
                   ORDER BY cap_cnt DESC, last_cap DESC NULLS LAST, child_number
              )
              WHERE ROWNUM = 1
          )
          AND b.was_captured = 'YES'
        ORDER BY b.position;

BEGIN
    IF v_load_opt NOT IN ('INSERT', 'MERGE', 'UPDATE') THEN
        RAISE_APPLICATION_ERROR(-20020, 'p_load_option must be INSERT|MERGE|UPDATE');
    END IF;
    IF v_upd_opt NOT IN ('REPLACE', 'ACCUMULATE') THEN
        RAISE_APPLICATION_ERROR(-20021, 'p_update_option must be REPLACE|ACCUMULATE');
    END IF;

    v_min_elapsed_us := p_min_elapsed_ms * 1000;
    ST_BIND_UTIL.ensure_columns;

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('SQL Capture Start (MERGE)');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Tuning Set: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('Days: ' || p_days);
    DBMS_OUTPUT.PUT_LINE('Min Elapsed: ' || p_min_elapsed_ms || ' ms');
    DBMS_OUTPUT.PUT_LINE('Max Rows: ' || p_max_rows);
    DBMS_OUTPUT.PUT_LINE('Include Schemas: ' || NVL(p_include_schemas, '(all except exclude)'));
    DBMS_OUTPUT.PUT_LINE('Module LIKE: ' || NVL(p_module_like, '(any)'));
    DBMS_OUTPUT.PUT_LINE('Action LIKE: ' || NVL(p_action_like, '(any)'));
    DBMS_OUTPUT.PUT_LINE('Load Option: ' || v_load_opt);
    DBMS_OUTPUT.PUT_LINE('Update Option: ' || v_upd_opt);
    DBMS_OUTPUT.PUT_LINE('============================================');

    FOR r_sql IN c_sql_list LOOP
        BEGIN
            v_sql_text := r_sql.sql_fulltext;

            IF v_sql_text IS NULL OR DBMS_LOB.GETLENGTH(v_sql_text) = 0 THEN
                CONTINUE;
            END IF;

            SELECT COUNT(*) INTO v_exists
              FROM tbl_tuning_set
             WHERE tuning_set_name = p_tuning_set_name
               AND sql_id = r_sql.sql_id
               AND execution_context = 'SOURCE';

            -- INSERT: skip existing
            IF v_load_opt = 'INSERT' AND v_exists > 0 THEN
                v_skip_count := v_skip_count + 1;
                CONTINUE;
            END IF;

            -- UPDATE only if exists
            IF v_load_opt = 'UPDATE' AND v_exists = 0 THEN
                v_skip_count := v_skip_count + 1;
                CONTINUE;
            END IF;

            IF v_exists = 0 THEN
                INSERT INTO tbl_tuning_set (
                    tuning_set_id, tuning_set_name, sql_id, sql_text,
                    plan_hash_value, execution_context, elapsed_time,
                    cpu_time, disk_reads, buffer_gets,
                    rows_processed, parse_calls, executions,
                    last_active_time, is_executable, execution_status,
                    created_date, modified_date)
                VALUES (
                    seq_tuning_set_id.NEXTVAL, p_tuning_set_name, r_sql.sql_id,
                    r_sql.sql_fulltext, r_sql.plan_hash_value, 'SOURCE',
                    r_sql.elapsed_time, r_sql.cpu_time, r_sql.disk_reads, r_sql.buffer_gets,
                    r_sql.rows_processed, r_sql.parse_calls, r_sql.executions,
                    r_sql.last_active_time, 'Y', 'SUCCESS',
                    SYSTIMESTAMP, SYSTIMESTAMP);
            ELSE
                -- MERGE/UPDATE existing: REPLACE or ACCUMULATE stats
                UPDATE tbl_tuning_set t
                   SET plan_hash_value  = r_sql.plan_hash_value,
                       sql_text         = r_sql.sql_fulltext,
                       elapsed_time     = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.elapsed_time,0) + NVL(r_sql.elapsed_time,0)
                                               ELSE r_sql.elapsed_time END,
                       cpu_time         = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.cpu_time,0) + NVL(r_sql.cpu_time,0)
                                               ELSE r_sql.cpu_time END,
                       disk_reads       = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.disk_reads,0) + NVL(r_sql.disk_reads,0)
                                               ELSE r_sql.disk_reads END,
                       buffer_gets      = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.buffer_gets,0) + NVL(r_sql.buffer_gets,0)
                                               ELSE r_sql.buffer_gets END,
                       rows_processed   = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.rows_processed,0) + NVL(r_sql.rows_processed,0)
                                               ELSE r_sql.rows_processed END,
                       parse_calls      = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.parse_calls,0) + NVL(r_sql.parse_calls,0)
                                               ELSE r_sql.parse_calls END,
                       executions       = CASE WHEN v_upd_opt = 'ACCUMULATE'
                                               THEN NVL(t.executions,0) + NVL(r_sql.executions,0)
                                               ELSE r_sql.executions END,
                       last_active_time = r_sql.last_active_time,
                       modified_date    = SYSTIMESTAMP
                 WHERE t.tuning_set_name = p_tuning_set_name
                   AND t.sql_id = r_sql.sql_id
                   AND t.execution_context = 'SOURCE';
            END IF;

            v_capture_count := v_capture_count + 1;

            -- tuning_set_id 조회
            SELECT tuning_set_id INTO v_tuning_set_id
            FROM tbl_tuning_set
            WHERE sql_id = r_sql.sql_id
              AND tuning_set_name = p_tuning_set_name
              AND execution_context = 'SOURCE';

            -- 바인드 변수 수집
            FOR r_bind IN c_bind_list(r_sql.sql_id) LOOP
                BEGIN
                    v_bind_dtype_name := ST_BIND_UTIL.datatype_name(r_bind.bind_datatype_code);
                    v_bind_canon := ST_BIND_UTIL.canonical_bind_value(
                                        r_bind.bind_anydata,
                                        r_bind.bind_datatype_code,
                                        r_bind.bind_value_string);

                    MERGE INTO tbl_bind_variables b
                    USING (SELECT
                               v_tuning_set_id AS tuning_set_id,
                               r_sql.sql_id AS sql_id,
                               r_bind.bind_position AS bind_position,
                               r_bind.bind_name AS bind_name,
                               r_bind.bind_datatype_code AS bind_datatype_code,
                               v_bind_dtype_name AS bind_datatype_name,
                               v_bind_canon AS bind_value,
                               r_bind.max_length AS bind_length
                           FROM DUAL) s
                    ON (b.tuning_set_id = s.tuning_set_id
                        AND b.bind_position = s.bind_position)
                    WHEN MATCHED THEN
                        UPDATE SET
                            b.bind_name = s.bind_name,
                            b.bind_datatype_code = s.bind_datatype_code,
                            b.bind_datatype_name = s.bind_datatype_name,
                            b.bind_value = s.bind_value,
                            b.bind_length = s.bind_length
                    WHEN NOT MATCHED THEN
                        INSERT (bind_var_id, tuning_set_id, sql_id, bind_position,
                                bind_name, bind_datatype_code, bind_datatype_name,
                                bind_value, bind_length, created_date)
                        VALUES (seq_bind_var_id.NEXTVAL, s.tuning_set_id, s.sql_id,
                                s.bind_position, s.bind_name, s.bind_datatype_code,
                                s.bind_datatype_name, s.bind_value, s.bind_length,
                                SYSTIMESTAMP);

                    v_bind_count := v_bind_count + 1;

                EXCEPTION WHEN OTHERS THEN
                    v_error_count := v_error_count + 1;
                    DBMS_OUTPUT.PUT_LINE('Bind Error (SQL_ID=' || r_sql.sql_id ||
                                         ', Pos=' || r_bind.bind_position || '): ' || SQLERRM);
                END;
            END LOOP;

            -- 진행 상황 출력 (100건마다)
            IF MOD(v_capture_count, 100) = 0 THEN
                DBMS_OUTPUT.PUT_LINE('Progress: ' || v_capture_count || ' SQL captured');
            END IF;

        EXCEPTION WHEN OTHERS THEN
            v_error_count := v_error_count + 1;
            DBMS_OUTPUT.PUT_LINE('SQL Error (SQL_ID=' || r_sql.sql_id || '): ' || SQLERRM);
        END;
    END LOOP;

    COMMIT;
    ST_BIND_UTIL.refresh_health(p_tuning_set_name);

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('SQL Capture Complete');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Captured SQL: ' || v_capture_count);
    DBMS_OUTPUT.PUT_LINE('Captured Binds: ' || v_bind_count);
    DBMS_OUTPUT.PUT_LINE('Skipped (INSERT/UPDATE policy): ' || v_skip_count);
    DBMS_OUTPUT.PUT_LINE('Errors: ' || v_error_count);
    DBMS_OUTPUT.PUT_LINE('Elapsed: ' ||
        ROUND(EXTRACT(SECOND FROM (SYSTIMESTAMP - v_start_time)) +
              EXTRACT(MINUTE FROM (SYSTIMESTAMP - v_start_time)) * 60, 2) || ' sec');
    DBMS_OUTPUT.PUT_LINE('============================================');

EXCEPTION WHEN OTHERS THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('FATAL ERROR: ' || SQLERRM);
    DBMS_OUTPUT.PUT_LINE('Error Stack: ' || DBMS_UTILITY.FORMAT_ERROR_BACKTRACE);
    RAISE;
END ST_CAPTURE_QUERY_STATS;
/

SHOW ERRORS;

PROMPT ST_CAPTURE_QUERY_STATS created successfully.
