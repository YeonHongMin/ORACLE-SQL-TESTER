--------------------------------------------------------------------------------
-- SQL-TESTER: ST_CAPTURE_AWR_STATS
-- Load SOURCE tuning set from AWR
-- WITHOUT DBMS_SQLTUNE / Tuning Pack — reads DBA_HIST_* directly.
--
-- Run: @src/source_db/procedures/02_st_capture_awr_stats.sql  (Source / SQLTESTER)
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON;
SET ECHO ON;

PROMPT ============================================
PROMPT Creating ST_CAPTURE_AWR_STATS (v1.0)
PROMPT ============================================

CREATE OR REPLACE PROCEDURE ST_CAPTURE_AWR_STATS (
    p_tuning_set_name IN VARCHAR2 DEFAULT 'DEFAULT_SET',
    p_begin_snap      IN NUMBER   DEFAULT NULL,  -- NULL => derive from p_days
    p_end_snap        IN NUMBER   DEFAULT NULL,  -- NULL => latest snap
    p_days            IN NUMBER   DEFAULT 1,
    p_min_elapsed_ms  IN NUMBER   DEFAULT 100,
    p_max_rows        IN NUMBER   DEFAULT 1000,
    p_exclude_schemas IN VARCHAR2 DEFAULT 'SYS,SYSTEM,DBSNMP,SYSMAN,OUTLN,MDSYS,ORDSYS,EXFSYS,WMSYS,APPQOSSYS,CTXSYS,XDB,ORDDATA,OLAPSYS,LBACSYS,DVSYS,GSMADMIN_INTERNAL',
    p_include_schemas IN VARCHAR2 DEFAULT NULL,
    p_module_like     IN VARCHAR2 DEFAULT NULL,
    p_action_like     IN VARCHAR2 DEFAULT NULL,
    p_dbid            IN NUMBER   DEFAULT NULL,  -- NULL => current DBID
    p_instance_number IN NUMBER   DEFAULT NULL,  -- NULL => all instances (sum)
    p_load_option     IN VARCHAR2 DEFAULT 'MERGE',
    p_update_option   IN VARCHAR2 DEFAULT 'ACCUMULATE'
)
AS
    v_capture_count     NUMBER := 0;
    v_bind_count        NUMBER := 0;
    v_error_count       NUMBER := 0;
    v_skip_count        NUMBER := 0;
    v_start_time        TIMESTAMP := SYSTIMESTAMP;
    v_tuning_set_id     NUMBER;
    v_min_elapsed_us    NUMBER;
    v_bind_dtype_name   VARCHAR2(30);
    v_bind_canon        VARCHAR2(4000);
    v_load_opt          VARCHAR2(20) := UPPER(TRIM(NVL(p_load_option, 'MERGE')));
    v_upd_opt           VARCHAR2(20) := UPPER(TRIM(NVL(p_update_option, 'ACCUMULATE')));
    v_exists            NUMBER;
    v_dbid              NUMBER;
    v_begin_snap        NUMBER;
    v_end_snap          NUMBER;
    v_sql_text          CLOB;

    CURSOR c_sql_list IS
        SELECT *
          FROM (
            SELECT
                st.sql_id,
                t.sql_text AS sql_fulltext,
                st.plan_hash_value,
                st.elapsed_time,
                st.cpu_time,
                st.disk_reads,
                st.buffer_gets,
                st.rows_processed,
                st.parse_calls,
                st.executions,
                st.last_active_time,
                st.parsing_schema_name
              FROM (
                SELECT
                    s.sql_id,
                    MAX(s.plan_hash_value) KEEP (
                        DENSE_RANK LAST ORDER BY s.snap_id, NVL(s.elapsed_time_delta,0)
                    ) AS plan_hash_value,
                    SUM(NVL(s.elapsed_time_delta, 0))   AS elapsed_time,
                    SUM(NVL(s.cpu_time_delta, 0))       AS cpu_time,
                    SUM(NVL(s.disk_reads_delta, 0))     AS disk_reads,
                    SUM(NVL(s.buffer_gets_delta, 0))    AS buffer_gets,
                    SUM(NVL(s.rows_processed_delta, 0)) AS rows_processed,
                    SUM(NVL(s.parse_calls_delta, 0))    AS parse_calls,
                    SUM(NVL(s.executions_delta, 0))     AS executions,
                    MAX(s.parsing_schema_name)          AS parsing_schema_name,
                    CAST(NULL AS DATE)                  AS last_active_time
                  FROM dba_hist_sqlstat s
                 WHERE s.dbid = v_dbid
                   AND s.snap_id BETWEEN v_begin_snap AND v_end_snap
                   AND (p_instance_number IS NULL OR s.instance_number = p_instance_number)
                   AND NVL(s.executions_delta, 0) > 0
                   AND s.sql_id IS NOT NULL
                   AND (p_module_like IS NULL OR TRIM(p_module_like) IS NULL
                        OR NVL(s.module, CHR(0)) LIKE p_module_like)
                   AND (p_action_like IS NULL OR TRIM(p_action_like) IS NULL
                        OR NVL(s.action, CHR(0)) LIKE p_action_like)
                 GROUP BY s.sql_id
              ) st
              JOIN dba_hist_sqltext t
                ON t.dbid = v_dbid
               AND t.sql_id = st.sql_id
             WHERE st.elapsed_time >= v_min_elapsed_us
               AND st.parsing_schema_name NOT IN (
                     SELECT TRIM(REGEXP_SUBSTR(p_exclude_schemas, '[^,]+', 1, LEVEL))
                       FROM DUAL
                    CONNECT BY REGEXP_SUBSTR(p_exclude_schemas, '[^,]+', 1, LEVEL) IS NOT NULL
                   )
               AND (
                     p_include_schemas IS NULL
                     OR TRIM(p_include_schemas) IS NULL
                     OR st.parsing_schema_name IN (
                          SELECT UPPER(TRIM(REGEXP_SUBSTR(p_include_schemas, '[^,]+', 1, LEVEL)))
                            FROM DUAL
                           CONNECT BY REGEXP_SUBSTR(p_include_schemas, '[^,]+', 1, LEVEL) IS NOT NULL
                        )
                   )
               AND DBMS_LOB.SUBSTR(t.sql_text, 40, 1) NOT LIKE 'EXPLAIN %'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 200, 1)) NOT LIKE '%OPT_DYN_SAMP%'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 4000, 1)) NOT LIKE '%TBL_TUNING_SET%'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 4000, 1)) NOT LIKE '%TBL_BIND_VARIABLES%'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 4000, 1)) NOT LIKE '%TBL_ST_ANALYSIS%'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 4000, 1)) NOT LIKE '%TBL_EXECUTION_ERROR%'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 4000, 1)) NOT LIKE '%ST_CAPTURE_%'
               AND UPPER(DBMS_LOB.SUBSTR(t.sql_text, 4000, 1)) NOT LIKE '%ST_EXECUTE_TUNING_SET%'
             ORDER BY st.elapsed_time DESC
          )
         WHERE ROWNUM <= p_max_rows;

    CURSOR c_bind_list(p_sql_id VARCHAR2) IS
        SELECT
            b.position AS bind_position,
            b.name     AS bind_name,
            b.datatype AS bind_datatype_code,
            b.value_string AS bind_value_string,
            b.value_anydata AS bind_anydata,
            b.max_length
          FROM dba_hist_sqlbind b
         WHERE b.dbid = v_dbid
           AND b.sql_id = p_sql_id
           AND b.snap_id = (
                 SELECT MAX(b2.snap_id)
                   FROM dba_hist_sqlbind b2
                  WHERE b2.dbid = v_dbid
                    AND b2.sql_id = p_sql_id
                    AND b2.snap_id BETWEEN v_begin_snap AND v_end_snap
                    AND b2.was_captured = 'YES'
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

    SELECT NVL(p_dbid, dbid) INTO v_dbid FROM v$database;

    -- Resolve snap range
    IF p_end_snap IS NULL THEN
        SELECT MAX(snap_id) INTO v_end_snap
          FROM dba_hist_snapshot
         WHERE dbid = v_dbid;
    ELSE
        v_end_snap := p_end_snap;
    END IF;

    IF p_begin_snap IS NULL THEN
        SELECT MIN(snap_id) INTO v_begin_snap
          FROM dba_hist_snapshot
         WHERE dbid = v_dbid
           AND begin_interval_time >= SYSTIMESTAMP - NUMTODSINTERVAL(NVL(p_days, 1), 'DAY');
        IF v_begin_snap IS NULL THEN
            SELECT MIN(snap_id) INTO v_begin_snap
              FROM dba_hist_snapshot
             WHERE dbid = v_dbid
               AND snap_id <= v_end_snap;
        END IF;
    ELSE
        v_begin_snap := p_begin_snap;
    END IF;

    IF v_begin_snap IS NULL OR v_end_snap IS NULL THEN
        RAISE_APPLICATION_ERROR(-20030,
            'No AWR snapshots found for dbid='||v_dbid||
            ' (check AWR retention / SELECT on DBA_HIST_*)');
    END IF;
    IF v_begin_snap > v_end_snap THEN
        RAISE_APPLICATION_ERROR(-20031,
            'begin_snap ('||v_begin_snap||') > end_snap ('||v_end_snap||')');
    END IF;

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('AWR Capture Start');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Tuning Set: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('DBID: ' || v_dbid);
    DBMS_OUTPUT.PUT_LINE('Snap Range: ' || v_begin_snap || ' .. ' || v_end_snap);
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

            IF v_load_opt = 'INSERT' AND v_exists > 0 THEN
                v_skip_count := v_skip_count + 1;
                CONTINUE;
            END IF;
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
                       last_active_time = NVL(r_sql.last_active_time, t.last_active_time),
                       modified_date    = SYSTIMESTAMP
                 WHERE t.tuning_set_name = p_tuning_set_name
                   AND t.sql_id = r_sql.sql_id
                   AND t.execution_context = 'SOURCE';
            END IF;

            v_capture_count := v_capture_count + 1;

            SELECT tuning_set_id INTO v_tuning_set_id
              FROM tbl_tuning_set
             WHERE sql_id = r_sql.sql_id
               AND tuning_set_name = p_tuning_set_name
               AND execution_context = 'SOURCE';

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
                    DBMS_OUTPUT.PUT_LINE('AWR Bind Error (SQL_ID=' || r_sql.sql_id ||
                                         ', Pos=' || r_bind.bind_position || '): ' || SQLERRM);
                END;
            END LOOP;

            IF MOD(v_capture_count, 100) = 0 THEN
                DBMS_OUTPUT.PUT_LINE('Progress: ' || v_capture_count || ' SQL from AWR');
            END IF;

        EXCEPTION WHEN OTHERS THEN
            v_error_count := v_error_count + 1;
            DBMS_OUTPUT.PUT_LINE('AWR SQL Error (SQL_ID=' || r_sql.sql_id || '): ' || SQLERRM);
        END;
    END LOOP;

    COMMIT;
    ST_BIND_UTIL.refresh_health(p_tuning_set_name);

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('AWR Capture Complete');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Captured SQL: ' || v_capture_count);
    DBMS_OUTPUT.PUT_LINE('Captured Binds: ' || v_bind_count);
    DBMS_OUTPUT.PUT_LINE('Skipped: ' || v_skip_count);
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
END ST_CAPTURE_AWR_STATS;
/

SHOW ERRORS;
PROMPT ST_CAPTURE_AWR_STATS created successfully.
