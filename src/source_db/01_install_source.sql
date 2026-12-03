SET SERVEROUTPUT ON
SET ECHO ON
SET FEEDBACK ON

PROMPT ============================================================
PROMPT SQL-TESTER Source Install
PROMPT ============================================================

-- Remove legacy CSV Export (deleted in v0.1.2). Reinstall must not leave it VALID.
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
@@./procedures/01_st_capture_query_stats.sql
@@./procedures/02_st_capture_awr_stats.sql
@@./procedures/03_st_merge_tuning_set.sql
@@./procedures/04_st_clone_tuning_set.sql

PROMPT Source install complete.
PROMPT Capture: ST_CAPTURE_QUERY_STATS | ST_CAPTURE_AWR_STATS
PROMPT Bind: ST_BIND_UTIL · Transfer: ST_PACK_TUNING_SET then user expdp/scp -rp.
