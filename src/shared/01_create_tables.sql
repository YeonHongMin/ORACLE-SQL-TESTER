--------------------------------------------------------------------------------
-- SQL-TESTER: shared tables / sequences
-- 01_create_tables.sql
-- Tables: ST_DATA | Indexes: ST_IDX
-- Run as SQLTESTER after 00_create_sqltester_user.sql
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON
SET ECHO ON
SET VERIFY OFF

DEFINE st_data_ts = 'ST_DATA'
DEFINE st_idx_ts  = 'ST_IDX'

PROMPT ============================================
PROMPT Creating SQL-TESTER tables on &&st_data_ts
PROMPT ============================================

--------------------------------------------------------------------------------
-- Optional cleanup (uncomment in lab only)
--------------------------------------------------------------------------------
/*
DROP TABLE tbl_execution_error CASCADE CONSTRAINTS;
DROP TABLE tbl_st_analysis CASCADE CONSTRAINTS;
DROP TABLE tbl_bind_variables CASCADE CONSTRAINTS;
DROP TABLE tbl_tuning_set CASCADE CONSTRAINTS;
DROP SEQUENCE seq_tuning_set_id;
DROP SEQUENCE seq_bind_var_id;
DROP SEQUENCE seq_analysis_id;
DROP SEQUENCE seq_error_id;
*/

--------------------------------------------------------------------------------
-- 1. tbl_tuning_set
--------------------------------------------------------------------------------
PROMPT Creating tbl_tuning_set...

CREATE TABLE tbl_tuning_set (
    tuning_set_id       NUMBER          PRIMARY KEY
        USING INDEX TABLESPACE &&st_idx_ts,
    tuning_set_name     VARCHAR2(128)   NOT NULL,
    sql_id              VARCHAR2(13)    NOT NULL,
    sql_text            CLOB            NOT NULL,
    plan_hash_value     NUMBER,
    sql_exec_id         NUMBER,
    execution_context   VARCHAR2(30),       -- 'SOURCE' or 'TARGET'
    elapsed_time        NUMBER,             -- microseconds
    cpu_time            NUMBER,             -- microseconds
    disk_reads          NUMBER,
    buffer_gets         NUMBER,
    rows_processed      NUMBER,
    parse_calls         NUMBER,
    executions          NUMBER          DEFAULT 1,
    last_active_time    TIMESTAMP,
    is_executable       CHAR(1)         DEFAULT 'Y' CHECK (is_executable IN ('Y', 'N')),
    execution_status    VARCHAR2(50),
    error_message       VARCHAR2(500),
    bind_capture_status VARCHAR2(20),       -- NONE|COMPLETE|PARTIAL|MISSING
    bind_placeholder_cnt NUMBER,
    bind_captured_cnt   NUMBER,
    created_date        TIMESTAMP       DEFAULT SYSTIMESTAMP,
    modified_date       TIMESTAMP       DEFAULT SYSTIMESTAMP,
    CONSTRAINT uk_tuning_sql UNIQUE (tuning_set_name, sql_id, execution_context)
        USING INDEX TABLESPACE &&st_idx_ts
) TABLESPACE &&st_data_ts
LOB (sql_text) STORE AS SECUREFILE (TABLESPACE &&st_data_ts ENABLE STORAGE IN ROW);

COMMENT ON TABLE tbl_tuning_set IS 'SQL tuning set base — SOURCE/TARGET execution results';
COMMENT ON COLUMN tbl_tuning_set.execution_context IS 'SOURCE: capture, TARGET: replay result';
COMMENT ON COLUMN tbl_tuning_set.disk_reads IS 'Physical reads (V$SQL / V$MYSTAT)';
COMMENT ON COLUMN tbl_tuning_set.buffer_gets IS 'Logical reads (V$SQL / V$MYSTAT)';
COMMENT ON COLUMN tbl_tuning_set.bind_capture_status IS 'NONE|COMPLETE|PARTIAL|MISSING — ST_BIND_UTIL.refresh_health';
COMMENT ON COLUMN tbl_tuning_set.bind_placeholder_cnt IS 'Distinct :bind names in SQL text';
COMMENT ON COLUMN tbl_tuning_set.bind_captured_cnt IS 'Rows in tbl_bind_variables for this SQL';

CREATE SEQUENCE seq_tuning_set_id START WITH 1 INCREMENT BY 1 NOCACHE;

CREATE INDEX idx_tuning_sql_id ON tbl_tuning_set(sql_id) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_tuning_context ON tbl_tuning_set(execution_context) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_tuning_set_name ON tbl_tuning_set(tuning_set_name) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_tuning_executable ON tbl_tuning_set(is_executable) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_tuning_status ON tbl_tuning_set(execution_status) TABLESPACE &&st_idx_ts;

PROMPT tbl_tuning_set created successfully.

--------------------------------------------------------------------------------
-- 2. tbl_bind_variables
--------------------------------------------------------------------------------
PROMPT Creating tbl_bind_variables...

CREATE TABLE tbl_bind_variables (
    bind_var_id         NUMBER          PRIMARY KEY
        USING INDEX TABLESPACE &&st_idx_ts,
    tuning_set_id       NUMBER          NOT NULL,
    sql_id              VARCHAR2(13)    NOT NULL,
    bind_position       NUMBER          NOT NULL,
    bind_name           VARCHAR2(128),
    bind_datatype_code  NUMBER,
    bind_datatype_name  VARCHAR2(30),
    bind_value          VARCHAR2(4000),
    bind_length         NUMBER,
    created_date        TIMESTAMP       DEFAULT SYSTIMESTAMP,
    CONSTRAINT fk_bind_tuning FOREIGN KEY (tuning_set_id)
        REFERENCES tbl_tuning_set(tuning_set_id) ON DELETE CASCADE
) TABLESPACE &&st_data_ts;

COMMENT ON TABLE tbl_bind_variables IS 'Bind variables for replay';
COMMENT ON COLUMN tbl_bind_variables.bind_datatype_code IS 'V$SQL_BIND_CAPTURE.datatype';
COMMENT ON COLUMN tbl_bind_variables.bind_datatype_name IS 'NUMBER, VARCHAR2, DATE, ...';
COMMENT ON COLUMN tbl_bind_variables.bind_value IS 'Canonical bind string: ANYDATA preferred, else value_string. DATE=YYYY-MM-DD HH24:MI:SS';

CREATE SEQUENCE seq_bind_var_id START WITH 1 INCREMENT BY 1 NOCACHE;

CREATE INDEX idx_bind_sql_id ON tbl_bind_variables(sql_id) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_bind_tuning_id ON tbl_bind_variables(tuning_set_id) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_bind_position ON tbl_bind_variables(tuning_set_id, bind_position) TABLESPACE &&st_idx_ts;

PROMPT tbl_bind_variables created successfully.

--------------------------------------------------------------------------------
-- 2b. Staging tables for user Data Pump / scp -rp
-- Product does NOT call Data Pump. User: PACK → expdp + scp -rp → impdp → UNPACK.
--------------------------------------------------------------------------------
PROMPT Creating TBL_ST_STG_SQL / TBL_ST_STG_BIND (if missing)...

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
      pack_name             VARCHAR2(128)   NOT NULL,
      src_tuning_set_id     NUMBER          NOT NULL,
      tuning_set_name       VARCHAR2(128)   NOT NULL,
      sql_id                VARCHAR2(13)    NOT NULL,
      sql_text              CLOB            NOT NULL,
      plan_hash_value       NUMBER,
      sql_exec_id           NUMBER,
      elapsed_time          NUMBER,
      cpu_time              NUMBER,
      disk_reads            NUMBER,
      buffer_gets           NUMBER,
      rows_processed        NUMBER,
      parse_calls           NUMBER,
      executions            NUMBER,
      last_active_time      TIMESTAMP,
      is_executable         CHAR(1),
      execution_status      VARCHAR2(50),
      error_message         VARCHAR2(500),
      bind_capture_status   VARCHAR2(20),
      bind_placeholder_cnt  NUMBER,
      bind_captured_cnt     NUMBER,
      packed_date           TIMESTAMP       DEFAULT SYSTIMESTAMP,
      CONSTRAINT pk_st_stg_sql PRIMARY KEY (pack_name, src_tuning_set_id)
          USING INDEX TABLESPACE &&st_idx_ts
    ) TABLESPACE &&st_data_ts
    LOB (sql_text) STORE AS SECUREFILE (TABLESPACE &&st_data_ts ENABLE STORAGE IN ROW)
  ]');
  add_tab(q'[
    CREATE TABLE tbl_st_stg_bind (
      pack_name             VARCHAR2(128)   NOT NULL,
      src_tuning_set_id     NUMBER          NOT NULL,
      sql_id                VARCHAR2(13)    NOT NULL,
      bind_position         NUMBER          NOT NULL,
      bind_name             VARCHAR2(128),
      bind_datatype_code    NUMBER,
      bind_datatype_name    VARCHAR2(30),
      bind_value            VARCHAR2(4000),
      bind_length           NUMBER,
      CONSTRAINT pk_st_stg_bind PRIMARY KEY (pack_name, src_tuning_set_id, bind_position)
          USING INDEX TABLESPACE &&st_idx_ts
    ) TABLESPACE &&st_data_ts
  ]');
  add_tab('CREATE INDEX idx_stg_sql_name ON tbl_st_stg_sql(tuning_set_name) TABLESPACE &&st_idx_ts');
  add_tab('CREATE INDEX idx_stg_bind_pack ON tbl_st_stg_bind(pack_name, sql_id) TABLESPACE &&st_idx_ts');
END;
/

COMMENT ON TABLE tbl_st_stg_sql IS 'User Data Pump/scp staging Not written by DBMS_DATAPUMP.';
COMMENT ON TABLE tbl_st_stg_bind IS 'Bind rows for TBL_ST_STG_SQL. User expdp both tables together.';

PROMPT Staging tables ready.

--------------------------------------------------------------------------------
-- 3. tbl_st_analysis
--------------------------------------------------------------------------------
PROMPT Creating tbl_st_analysis...

CREATE TABLE tbl_st_analysis (
    analysis_id             NUMBER          PRIMARY KEY
        USING INDEX TABLESPACE &&st_idx_ts,
    tuning_set_name         VARCHAR2(128)   NOT NULL,
    sql_id                  VARCHAR2(13)    NOT NULL,
    source_plan_hash        NUMBER,
    target_plan_hash        NUMBER,
    source_elapsed_time     NUMBER,
    target_elapsed_time     NUMBER,
    source_cpu_time         NUMBER,
    target_cpu_time         NUMBER,
    source_buffer_gets      NUMBER,
    target_buffer_gets      NUMBER,
    source_disk_reads       NUMBER,
    target_disk_reads       NUMBER,
    buffer_get_change_pct   NUMBER,
    elapsed_change_pct      NUMBER,
    is_plan_changed         CHAR(1)         CHECK (is_plan_changed IN ('Y', 'N')),
    is_performance_regress  CHAR(1)         CHECK (is_performance_regress IN ('Y', 'N')),
    compare_verdict         VARCHAR2(40),   -- PLAN_REGRESS|LIO_REGRESS|ENV_FASTER_WORSE_SQL|...
    analysis_date           TIMESTAMP       DEFAULT SYSTIMESTAMP,
    CONSTRAINT uk_analysis_sql UNIQUE (tuning_set_name, sql_id)
        USING INDEX TABLESPACE &&st_idx_ts
) TABLESPACE &&st_data_ts;

COMMENT ON TABLE tbl_st_analysis IS 'SOURCE vs TARGET performance comparison';
COMMENT ON COLUMN tbl_st_analysis.buffer_get_change_pct IS 'Buffer gets change % (positive = regression)';
COMMENT ON COLUMN tbl_st_analysis.is_plan_changed IS 'Plan hash changed Y/N';
COMMENT ON COLUMN tbl_st_analysis.is_performance_regress IS 'Regression flag (LIO/plan oriented for cross-host)';
COMMENT ON COLUMN tbl_st_analysis.compare_verdict IS 'PLAN_REGRESS|LIO_REGRESS|RUNTIME_REGRESS|IMPROVED|ENV_FASTER_WORSE_SQL|PLAN_ONLY|UNCHANGED';

CREATE SEQUENCE seq_analysis_id START WITH 1 INCREMENT BY 1 NOCACHE;

CREATE INDEX idx_analysis_plan_change ON tbl_st_analysis(is_plan_changed) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_analysis_regress ON tbl_st_analysis(is_performance_regress) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_analysis_tuning_set ON tbl_st_analysis(tuning_set_name) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_analysis_sql_id ON tbl_st_analysis(sql_id) TABLESPACE &&st_idx_ts;

PROMPT tbl_st_analysis created successfully.

--------------------------------------------------------------------------------
-- 4. tbl_execution_error
--------------------------------------------------------------------------------
PROMPT Creating tbl_execution_error...

CREATE TABLE tbl_execution_error (
    error_id            NUMBER          PRIMARY KEY
        USING INDEX TABLESPACE &&st_idx_ts,
    tuning_set_name     VARCHAR2(128)   NOT NULL,
    sql_id              VARCHAR2(13)    NOT NULL,
    sql_text            CLOB,
    error_type          VARCHAR2(50),
    error_code          NUMBER,
    error_message       VARCHAR2(1000),
    error_date          TIMESTAMP       DEFAULT SYSTIMESTAMP
) TABLESPACE &&st_data_ts
LOB (sql_text) STORE AS SECUREFILE (TABLESPACE &&st_data_ts ENABLE STORAGE IN ROW);

COMMENT ON TABLE tbl_execution_error IS 'Target execution error log';
COMMENT ON COLUMN tbl_execution_error.error_type IS 'MISSING_OBJECT, PERMISSION, TIMEOUT, SYNTAX, DATA_ERROR, OTHER';

CREATE SEQUENCE seq_error_id START WITH 1 INCREMENT BY 1 NOCACHE;

CREATE INDEX idx_error_type ON tbl_execution_error(error_type) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_error_tuning_set ON tbl_execution_error(tuning_set_name) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_error_sql_id ON tbl_execution_error(sql_id) TABLESPACE &&st_idx_ts;
CREATE INDEX idx_error_date ON tbl_execution_error(error_date) TABLESPACE &&st_idx_ts;

PROMPT tbl_execution_error created successfully.

--------------------------------------------------------------------------------
-- PLAN_TABLE (required for ST_EXECUTE_TUNING_SET p_exec_mode=EXPLAIN / p_select_only=Q)
-- Created here so definer-rights procedures need not CREATE TABLE (role privs).
--------------------------------------------------------------------------------
PROMPT Creating PLAN_TABLE (if missing)...

DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM user_tables WHERE table_name = 'PLAN_TABLE';
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE q'[
      CREATE TABLE plan_table (
        statement_id VARCHAR2(30),
        plan_id NUMBER,
        timestamp DATE,
        remarks VARCHAR2(4000),
        operation VARCHAR2(30),
        options VARCHAR2(255),
        object_node VARCHAR2(128),
        object_owner VARCHAR2(128),
        object_name VARCHAR2(128),
        object_alias VARCHAR2(261),
        object_instance NUMBER,
        object_type VARCHAR2(30),
        optimizer VARCHAR2(255),
        search_columns NUMBER,
        id NUMBER,
        parent_id NUMBER,
        depth NUMBER,
        position NUMBER,
        cost NUMBER,
        cardinality NUMBER,
        bytes NUMBER,
        other_tag VARCHAR2(255),
        partition_start VARCHAR2(255),
        partition_stop VARCHAR2(255),
        partition_id NUMBER,
        other LONG,
        distribution VARCHAR2(30),
        cpu_cost NUMBER,
        io_cost NUMBER,
        temp_space NUMBER,
        access_predicates VARCHAR2(4000),
        filter_predicates VARCHAR2(4000),
        projection VARCHAR2(4000),
        time NUMBER,
        qblock_name VARCHAR2(128)
      ) TABLESPACE &&st_data_ts]';
  END IF;
END;
/

--------------------------------------------------------------------------------
-- Verify
--------------------------------------------------------------------------------
PROMPT ============================================
PROMPT Verifying Created Objects
PROMPT ============================================

SELECT table_name, tablespace_name
FROM user_tables
WHERE table_name LIKE 'TBL_%' OR table_name = 'PLAN_TABLE'
ORDER BY table_name;

SELECT index_name, table_name, tablespace_name
FROM user_indexes
WHERE table_name LIKE 'TBL_%'
ORDER BY table_name, index_name;

SELECT sequence_name, last_number
FROM user_sequences
WHERE sequence_name LIKE 'SEQ_%'
ORDER BY sequence_name;

PROMPT ============================================
PROMPT Table Creation Complete
PROMPT ============================================
