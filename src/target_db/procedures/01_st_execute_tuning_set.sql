--------------------------------------------------------------------------------
-- SQL-TESTER
-- 01_st_execute_tuning_set.sql
-- 튜닝셋의 SQL을 실제 실행하여 성능 측정 (핵심 프로시저)
--------------------------------------------------------------------------------
-- 실행 위치: TARGET DB
-- 실행: sqlplus ... @src/target_db/procedures/01_st_execute_tuning_set.sql
--
-- v1.4:
--  11. p_warm_runs / p_measure_runs — buffer warm (discard) then measure (average)
-- v1.3:
--   8. p_timeout_sec wall-clock enforce (post-EXECUTE + SELECT fetch loop)
--   9. p_select_only=Y skips INSERT/UPDATE/DELETE/MERGE/DDL
--  10. HARNESS_SQL / MISSING_BIND guards
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON;
SET ECHO ON;

PROMPT ============================================
PROMPT Creating ST_EXECUTE_TUNING_SET (v1.4)
PROMPT ============================================

CREATE OR REPLACE PROCEDURE ST_EXECUTE_TUNING_SET (
    p_tuning_set_name IN VARCHAR2,
    p_timeout_sec     IN NUMBER DEFAULT 30,
    p_commit_interval IN NUMBER DEFAULT 100,
    p_select_only     IN VARCHAR2 DEFAULT 'Y',  -- Y=skip DML | N=full | Q=query-portion/EXPLAIN for DML
    p_exec_mode       IN VARCHAR2 DEFAULT 'EXECUTE',  -- EXECUTE | EXPLAIN
    p_warm_runs       IN NUMBER DEFAULT 1,   -- discard runs (buffer warm); 0=no warm
    p_measure_runs    IN NUMBER DEFAULT 1    -- counted runs; metrics = average
)
AS
    --------------------------------------------------------------------------------
    -- 변수 선언
    --------------------------------------------------------------------------------
    v_execute_count     NUMBER := 0;
    v_success_count     NUMBER := 0;
    v_error_count       NUMBER := 0;
    v_start_time        TIMESTAMP := SYSTIMESTAMP;

    v_sql_text          CLOB;
    v_cursor            INTEGER;
    v_rows              INTEGER;
    v_error_code        NUMBER;
    v_error_msg         VARCHAR2(1000);
    v_error_type        VARCHAR2(50);
    v_is_select         BOOLEAN;
    v_select_mode       VARCHAR2(1) := UPPER(SUBSTR(TRIM(NVL(p_select_only, 'Y')), 1, 1));
    v_exec_mode         VARCHAR2(20) := UPPER(TRIM(NVL(p_exec_mode, 'EXECUTE')));
    v_fetch_n           NUMBER;
    v_dummy             VARCHAR2(4000);
    v_elapsed_sec       NUMBER;
    v_stmt_id           VARCHAR2(30);
    v_plan_hash_x       NUMBER;
    v_query_portion     CLOB;
    v_status_ok         VARCHAR2(20);
    v_mode_this         VARCHAR2(20);
    v_warm_runs         NUMBER := NVL(p_warm_runs, 0);
    v_measure_runs      NUMBER := NVL(p_measure_runs, 1);
    v_run_i             NUMBER;
    v_sum_elapsed       NUMBER;
    v_sum_cpu           NUMBER;
    v_sum_buffer        NUMBER;
    v_sum_disk          NUMBER;
    v_sum_rows          NUMBER;
    v_run_elapsed       NUMBER;
    v_run_cpu           NUMBER;
    v_run_buffer        NUMBER;
    v_run_disk          NUMBER;
    v_run_rows          NUMBER;

    -- v1.2: 세션 통계 변수
    v_stat_logical_before  NUMBER;
    v_stat_physical_before NUMBER;
    v_stat_cpu_before      NUMBER;
    v_exec_start_time      TIMESTAMP;

    -- 실행 결과
    v_target_elapsed    NUMBER;
    v_target_cpu        NUMBER;
    v_target_buffer     NUMBER;
    v_target_disk       NUMBER;
    v_target_rows       NUMBER;
    v_target_plan_hash  NUMBER;

    -- v1.2: 원본 설정값
    v_original_stats_level VARCHAR2(50);

    -- v1.2: 바인드 변수명
    v_bind_name         VARCHAR2(130);

    --------------------------------------------------------------------------------
    -- SOURCE 데이터 커서
    --------------------------------------------------------------------------------
    CURSOR c_exec_sql IS
        SELECT tuning_set_id, sql_id, sql_text
        FROM tbl_tuning_set
        WHERE tuning_set_name = p_tuning_set_name
          AND execution_context = 'SOURCE'
          AND is_executable = 'Y'
        ORDER BY elapsed_time DESC;

    --------------------------------------------------------------------------------
    -- 바인드 변수 커서
    --------------------------------------------------------------------------------
    CURSOR c_bind(p_tuning_set_id NUMBER) IS
        SELECT bind_position, bind_name, bind_datatype_name, bind_value
        FROM tbl_bind_variables
        WHERE tuning_set_id = p_tuning_set_id
        ORDER BY bind_position;

    --------------------------------------------------------------------------------
    -- 오류 타입 분류 함수
    --------------------------------------------------------------------------------
    FUNCTION classify_error(p_error_code NUMBER) RETURN VARCHAR2 IS
    BEGIN
        RETURN CASE
            WHEN p_error_code = -942  THEN 'MISSING_OBJECT'
            WHEN p_error_code = -1031 THEN 'PERMISSION'
            WHEN p_error_code = -1013 THEN 'TIMEOUT'
            WHEN p_error_code = -904  THEN 'MISSING_OBJECT'
            WHEN p_error_code = -6550 THEN 'SYNTAX'
            WHEN p_error_code = -20942 THEN 'UNSUPPORTED_DATATYPE'
            WHEN p_error_code = -20943 THEN 'MISSING_BIND'
            WHEN p_error_code = -20944 THEN 'HARNESS_SQL'
            WHEN p_error_code = -20945 THEN 'TIMEOUT'
            WHEN p_error_code = -20946 THEN 'SKIPPED_DML'
            WHEN p_error_code = -20947 THEN 'EXPLAIN_FAIL'
            WHEN p_error_code = -1008 THEN 'MISSING_BIND'
            WHEN p_error_code BETWEEN -999 AND -900 THEN 'SYNTAX'
            WHEN p_error_code BETWEEN -1499 AND -1400 THEN 'DATA_ERROR'
            WHEN p_error_code = -1 THEN 'DATA_ERROR'
            WHEN p_error_code = -2291 THEN 'DATA_ERROR'
            ELSE 'OTHER'
        END;
    END classify_error;

    FUNCTION elapsed_seconds(p_from TIMESTAMP) RETURN NUMBER IS
    BEGIN
        RETURN EXTRACT(DAY FROM (SYSTIMESTAMP - p_from)) * 86400
             + EXTRACT(HOUR FROM (SYSTIMESTAMP - p_from)) * 3600
             + EXTRACT(MINUTE FROM (SYSTIMESTAMP - p_from)) * 60
             + EXTRACT(SECOND FROM (SYSTIMESTAMP - p_from));
    END elapsed_seconds;

    PROCEDURE assert_within_timeout(p_from TIMESTAMP) IS
        v_sec NUMBER;
    BEGIN
        IF NVL(p_timeout_sec, 0) <= 0 THEN
            RETURN;
        END IF;
        v_sec := elapsed_seconds(p_from);
        IF v_sec > p_timeout_sec THEN
            RAISE_APPLICATION_ERROR(-20945,
                'TIMEOUT: elapsed '||ROUND(v_sec,2)||'s exceeds limit '||p_timeout_sec||'s');
        END IF;
    END assert_within_timeout;

    FUNCTION is_select_sql(p_sql CLOB) RETURN BOOLEAN IS
        v_head VARCHAR2(500);
    BEGIN
        IF p_sql IS NULL THEN
            RETURN FALSE;
        END IF;
        v_head := UPPER(REGEXP_REPLACE(DBMS_LOB.SUBSTR(p_sql, 500, 1), '[[:space:]]+', ' '));
        v_head := TRIM(REGEXP_REPLACE(v_head, '/\*.*?\*/', ' '));
        RETURN REGEXP_LIKE(v_head, '^(SELECT|WITH)( |$)');
    END is_select_sql;

    -- INSERT ... SELECT → SELECT portion
    FUNCTION extract_insert_select(p_sql CLOB) RETURN CLOB IS
        v_pos NUMBER;
        v_up  VARCHAR2(32767);
    BEGIN
        v_up := UPPER(DBMS_LOB.SUBSTR(p_sql, 32767, 1));
        v_pos := REGEXP_INSTR(v_up, '\sSELECT\s|\sWITH\s');
        IF v_pos > 0 AND REGEXP_LIKE(TRIM(v_up), '^INSERT\s') THEN
            RETURN DBMS_LOB.SUBSTR(p_sql, 32767, v_pos);
        END IF;
        RETURN NULL;
    END extract_insert_select;

    FUNCTION explain_plan_hash(p_sql CLOB, p_sid VARCHAR2) RETURN NUMBER IS
        v_hash NUMBER;
        v_cnt  NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_cnt FROM user_tables WHERE table_name = 'PLAN_TABLE';
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20948,
                'EXPLAIN needs PLAN_TABLE — run shared/01_create_tables.sql (or CREATE TABLE plan_table)');
        END IF;
        DELETE FROM plan_table WHERE statement_id = p_sid;
        -- Dynamic EXPLAIN; bind placeholders are treated as VARCHAR2 by optimizer
        -- explain-plan은 typed binds 없이 plan만 산출
        EXECUTE IMMEDIATE 'EXPLAIN PLAN SET STATEMENT_ID = ''' ||
            REPLACE(p_sid, '''', '''''') || ''' FOR ' || p_sql;
        SELECT NVL(SUM(ORA_HASH(NVL(operation,'')||'|'||NVL(options,'')||'|'||NVL(object_name,''))), 0)
          INTO v_hash
          FROM plan_table
         WHERE statement_id = p_sid;
        RETURN v_hash;
    END explain_plan_hash;

    --------------------------------------------------------------------------------
    -- Refuse replay of SQL-TESTER harness DML/SQL (would wipe SOURCE mid-run)
    --------------------------------------------------------------------------------
    FUNCTION is_harness_sql(p_sql CLOB) RETURN BOOLEAN IS
        v_head VARCHAR2(4000);
    BEGIN
        IF p_sql IS NULL THEN
            RETURN FALSE;
        END IF;
        v_head := UPPER(DBMS_LOB.SUBSTR(p_sql, 4000, 1));
        RETURN (INSTR(v_head, 'TBL_TUNING_SET') > 0
             OR INSTR(v_head, 'TBL_BIND_VARIABLES') > 0
             OR INSTR(v_head, 'TBL_ST_ANALYSIS') > 0
             OR INSTR(v_head, 'TBL_EXECUTION_ERROR') > 0
             OR INSTR(v_head, 'ST_CAPTURE_QUERY_STATS') > 0
             OR INSTR(v_head, 'ST_CAPTURE_AWR_STATS') > 0
             OR INSTR(v_head, 'ST_EXECUTE_TUNING_SET') > 0
             OR INSTR(v_head, 'ST_ANALYZE_PERFORMANCE') > 0
             OR INSTR(v_head, 'ST_MERGE_TUNING_SET') > 0);
    END is_harness_sql;

    --------------------------------------------------------------------------------
    -- Bind completeness: skip SQL with :placeholders but no captured binds
    --------------------------------------------------------------------------------
    FUNCTION count_bind_placeholders(p_sql CLOB) RETURN NUMBER IS
        v_cnt   NUMBER := 0;
        v_len   NUMBER;
        v_off   NUMBER := 1;
        v_clen  NUMBER;
        v_chunk VARCHAR2(32767);
        v_pos   NUMBER;
        v_nx    VARCHAR2(1);
    BEGIN
        IF p_sql IS NULL THEN
            RETURN 0;
        END IF;
        v_len := NVL(DBMS_LOB.GETLENGTH(p_sql), 0);
        IF v_len = 0 THEN
            RETURN 0;
        END IF;
        -- Fast path: no bind markers at all (critical for multi-MB SQL text)
        IF DBMS_LOB.INSTR(p_sql, ':') = 0 THEN
            RETURN 0;
        END IF;
        -- Chunked scan (avoid per-char DBMS_LOB.SUBSTR on 1MB+)
        WHILE v_off <= v_len LOOP
            v_clen := LEAST(32767, v_len - v_off + 1);
            v_chunk := DBMS_LOB.SUBSTR(p_sql, v_clen, v_off);
            v_pos := 1;
            WHILE v_pos <= LENGTH(v_chunk) LOOP
                IF SUBSTR(v_chunk, v_pos, 1) = ':' AND v_pos < LENGTH(v_chunk) THEN
                    v_nx := SUBSTR(v_chunk, v_pos + 1, 1);
                    IF REGEXP_LIKE(v_nx, '[A-Za-z0-9_]') THEN
                        v_cnt := v_cnt + 1;
                        v_pos := v_pos + 2;
                        WHILE v_pos <= LENGTH(v_chunk)
                          AND REGEXP_LIKE(SUBSTR(v_chunk, v_pos, 1), '[A-Za-z0-9_#$]') LOOP
                            v_pos := v_pos + 1;
                        END LOOP;
                        CONTINUE;
                    END IF;
                END IF;
                v_pos := v_pos + 1;
            END LOOP;
            v_off := v_off + v_clen;
        END LOOP;
        RETURN v_cnt;
    END count_bind_placeholders;

    FUNCTION count_stored_binds(p_tuning_set_id NUMBER) RETURN NUMBER IS
        v_n NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_n
          FROM tbl_bind_variables
         WHERE tuning_set_id = p_tuning_set_id;
        RETURN v_n;
    END count_stored_binds;

    --------------------------------------------------------------------------------
    -- v1.2: 세션 통계 조회 함수 (V$MYSTAT 기반)
    -- V$SQL에서 sql_id로 조회하는 방식은 동적 SQL의 새 sql_id 문제가 있음
    --------------------------------------------------------------------------------
    FUNCTION get_session_stat(p_stat_name VARCHAR2) RETURN NUMBER IS
        v_value NUMBER;
    BEGIN
        SELECT value INTO v_value
        FROM v$mystat m
        JOIN v$statname s ON m.statistic# = s.statistic#
        WHERE s.name = p_stat_name;
        RETURN v_value;
    EXCEPTION WHEN OTHERS THEN
        RETURN 0;
    END get_session_stat;

    --------------------------------------------------------------------------------
    -- v1.2: 바인드 변수명 정규화 함수
    -- 콜론이 없으면 추가
    --------------------------------------------------------------------------------
    FUNCTION normalize_bind_name(p_bind_name VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        IF p_bind_name IS NULL THEN
            RETURN NULL;
        ELSIF SUBSTR(p_bind_name, 1, 1) = ':' THEN
            RETURN p_bind_name;
        ELSE
            RETURN ':' || p_bind_name;
        END IF;
    END normalize_bind_name;

    --------------------------------------------------------------------------------
    -- One DBMS_SQL run: bind → execute → fetch. Timeout is per-run wall-clock.
    --------------------------------------------------------------------------------
    PROCEDURE execute_once(
        p_sql           IN CLOB,
        p_tuning_set_id IN NUMBER,
        p_is_select     IN BOOLEAN,
        p_out_rows      OUT NUMBER,
        p_out_elapsed   OUT NUMBER,
        p_out_cpu       OUT NUMBER,
        p_out_buffer    OUT NUMBER,
        p_out_disk      OUT NUMBER
    ) IS
        v_c          INTEGER := NULL;
        v_local_rows INTEGER;
        v_fn         NUMBER;
        v_dum        VARCHAR2(4000);
        v_bn         VARCHAR2(130);
        v_lb         NUMBER;
        v_pb         NUMBER;
        v_cb         NUMBER;
        v_t0         TIMESTAMP;
    BEGIN
        v_lb := get_session_stat('session logical reads');
        v_pb := get_session_stat('physical reads');
        v_cb := get_session_stat('CPU used by this session');
        v_t0 := SYSTIMESTAMP;

        v_c := DBMS_SQL.OPEN_CURSOR;
        DBMS_SQL.PARSE(v_c, p_sql, DBMS_SQL.NATIVE);

        IF count_bind_placeholders(p_sql) > 0
           AND count_stored_binds(p_tuning_set_id) = 0 THEN
            IF DBMS_SQL.IS_OPEN(v_c) THEN
                DBMS_SQL.CLOSE_CURSOR(v_c);
            END IF;
            RAISE_APPLICATION_ERROR(-20943,
                'MISSING_BIND: placeholders present but no captured bind values');
        END IF;

        FOR r_bind IN c_bind(p_tuning_set_id) LOOP
            v_bn := normalize_bind_name(r_bind.bind_name);
            IF v_bn IS NOT NULL THEN
                BEGIN
                    IF r_bind.bind_datatype_name IN ('NUMBER', 'BINARY_FLOAT', 'BINARY_DOUBLE') THEN
                        IF r_bind.bind_value IS NULL THEN
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn, CAST(NULL AS NUMBER));
                        ELSE
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn, TO_NUMBER(r_bind.bind_value));
                        END IF;
                    ELSIF r_bind.bind_datatype_name = 'DATE' THEN
                        IF r_bind.bind_value IS NULL THEN
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn, CAST(NULL AS DATE));
                        ELSE
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn,
                                ST_BIND_UTIL.parse_bind_date(r_bind.bind_value));
                        END IF;
                    ELSIF r_bind.bind_datatype_name LIKE 'TIMESTAMP%' THEN
                        IF r_bind.bind_value IS NULL THEN
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn, CAST(NULL AS TIMESTAMP));
                        ELSE
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn,
                                ST_BIND_UTIL.parse_bind_timestamp(r_bind.bind_value));
                        END IF;
                    ELSIF r_bind.bind_datatype_name IN ('RAW', 'LONG RAW') THEN
                        IF r_bind.bind_value IS NULL THEN
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn, HEXTORAW(''));
                        ELSE
                            DBMS_SQL.BIND_VARIABLE(v_c, v_bn,
                                HEXTORAW(REPLACE(r_bind.bind_value, ' ', '')));
                        END IF;
                    ELSIF r_bind.bind_datatype_name IN ('CLOB', 'BLOB', 'BFILE', 'LONG') THEN
                        RAISE_APPLICATION_ERROR(-20942,
                            'UNSUPPORTED_DATATYPE bind: ' || r_bind.bind_datatype_name);
                    ELSE
                        DBMS_SQL.BIND_VARIABLE(v_c, v_bn, r_bind.bind_value);
                    END IF;
                EXCEPTION
                    WHEN OTHERS THEN
                        IF SQLCODE = -20942 THEN RAISE; END IF;
                        DBMS_SQL.BIND_VARIABLE(v_c, v_bn, NVL(r_bind.bind_value, ''));
                END;
            END IF;
        END LOOP;

        v_local_rows := DBMS_SQL.EXECUTE(v_c);
        assert_within_timeout(v_t0);

        IF p_is_select THEN
            BEGIN
                DBMS_SQL.DEFINE_COLUMN(v_c, 1, v_dum, 4000);
                v_fn := 0;
                LOOP
                    EXIT WHEN DBMS_SQL.FETCH_ROWS(v_c) = 0;
                    v_fn := v_fn + 1;
                    assert_within_timeout(v_t0);
                    EXIT WHEN v_fn >= 100000;
                END LOOP;
                v_local_rows := v_fn;
            EXCEPTION
                WHEN OTHERS THEN
                    IF SQLCODE = -20945 THEN RAISE; END IF;
                    NULL;
            END;
        END IF;

        DBMS_SQL.CLOSE_CURSOR(v_c);
        assert_within_timeout(v_t0);

        p_out_buffer  := get_session_stat('session logical reads') - v_lb;
        p_out_disk    := get_session_stat('physical reads') - v_pb;
        p_out_cpu     := (get_session_stat('CPU used by this session') - v_cb) * 10000;
        p_out_elapsed := elapsed_seconds(v_t0) * 1000000;
        p_out_rows    := v_local_rows;
    EXCEPTION
        WHEN OTHERS THEN
            IF v_c IS NOT NULL AND DBMS_SQL.IS_OPEN(v_c) THEN
                DBMS_SQL.CLOSE_CURSOR(v_c);
            END IF;
            RAISE;
    END execute_once;

BEGIN
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Execution Start (v1.4)');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Tuning Set: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('Timeout: ' || NVL(p_timeout_sec, 0) || ' sec (wall-clock per run)');
    DBMS_OUTPUT.PUT_LINE('Commit Interval: ' || p_commit_interval);
    DBMS_OUTPUT.PUT_LINE('Select Mode: ' || v_select_mode || ' (Y=skip DML, Q=query-portion, N=full)');
    DBMS_OUTPUT.PUT_LINE('Exec Mode: ' || v_exec_mode);
    DBMS_OUTPUT.PUT_LINE('Warm Runs: ' || v_warm_runs || ' (discard) / Measure Runs: ' ||
                         v_measure_runs || ' (average)');
    DBMS_OUTPUT.PUT_LINE('============================================');

    IF v_exec_mode NOT IN ('EXECUTE', 'EXPLAIN') THEN
        RAISE_APPLICATION_ERROR(-20040, 'p_exec_mode must be EXECUTE|EXPLAIN');
    END IF;
    IF v_select_mode NOT IN ('Y', 'N', 'Q', '1') THEN
        RAISE_APPLICATION_ERROR(-20041, 'p_select_only must be Y|N|Q');
    END IF;
    IF v_select_mode = '1' THEN v_select_mode := 'Y'; END IF;
    IF v_warm_runs < 0 OR v_warm_runs > 5 THEN
        RAISE_APPLICATION_ERROR(-20042, 'p_warm_runs must be 0..5');
    END IF;
    IF v_measure_runs < 1 OR v_measure_runs > 9 THEN
        RAISE_APPLICATION_ERROR(-20043, 'p_measure_runs must be 1..9');
    END IF;

    --------------------------------------------------------------------------------
    -- v1.2: 원래 STATISTICS_LEVEL 저장
    --------------------------------------------------------------------------------
    BEGIN
        SELECT value INTO v_original_stats_level
        FROM v$parameter
        WHERE name = 'statistics_level';
    EXCEPTION WHEN OTHERS THEN
        v_original_stats_level := 'TYPICAL';
    END;

    -- 통계 수집 활성화
    EXECUTE IMMEDIATE 'ALTER SESSION SET STATISTICS_LEVEL = ALL';

    --------------------------------------------------------------------------------
    -- 각 SQL 실행
    --------------------------------------------------------------------------------
    FOR r_exec IN c_exec_sql LOOP
        BEGIN
            v_execute_count := v_execute_count + 1;
            v_sql_text := r_exec.sql_text;
            v_error_code := 0;
            v_error_msg := NULL;
            v_error_type := NULL;

            IF is_harness_sql(v_sql_text) THEN
                RAISE_APPLICATION_ERROR(-20944,
                    'HARNESS_SQL: refuse replay of SQL-TESTER metadata SQL');
            END IF;

            v_is_select := is_select_sql(v_sql_text);
            v_query_portion := NULL;
            v_status_ok := 'SUCCESS';
            v_mode_this := v_exec_mode;

            IF v_select_mode = 'Y' AND NOT v_is_select THEN
                RAISE_APPLICATION_ERROR(-20946,
                    'SKIPPED_DML: p_select_only=Y and SQL is not SELECT/WITH');
            END IF;

            -- Q: INSERT...SELECT → run SELECT; other DML → EXPLAIN
            IF v_select_mode = 'Q' AND NOT v_is_select THEN
                v_query_portion := extract_insert_select(v_sql_text);
                IF v_query_portion IS NOT NULL THEN
                    v_sql_text := v_query_portion;
                    v_is_select := TRUE;
                ELSE
                    v_mode_this := 'EXPLAIN';
                END IF;
            END IF;

            -- EXPLAIN PLAN mode
            IF v_mode_this = 'EXPLAIN' THEN
                v_exec_start_time := SYSTIMESTAMP;
                v_stmt_id := SUBSTR(r_exec.sql_id || TO_CHAR(SYSTIMESTAMP, 'HH24MISS'), 1, 30);
                BEGIN
                    v_plan_hash_x := explain_plan_hash(v_sql_text, v_stmt_id);
                EXCEPTION WHEN OTHERS THEN
                    RAISE_APPLICATION_ERROR(-20947, 'EXPLAIN_FAIL: '||SUBSTR(SQLERRM,1,200));
                END;
                v_target_elapsed := elapsed_seconds(v_exec_start_time) * 1000000;
                v_target_cpu := 0; v_target_buffer := 0; v_target_disk := 0; v_target_rows := 0;
                v_target_plan_hash := v_plan_hash_x;
                v_status_ok := 'EXPLAIN';
                v_success_count := v_success_count + 1;
                INSERT INTO tbl_tuning_set (
                    tuning_set_id, tuning_set_name, sql_id, sql_text,
                    plan_hash_value, execution_context, elapsed_time,
                    cpu_time, disk_reads, buffer_gets, rows_processed,
                    executions, is_executable, execution_status,
                    error_message, created_date, modified_date
                ) VALUES (
                    seq_tuning_set_id.NEXTVAL, p_tuning_set_name, r_exec.sql_id, v_sql_text,
                    v_target_plan_hash, 'TARGET', v_target_elapsed,
                    v_target_cpu, v_target_disk, v_target_buffer, v_target_rows,
                    1, 'Y', v_status_ok,
                    NULL, SYSTIMESTAMP, SYSTIMESTAMP
                );
                IF MOD(v_execute_count, p_commit_interval) = 0 THEN
                    COMMIT;
                    DBMS_OUTPUT.PUT_LINE('Progress: ' || v_execute_count ||
                                         ' executed, ' || v_success_count || ' success');
                END IF;
                CONTINUE;
            END IF;

            -- EXECUTE: warm runs discard stats; measure runs averaged into TARGET row
            v_sum_elapsed := 0;
            v_sum_cpu     := 0;
            v_sum_buffer  := 0;
            v_sum_disk    := 0;
            v_sum_rows    := 0;

            FOR v_run_i IN 1 .. (v_warm_runs + v_measure_runs) LOOP
                execute_once(
                    p_sql           => v_sql_text,
                    p_tuning_set_id => r_exec.tuning_set_id,
                    p_is_select     => v_is_select,
                    p_out_rows      => v_run_rows,
                    p_out_elapsed   => v_run_elapsed,
                    p_out_cpu       => v_run_cpu,
                    p_out_buffer    => v_run_buffer,
                    p_out_disk      => v_run_disk
                );
                IF v_run_i > v_warm_runs THEN
                    v_sum_elapsed := v_sum_elapsed + NVL(v_run_elapsed, 0);
                    v_sum_cpu     := v_sum_cpu     + NVL(v_run_cpu, 0);
                    v_sum_buffer  := v_sum_buffer  + NVL(v_run_buffer, 0);
                    v_sum_disk    := v_sum_disk    + NVL(v_run_disk, 0);
                    v_sum_rows    := v_sum_rows    + NVL(v_run_rows, 0);
                END IF;
            END LOOP;

            v_target_elapsed := ROUND(v_sum_elapsed / v_measure_runs);
            v_target_cpu     := ROUND(v_sum_cpu     / v_measure_runs);
            v_target_buffer  := ROUND(v_sum_buffer  / v_measure_runs);
            v_target_disk    := ROUND(v_sum_disk    / v_measure_runs);
            v_target_rows    := ROUND(v_sum_rows    / v_measure_runs);

            -- Plan Hash Value (last active for sql_id)
            BEGIN
                SELECT plan_hash_value INTO v_target_plan_hash
                FROM (
                    SELECT plan_hash_value
                    FROM v$sql
                    WHERE sql_id = r_exec.sql_id
                    ORDER BY last_active_time DESC
                )
                WHERE ROWNUM = 1;
            EXCEPTION WHEN NO_DATA_FOUND THEN
                v_target_plan_hash := NULL;
            END;

            v_success_count := v_success_count + 1;

            INSERT INTO tbl_tuning_set (
                tuning_set_id, tuning_set_name, sql_id, sql_text,
                plan_hash_value, execution_context, elapsed_time,
                cpu_time, disk_reads, buffer_gets, rows_processed,
                executions, is_executable, execution_status,
                error_message, created_date, modified_date
            ) VALUES (
                seq_tuning_set_id.NEXTVAL, p_tuning_set_name, r_exec.sql_id, v_sql_text,
                v_target_plan_hash, 'TARGET', v_target_elapsed,
                v_target_cpu, v_target_disk, v_target_buffer, v_target_rows,
                v_measure_runs, 'Y', 'SUCCESS',
                NULL, SYSTIMESTAMP, SYSTIMESTAMP
            );

            IF MOD(v_execute_count, p_commit_interval) = 0 THEN
                COMMIT;
                DBMS_OUTPUT.PUT_LINE('Progress: ' || v_execute_count ||
                                     ' executed, ' || v_success_count || ' success');
            END IF;

        EXCEPTION WHEN OTHERS THEN
            v_error_count := v_error_count + 1;
            v_error_code := SQLCODE;
            v_error_msg := SUBSTR(SQLERRM, 1, 1000);
            v_error_type := classify_error(v_error_code);

            IF DBMS_SQL.IS_OPEN(v_cursor) THEN
                DBMS_SQL.CLOSE_CURSOR(v_cursor);
            END IF;

            INSERT INTO tbl_execution_error
            (error_id, tuning_set_name, sql_id, sql_text, error_type,
             error_code, error_message, error_date)
            VALUES (seq_error_id.NEXTVAL, p_tuning_set_name, r_exec.sql_id,
                    DBMS_LOB.SUBSTR(v_sql_text, 4000, 1), v_error_type,
                    v_error_code, v_error_msg, SYSTIMESTAMP);

            INSERT INTO tbl_tuning_set (
                tuning_set_id, tuning_set_name, sql_id, sql_text,
                plan_hash_value, execution_context, is_executable, execution_status,
                error_message, created_date, modified_date
            ) VALUES (
                seq_tuning_set_id.NEXTVAL, p_tuning_set_name, r_exec.sql_id, v_sql_text,
                NULL, 'TARGET', 'N', v_error_type,
                v_error_msg, SYSTIMESTAMP, SYSTIMESTAMP
            );

            IF MOD(v_execute_count, p_commit_interval) = 0 THEN
                COMMIT;
            END IF;
        END;
    END LOOP;

    COMMIT;

    --------------------------------------------------------------------------------
    -- v1.2: 원래 STATISTICS_LEVEL 복원
    --------------------------------------------------------------------------------
    BEGIN
        EXECUTE IMMEDIATE 'ALTER SESSION SET STATISTICS_LEVEL = ''' ||
                           v_original_stats_level || '''';
    EXCEPTION WHEN OTHERS THEN
        NULL; -- 복원 실패 무시
    END;

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Execution Complete (v1.4)');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Total Executed: ' || v_execute_count);
    DBMS_OUTPUT.PUT_LINE('Success: ' || v_success_count);
    DBMS_OUTPUT.PUT_LINE('Error: ' || v_error_count);
    DBMS_OUTPUT.PUT_LINE('Success Rate: ' ||
        CASE WHEN v_execute_count > 0
             THEN ROUND((v_success_count / v_execute_count * 100), 2)
             ELSE 0
        END || '%');
    DBMS_OUTPUT.PUT_LINE('Elapsed: ' ||
        ROUND(EXTRACT(SECOND FROM (SYSTIMESTAMP - v_start_time)) +
              EXTRACT(MINUTE FROM (SYSTIMESTAMP - v_start_time)) * 60, 2) || ' sec');
    DBMS_OUTPUT.PUT_LINE('============================================');

EXCEPTION WHEN OTHERS THEN
    -- 원래 STATISTICS_LEVEL 복원 시도
    BEGIN
        EXECUTE IMMEDIATE 'ALTER SESSION SET STATISTICS_LEVEL = ''' ||
                           v_original_stats_level || '''';
    EXCEPTION WHEN OTHERS THEN
        NULL;
    END;

    -- 커서 정리
    IF DBMS_SQL.IS_OPEN(v_cursor) THEN
        DBMS_SQL.CLOSE_CURSOR(v_cursor);
    END IF;

    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('FATAL ERROR: ' || SQLERRM);
    DBMS_OUTPUT.PUT_LINE('Error Stack: ' || DBMS_UTILITY.FORMAT_ERROR_BACKTRACE);
    RAISE;
END ST_EXECUTE_TUNING_SET;
/

SHOW ERRORS;

PROMPT ST_EXECUTE_TUNING_SET created successfully.
