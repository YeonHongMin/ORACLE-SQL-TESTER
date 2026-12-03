--------------------------------------------------------------------------------
-- SQL-TESTER: ST_PACK_TUNING_SET / ST_UNPACK_TUNING_SET
-- Pack/Unpack staging. Product does not call Data Pump.
-- User: PACK → expdp tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND → scp -rp → impdp → UNPACK
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON
SET ECHO ON

PROMPT ============================================
PROMPT Creating ST_PACK / ST_UNPACK (staging)
PROMPT ============================================

DECLARE
  PROCEDURE add_tab(p_sql CLOB) IS
  BEGIN
    EXECUTE IMMEDIATE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLCODE NOT IN (-955, -2260, -2275) THEN RAISE; END IF;
  END;
BEGIN
  add_tab(q'[
    CREATE TABLE tbl_st_stg_sql (
      pack_name VARCHAR2(128) NOT NULL,
      src_tuning_set_id NUMBER NOT NULL,
      tuning_set_name VARCHAR2(128) NOT NULL,
      sql_id VARCHAR2(13) NOT NULL,
      sql_text CLOB NOT NULL,
      plan_hash_value NUMBER, sql_exec_id NUMBER,
      elapsed_time NUMBER, cpu_time NUMBER, disk_reads NUMBER, buffer_gets NUMBER,
      rows_processed NUMBER, parse_calls NUMBER, executions NUMBER,
      last_active_time TIMESTAMP, is_executable CHAR(1),
      execution_status VARCHAR2(50), error_message VARCHAR2(500),
      bind_capture_status VARCHAR2(20), bind_placeholder_cnt NUMBER, bind_captured_cnt NUMBER,
      packed_date TIMESTAMP DEFAULT SYSTIMESTAMP,
      CONSTRAINT pk_st_stg_sql PRIMARY KEY (pack_name, src_tuning_set_id)
    )]' );
  add_tab(q'[
    CREATE TABLE tbl_st_stg_bind (
      pack_name VARCHAR2(128) NOT NULL,
      src_tuning_set_id NUMBER NOT NULL,
      sql_id VARCHAR2(13) NOT NULL,
      bind_position NUMBER NOT NULL,
      bind_name VARCHAR2(128),
      bind_datatype_code NUMBER,
      bind_datatype_name VARCHAR2(30),
      bind_value VARCHAR2(4000),
      bind_length NUMBER,
      CONSTRAINT pk_st_stg_bind PRIMARY KEY (pack_name, src_tuning_set_id, bind_position)
    )]' );
END;
/

CREATE OR REPLACE PROCEDURE ST_PACK_TUNING_SET (
    p_tuning_set_name IN VARCHAR2,
    p_pack_name       IN VARCHAR2 DEFAULT NULL,
    p_exclusive       IN VARCHAR2 DEFAULT 'Y'  -- Y: truncate staging (simple expdp, no query=)
)
AS
    v_pack  VARCHAR2(128) := NVL(TRIM(p_pack_name), TRIM(p_tuning_set_name));
    v_sql   NUMBER := 0;
    v_bind  NUMBER := 0;
BEGIN
    IF v_pack IS NULL THEN
        RAISE_APPLICATION_ERROR(-20070, 'tuning set / pack name required');
    END IF;
    ST_BIND_UTIL.ensure_columns;

    IF UPPER(TRIM(NVL(p_exclusive,'Y'))) IN ('Y','YES','1') THEN
        EXECUTE IMMEDIATE 'TRUNCATE TABLE tbl_st_stg_bind';
        EXECUTE IMMEDIATE 'TRUNCATE TABLE tbl_st_stg_sql';
    ELSE
        DELETE FROM tbl_st_stg_bind WHERE pack_name = v_pack;
        DELETE FROM tbl_st_stg_sql  WHERE pack_name = v_pack;
    END IF;

    INSERT INTO tbl_st_stg_sql (
        pack_name, src_tuning_set_id, tuning_set_name, sql_id, sql_text,
        plan_hash_value, sql_exec_id, elapsed_time, cpu_time, disk_reads, buffer_gets,
        rows_processed, parse_calls, executions, last_active_time,
        is_executable, execution_status, error_message,
        bind_capture_status, bind_placeholder_cnt, bind_captured_cnt, packed_date
    )
    SELECT v_pack, t.tuning_set_id, t.tuning_set_name, t.sql_id, t.sql_text,
           t.plan_hash_value, t.sql_exec_id, t.elapsed_time, t.cpu_time, t.disk_reads, t.buffer_gets,
           t.rows_processed, t.parse_calls, t.executions, t.last_active_time,
           t.is_executable, t.execution_status, t.error_message,
           t.bind_capture_status, t.bind_placeholder_cnt, t.bind_captured_cnt, SYSTIMESTAMP
      FROM tbl_tuning_set t
     WHERE t.tuning_set_name = p_tuning_set_name
       AND t.execution_context = 'SOURCE';
    v_sql := SQL%ROWCOUNT;

    INSERT INTO tbl_st_stg_bind (
        pack_name, src_tuning_set_id, sql_id, bind_position, bind_name,
        bind_datatype_code, bind_datatype_name, bind_value, bind_length
    )
    SELECT v_pack, b.tuning_set_id, b.sql_id, b.bind_position, b.bind_name,
           b.bind_datatype_code, b.bind_datatype_name, b.bind_value, b.bind_length
      FROM tbl_bind_variables b
      JOIN tbl_tuning_set t ON t.tuning_set_id = b.tuning_set_id
     WHERE t.tuning_set_name = p_tuning_set_name
       AND t.execution_context = 'SOURCE';
    v_bind := SQL%ROWCOUNT;

    COMMIT;
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('PACK '||p_tuning_set_name||' -> staging pack_name='||v_pack);
    DBMS_OUTPUT.PUT_LINE('SQL='||v_sql||' binds='||v_bind);
    DBMS_OUTPUT.PUT_LINE('User next (not product):');
    DBMS_OUTPUT.PUT_LINE('  expdp ... tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND dumpfile='||v_pack||'.dmp');
    DBMS_OUTPUT.PUT_LINE('  scp -rp <dump dir> <target>:<dir>');
    DBMS_OUTPUT.PUT_LINE('  impdp ... then ST_UNPACK_TUNING_SET('''||v_pack||''')');
    DBMS_OUTPUT.PUT_LINE('============================================');
    IF v_sql = 0 THEN
        RAISE_APPLICATION_ERROR(-20071, 'No SOURCE rows for '||p_tuning_set_name);
    END IF;
END ST_PACK_TUNING_SET;
/
SHOW ERRORS PROCEDURE ST_PACK_TUNING_SET

CREATE OR REPLACE PROCEDURE ST_UNPACK_TUNING_SET (
    p_pack_name       IN VARCHAR2,
    p_tuning_set_name IN VARCHAR2 DEFAULT NULL,
    p_import_mode     IN VARCHAR2 DEFAULT 'REPLACE'
)
AS
    v_set   VARCHAR2(128) := NVL(TRIM(p_tuning_set_name), TRIM(p_pack_name));
    v_mode  VARCHAR2(20)  := UPPER(TRIM(NVL(p_import_mode, 'REPLACE')));
    v_new   NUMBER;
    v_sql   NUMBER := 0;
    v_bind  NUMBER := 0;
    v_n     NUMBER;
BEGIN
    IF TRIM(p_pack_name) IS NULL THEN
        RAISE_APPLICATION_ERROR(-20072, 'p_pack_name required');
    END IF;
    ST_BIND_UTIL.ensure_columns;

    SELECT COUNT(*) INTO v_n FROM tbl_st_stg_sql WHERE pack_name = p_pack_name;
    IF v_n = 0 THEN
        RAISE_APPLICATION_ERROR(-20073,
            'No staging rows for pack_name='||p_pack_name||
            ' — impdp TBL_ST_STG_SQL/TBL_ST_STG_BIND first');
    END IF;

    IF v_mode NOT IN ('REPLACE', 'MERGE', 'INSERT') THEN
        RAISE_APPLICATION_ERROR(-20074, 'p_import_mode must be REPLACE|MERGE|INSERT');
    END IF;

    IF v_mode = 'REPLACE' THEN
        DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
            SELECT tuning_set_id FROM tbl_tuning_set
             WHERE tuning_set_name = v_set AND execution_context = 'SOURCE');
        DELETE FROM tbl_tuning_set
         WHERE tuning_set_name = v_set AND execution_context = 'SOURCE';
    END IF;

    FOR r IN (
        SELECT pack_name, src_tuning_set_id, tuning_set_name, sql_id, sql_text,
               plan_hash_value, sql_exec_id, elapsed_time, cpu_time, disk_reads, buffer_gets,
               rows_processed, parse_calls, executions, last_active_time,
               is_executable, execution_status, error_message,
               bind_capture_status, bind_placeholder_cnt, bind_captured_cnt
          FROM tbl_st_stg_sql WHERE pack_name = p_pack_name
    ) LOOP
        IF v_mode = 'INSERT' THEN
            SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
             WHERE tuning_set_name = v_set AND sql_id = r.sql_id
               AND execution_context = 'SOURCE';
            IF v_n > 0 THEN
                CONTINUE;
            END IF;
        END IF;

        IF v_mode = 'MERGE' THEN
            BEGIN
                SELECT tuning_set_id INTO v_new FROM tbl_tuning_set
                 WHERE tuning_set_name = v_set AND sql_id = r.sql_id
                   AND execution_context = 'SOURCE';
                UPDATE tbl_tuning_set SET
                    sql_text = r.sql_text,
                    plan_hash_value = r.plan_hash_value,
                    elapsed_time = r.elapsed_time,
                    cpu_time = r.cpu_time,
                    disk_reads = r.disk_reads,
                    buffer_gets = r.buffer_gets,
                    rows_processed = r.rows_processed,
                    parse_calls = r.parse_calls,
                    executions = r.executions,
                    last_active_time = r.last_active_time,
                    is_executable = r.is_executable,
                    bind_capture_status = r.bind_capture_status,
                    bind_placeholder_cnt = r.bind_placeholder_cnt,
                    bind_captured_cnt = r.bind_captured_cnt,
                    modified_date = SYSTIMESTAMP
                 WHERE tuning_set_id = v_new;
            EXCEPTION WHEN NO_DATA_FOUND THEN
                v_new := NULL;
            END;
        ELSE
            v_new := NULL;
        END IF;

        IF v_new IS NULL THEN
            v_new := seq_tuning_set_id.NEXTVAL;
            INSERT INTO tbl_tuning_set (
                tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
                sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
                buffer_gets, rows_processed, parse_calls, executions, last_active_time,
                is_executable, execution_status, error_message,
                bind_capture_status, bind_placeholder_cnt, bind_captured_cnt,
                created_date, modified_date
            ) VALUES (
                v_new, v_set, r.sql_id, r.sql_text, r.plan_hash_value,
                r.sql_exec_id, 'SOURCE', r.elapsed_time, r.cpu_time, r.disk_reads,
                r.buffer_gets, r.rows_processed, r.parse_calls, r.executions, r.last_active_time,
                r.is_executable, r.execution_status, r.error_message,
                r.bind_capture_status, r.bind_placeholder_cnt, r.bind_captured_cnt,
                SYSTIMESTAMP, SYSTIMESTAMP
            );
        END IF;
        v_sql := v_sql + 1;

        DELETE FROM tbl_bind_variables WHERE tuning_set_id = v_new;
        INSERT INTO tbl_bind_variables (
            bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
            bind_datatype_code, bind_datatype_name, bind_value, bind_length, created_date
        )
        SELECT seq_bind_var_id.NEXTVAL, v_new, b.sql_id, b.bind_position, b.bind_name,
               b.bind_datatype_code, b.bind_datatype_name, b.bind_value, b.bind_length, SYSTIMESTAMP
          FROM tbl_st_stg_bind b
         WHERE b.pack_name = p_pack_name
           AND b.src_tuning_set_id = r.src_tuning_set_id;
        v_bind := v_bind + SQL%ROWCOUNT;
    END LOOP;

    COMMIT;
    ST_BIND_UTIL.refresh_health(v_set);
    DBMS_OUTPUT.PUT_LINE('UNPACK pack='||p_pack_name||' -> set='||v_set||
                         ' SQL='||v_sql||' binds='||v_bind);
END ST_UNPACK_TUNING_SET;
/
SHOW ERRORS PROCEDURE ST_UNPACK_TUNING_SET

PROMPT ST_PACK_TUNING_SET / ST_UNPACK_TUNING_SET created.
