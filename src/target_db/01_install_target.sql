SET SERVEROUTPUT ON
SET ECHO ON
SET FEEDBACK ON

PROMPT ============================================================
PROMPT SQL-TESTER Target Install
PROMPT ============================================================

-- Remove legacy CSV Import (deleted in v0.1.2). Reinstall must not leave it VALID.
BEGIN
  FOR r IN (
    SELECT object_name FROM user_objects
     WHERE object_type = 'PROCEDURE'
       AND object_name IN ('ST_EXPORT_TUNING_SET', 'ST_IMPORT_TUNING_SET')
  ) LOOP
    EXECUTE IMMEDIATE 'DROP PROCEDURE ' || r.object_name;
    DBMS_OUTPUT.PUT_LINE('Dropped legacy ' || r.object_name);
  END LOOP;
END;
/

@@../shared/01_create_tables.sql
@@../shared/04_st_bind_util.sql
@@../shared/05_st_pack_unpack.sql
@@./procedures/01_st_execute_tuning_set.sql
@@./procedures/02_st_analyze_performance.sql
@@./procedures/03_st_generate_report.sql
@@./procedures/04_st_result_view.sql
@@./procedures/05_st_clone_tuning_set.sql

PROMPT Target install complete.
PROMPT Transfer: user impdp staging tables then ST_UNPACK_TUNING_SET.
PROMPT Note: DBA must create/grant ST_REPORT_DIR (and ST_IMPORT_DIR for Data Pump).
