--------------------------------------------------------------------------------
-- SQL-TESTER: ST_BIND_UTIL
-- Bind capture helpers: canonical values, DATE masks, placeholder health.
-- No DBMS_SQLPA / DBMS_SQLTUNE SQLSET. Used by Source capture and Target execute.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON
SET ECHO ON

PROMPT ============================================
PROMPT Creating ST_BIND_UTIL package
PROMPT ============================================

-- Columns must exist before PACKAGE BODY compiles (static SQL in refresh_health).
DECLARE
  PROCEDURE add_col(p_tab VARCHAR2, p_col VARCHAR2, p_ddl VARCHAR2) IS
    v_cnt NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_cnt
      FROM user_tab_columns
     WHERE table_name = UPPER(p_tab)
       AND column_name = UPPER(p_col);
    IF v_cnt = 0 THEN
      EXECUTE IMMEDIATE 'ALTER TABLE '||p_tab||' ADD ('||p_col||' '||p_ddl||')';
      DBMS_OUTPUT.PUT_LINE('Added '||p_tab||'.'||p_col);
    END IF;
  END;
BEGIN
  add_col('TBL_TUNING_SET', 'BIND_CAPTURE_STATUS', 'VARCHAR2(20)');
  add_col('TBL_TUNING_SET', 'BIND_PLACEHOLDER_CNT', 'NUMBER');
  add_col('TBL_TUNING_SET', 'BIND_CAPTURED_CNT', 'NUMBER');
END;
/

CREATE OR REPLACE PACKAGE ST_BIND_UTIL AS
    PROCEDURE ensure_columns;

    FUNCTION datatype_name(p_code IN NUMBER) RETURN VARCHAR2;

    -- Oracle V$SQL_BIND_CAPTURE.value_string DATE is typically MM/DD/YYYY HH24:MI:SS
    -- (NLS-independent). Capture also writes canonical YYYY-MM-DD HH24:MI:SS.
    FUNCTION parse_bind_date(p_str IN VARCHAR2) RETURN DATE;
    FUNCTION parse_bind_timestamp(p_str IN VARCHAR2) RETURN TIMESTAMP;

    FUNCTION canonical_bind_value(
        p_anydata IN ANYDATA,
        p_dtype   IN NUMBER,
        p_val_str IN VARCHAR2
    ) RETURN VARCHAR2;

    FUNCTION count_placeholders(p_sql IN CLOB) RETURN NUMBER;
    FUNCTION count_distinct_bind_names(p_sql IN CLOB) RETURN NUMBER;

    -- NONE | COMPLETE | PARTIAL | MISSING
    FUNCTION classify_bind_health(
        p_expected IN NUMBER,
        p_captured IN NUMBER
    ) RETURN VARCHAR2;

    PROCEDURE refresh_health(p_tuning_set_name IN VARCHAR2);
END ST_BIND_UTIL;
/

SHOW ERRORS PACKAGE ST_BIND_UTIL

CREATE OR REPLACE PACKAGE BODY ST_BIND_UTIL AS

    PROCEDURE add_col(p_tab VARCHAR2, p_col VARCHAR2, p_ddl VARCHAR2) IS
        v_cnt NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_cnt
          FROM user_tab_columns
         WHERE table_name = UPPER(p_tab)
           AND column_name = UPPER(p_col);
        IF v_cnt = 0 THEN
            EXECUTE IMMEDIATE 'ALTER TABLE '||p_tab||' ADD ('||p_col||' '||p_ddl||')';
            DBMS_OUTPUT.PUT_LINE('Added '||p_tab||'.'||p_col);
        END IF;
    END add_col;

    PROCEDURE ensure_columns IS
    BEGIN
        add_col('TBL_TUNING_SET', 'BIND_CAPTURE_STATUS', 'VARCHAR2(20)');
        add_col('TBL_TUNING_SET', 'BIND_PLACEHOLDER_CNT', 'NUMBER');
        add_col('TBL_TUNING_SET', 'BIND_CAPTURED_CNT', 'NUMBER');
        BEGIN
            EXECUTE IMMEDIATE
              'COMMENT ON COLUMN tbl_tuning_set.bind_capture_status IS '||
              '''NONE|COMPLETE|PARTIAL|MISSING — refresh via ST_BIND_UTIL''';
        EXCEPTION WHEN OTHERS THEN NULL;
        END;
    END ensure_columns;

    FUNCTION datatype_name(p_code IN NUMBER) RETURN VARCHAR2 IS
    BEGIN
        RETURN CASE p_code
            WHEN 1   THEN 'VARCHAR2'
            WHEN 2   THEN 'NUMBER'
            WHEN 8   THEN 'LONG'
            WHEN 11  THEN 'ROWID'
            WHEN 12  THEN 'DATE'
            WHEN 23  THEN 'RAW'
            WHEN 24  THEN 'LONG RAW'
            WHEN 96  THEN 'CHAR'
            WHEN 100 THEN 'BINARY_FLOAT'
            WHEN 101 THEN 'BINARY_DOUBLE'
            WHEN 112 THEN 'CLOB'
            WHEN 113 THEN 'BLOB'
            WHEN 114 THEN 'BFILE'
            WHEN 180 THEN 'TIMESTAMP'
            WHEN 181 THEN 'TIMESTAMP WITH TIME ZONE'
            WHEN 182 THEN 'INTERVAL YEAR TO MONTH'
            WHEN 183 THEN 'INTERVAL DAY TO SECOND'
            WHEN 231 THEN 'TIMESTAMP WITH LOCAL TIME ZONE'
            ELSE 'OTHER'
        END;
    END datatype_name;

    FUNCTION parse_bind_date(p_str IN VARCHAR2) RETURN DATE IS
        v VARCHAR2(4000) := TRIM(p_str);
    BEGIN
        IF v IS NULL THEN
            RETURN NULL;
        END IF;
        BEGIN RETURN TO_DATE(v, 'YYYY-MM-DD HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'MM/DD/YYYY HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'YYYY/MM/DD HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'YYYY-MM-DD'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'MM/DD/YYYY'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'DD-MON-YYYY HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'DD-MON-RR HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'DD-MON-YYYY'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_DATE(v, 'DD-MON-RR'); EXCEPTION WHEN OTHERS THEN NULL; END;
        RAISE_APPLICATION_ERROR(-20949, 'Unparseable DATE bind: '||SUBSTR(v,1,80));
    END parse_bind_date;

    FUNCTION parse_bind_timestamp(p_str IN VARCHAR2) RETURN TIMESTAMP IS
        v VARCHAR2(4000) := TRIM(p_str);
    BEGIN
        IF v IS NULL THEN
            RETURN NULL;
        END IF;
        BEGIN RETURN TO_TIMESTAMP(v, 'YYYY-MM-DD HH24:MI:SS.FF'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_TIMESTAMP(v, 'YYYY-MM-DD HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_TIMESTAMP(v, 'MM/DD/YYYY HH24:MI:SS.FF'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN TO_TIMESTAMP(v, 'MM/DD/YYYY HH24:MI:SS'); EXCEPTION WHEN OTHERS THEN NULL; END;
        BEGIN RETURN CAST(parse_bind_date(v) AS TIMESTAMP); EXCEPTION WHEN OTHERS THEN NULL; END;
        RAISE_APPLICATION_ERROR(-20949, 'Unparseable TIMESTAMP bind: '||SUBSTR(v,1,80));
    END parse_bind_timestamp;

    FUNCTION canonical_bind_value(
        p_anydata IN ANYDATA,
        p_dtype   IN NUMBER,
        p_val_str IN VARCHAR2
    ) RETURN VARCHAR2 IS
        v_status PLS_INTEGER;
        v_date   DATE;
        v_num    NUMBER;
        v_ts     TIMESTAMP;
        v_tn     VARCHAR2(128);
    BEGIN
        IF p_anydata IS NOT NULL THEN
            BEGIN
                v_tn := p_anydata.GetTypeName();
            EXCEPTION WHEN OTHERS THEN
                v_tn := NULL;
            END;

            IF p_dtype = 12 OR (v_tn IS NOT NULL AND INSTR(UPPER(v_tn), 'DATE') > 0
                                AND INSTR(UPPER(v_tn), 'UPDATE') = 0) THEN
                BEGIN
                    v_status := p_anydata.GetDate(v_date);
                    IF v_status = DBMS_TYPES.SUCCESS AND v_date IS NOT NULL THEN
                        RETURN TO_CHAR(v_date, 'YYYY-MM-DD HH24:MI:SS');
                    END IF;
                EXCEPTION WHEN OTHERS THEN NULL;
                END;
            END IF;

            IF p_dtype IN (2, 100, 101) OR (v_tn IS NOT NULL AND INSTR(UPPER(v_tn), 'NUMBER') > 0) THEN
                BEGIN
                    v_status := p_anydata.GetNumber(v_num);
                    IF v_status = DBMS_TYPES.SUCCESS AND v_num IS NOT NULL THEN
                        RETURN TRIM(TO_CHAR(v_num, 'TM9'));
                    END IF;
                EXCEPTION WHEN OTHERS THEN NULL;
                END;
            END IF;

            IF p_dtype IN (180, 181, 231) OR (v_tn IS NOT NULL AND INSTR(UPPER(v_tn), 'TIMESTAMP') > 0) THEN
                BEGIN
                    v_status := p_anydata.GetTimestamp(v_ts);
                    IF v_status = DBMS_TYPES.SUCCESS AND v_ts IS NOT NULL THEN
                        RETURN TO_CHAR(v_ts, 'YYYY-MM-DD HH24:MI:SS.FF');
                    END IF;
                EXCEPTION WHEN OTHERS THEN NULL;
                END;
            END IF;
        END IF;

        IF p_dtype = 12 AND p_val_str IS NOT NULL THEN
            BEGIN
                RETURN TO_CHAR(parse_bind_date(p_val_str), 'YYYY-MM-DD HH24:MI:SS');
            EXCEPTION WHEN OTHERS THEN
                RETURN p_val_str;
            END;
        END IF;

        IF p_dtype IN (180, 181, 231) AND p_val_str IS NOT NULL THEN
            BEGIN
                RETURN TO_CHAR(parse_bind_timestamp(p_val_str), 'YYYY-MM-DD HH24:MI:SS.FF');
            EXCEPTION WHEN OTHERS THEN
                RETURN p_val_str;
            END;
        END IF;

        RETURN p_val_str;
    END canonical_bind_value;

    -- Scan CLOB for :name / :1 placeholders (same rules as ST_EXECUTE_TUNING_SET).
    PROCEDURE scan_placeholders(
        p_sql      IN CLOB,
        p_count    OUT NUMBER,
        p_distinct OUT NUMBER
    ) IS
        TYPE t_seen IS TABLE OF BOOLEAN INDEX BY VARCHAR2(128);
        v_seen  t_seen;
        v_cnt   NUMBER := 0;
        v_dist  NUMBER := 0;
        v_len   NUMBER;
        v_off   NUMBER := 1;
        v_clen  NUMBER;
        v_chunk VARCHAR2(32767);
        v_pos   NUMBER;
        v_nx    VARCHAR2(1);
        v_name  VARCHAR2(128);
        v_j     NUMBER;
        v_ch    VARCHAR2(1);
    BEGIN
        p_count := 0;
        p_distinct := 0;
        IF p_sql IS NULL THEN
            RETURN;
        END IF;
        v_len := NVL(DBMS_LOB.GETLENGTH(p_sql), 0);
        IF v_len = 0 THEN
            RETURN;
        END IF;
        IF DBMS_LOB.INSTR(p_sql, ':') = 0 THEN
            RETURN;
        END IF;
        WHILE v_off <= v_len LOOP
            v_clen := LEAST(32767, v_len - v_off + 1);
            v_chunk := DBMS_LOB.SUBSTR(p_sql, v_clen, v_off);
            v_pos := 1;
            WHILE v_pos <= LENGTH(v_chunk) LOOP
                IF SUBSTR(v_chunk, v_pos, 1) = ':' AND v_pos < LENGTH(v_chunk) THEN
                    v_nx := SUBSTR(v_chunk, v_pos + 1, 1);
                    IF REGEXP_LIKE(v_nx, '[A-Za-z0-9_]') THEN
                        v_name := v_nx;
                        v_j := v_pos + 2;
                        WHILE v_j <= LENGTH(v_chunk) LOOP
                            v_ch := SUBSTR(v_chunk, v_j, 1);
                            EXIT WHEN NOT REGEXP_LIKE(v_ch, '[A-Za-z0-9_]');
                            v_name := v_name || v_ch;
                            v_j := v_j + 1;
                        END LOOP;
                        v_cnt := v_cnt + 1;
                        IF NOT v_seen.EXISTS(UPPER(v_name)) THEN
                            v_seen(UPPER(v_name)) := TRUE;
                            v_dist := v_dist + 1;
                        END IF;
                        v_pos := v_j;
                        CONTINUE;
                    END IF;
                END IF;
                v_pos := v_pos + 1;
            END LOOP;
            v_off := v_off + v_clen;
        END LOOP;
        p_count := v_cnt;
        p_distinct := v_dist;
    END scan_placeholders;

    FUNCTION count_placeholders(p_sql IN CLOB) RETURN NUMBER IS
        v_c NUMBER;
        v_d NUMBER;
    BEGIN
        scan_placeholders(p_sql, v_c, v_d);
        RETURN v_c;
    END count_placeholders;

    FUNCTION count_distinct_bind_names(p_sql IN CLOB) RETURN NUMBER IS
        v_c NUMBER;
        v_d NUMBER;
    BEGIN
        scan_placeholders(p_sql, v_c, v_d);
        RETURN v_d;
    END count_distinct_bind_names;

    FUNCTION classify_bind_health(
        p_expected IN NUMBER,
        p_captured IN NUMBER
    ) RETURN VARCHAR2 IS
        v_exp NUMBER := NVL(p_expected, 0);
        v_cap NUMBER := NVL(p_captured, 0);
    BEGIN
        IF v_exp <= 0 THEN
            RETURN 'NONE';
        ELSIF v_cap <= 0 THEN
            RETURN 'MISSING';
        ELSIF v_cap < v_exp THEN
            RETURN 'PARTIAL';
        ELSE
            RETURN 'COMPLETE';
        END IF;
    END classify_bind_health;

    PROCEDURE refresh_health(p_tuning_set_name IN VARCHAR2) IS
        v_expected NUMBER;
        v_captured NUMBER;
        v_status   VARCHAR2(20);
        v_none     NUMBER := 0;
        v_ok       NUMBER := 0;
        v_part     NUMBER := 0;
        v_miss     NUMBER := 0;
        v_shown    NUMBER := 0;
    BEGIN
        ensure_columns;

        FOR r IN (
            SELECT tuning_set_id, sql_id, sql_text, elapsed_time
              FROM tbl_tuning_set
             WHERE tuning_set_name = p_tuning_set_name
               AND execution_context = 'SOURCE'
        ) LOOP
            v_expected := count_distinct_bind_names(r.sql_text);
            SELECT COUNT(*) INTO v_captured
              FROM tbl_bind_variables
             WHERE tuning_set_id = r.tuning_set_id;
            v_status := classify_bind_health(v_expected, v_captured);

            UPDATE tbl_tuning_set
               SET bind_capture_status = v_status,
                   bind_placeholder_cnt = v_expected,
                   bind_captured_cnt = v_captured,
                   modified_date = SYSTIMESTAMP
             WHERE tuning_set_id = r.tuning_set_id;

            CASE v_status
                WHEN 'NONE'     THEN v_none := v_none + 1;
                WHEN 'COMPLETE' THEN v_ok := v_ok + 1;
                WHEN 'PARTIAL'  THEN v_part := v_part + 1;
                ELSE v_miss := v_miss + 1;
            END CASE;
        END LOOP;

        COMMIT;

        DBMS_OUTPUT.PUT_LINE('--------------------------------------------');
        DBMS_OUTPUT.PUT_LINE('Bind health [' || p_tuning_set_name || ']');
        DBMS_OUTPUT.PUT_LINE('  NONE=' || v_none ||
                             ' COMPLETE=' || v_ok ||
                             ' PARTIAL=' || v_part ||
                             ' MISSING=' || v_miss);
        IF v_miss + v_part > 0 THEN
            DBMS_OUTPUT.PUT_LINE('  Incomplete (sql_id expected/captured, top elapsed):');
            FOR r2 IN (
                SELECT sql_id, bind_placeholder_cnt, bind_captured_cnt, bind_capture_status
                  FROM tbl_tuning_set
                 WHERE tuning_set_name = p_tuning_set_name
                   AND execution_context = 'SOURCE'
                   AND bind_capture_status IN ('MISSING', 'PARTIAL')
                 ORDER BY NVL(elapsed_time, 0) DESC
            ) LOOP
                v_shown := v_shown + 1;
                EXIT WHEN v_shown > 15;
                DBMS_OUTPUT.PUT_LINE('    ' || r2.bind_capture_status || ' ' ||
                                     r2.sql_id || ' ' ||
                                     NVL(r2.bind_placeholder_cnt,0) || '/' ||
                                     NVL(r2.bind_captured_cnt,0));
            END LOOP;
            DBMS_OUTPUT.PUT_LINE('  MISSING SQL will be classified MISSING_BIND at Execute (set continues).');
        END IF;
        DBMS_OUTPUT.PUT_LINE('--------------------------------------------');
    END refresh_health;

END ST_BIND_UTIL;
/

SHOW ERRORS PACKAGE BODY ST_BIND_UTIL
PROMPT ST_BIND_UTIL created successfully.

BEGIN
  ST_BIND_UTIL.ensure_columns;
END;
/
