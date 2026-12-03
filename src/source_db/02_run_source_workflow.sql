SET SERVEROUTPUT ON
SET ECHO OFF
SET VERIFY OFF

ACCEPT tuning_set_name CHAR PROMPT 'Tuning set name [ST_SET_001]: ' DEFAULT 'ST_SET_001'
ACCEPT days_back NUMBER PROMPT 'Days back [1]: ' DEFAULT 1
ACCEPT min_elapsed_ms NUMBER PROMPT 'Min elapsed ms [100]: ' DEFAULT 100
ACCEPT max_rows NUMBER PROMPT 'Max rows [1000]: ' DEFAULT 1000

PROMPT Running source workflow (Capture → Merge → Pack staging)...
PROMPT Next is YOUR job: expdp TBL_ST_STG_* then scp -rp the dump.

BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '&tuning_set_name',
    p_days            => &days_back,
    p_min_elapsed_ms  => &min_elapsed_ms,
    p_max_rows        => &max_rows
  );
END;
/

BEGIN
  ST_MERGE_TUNING_SET(
    p_tuning_set_name => '&tuning_set_name'
  );
END;
/

BEGIN
  ST_PACK_TUNING_SET(
    p_tuning_set_name => '&tuning_set_name',
    p_exclusive       => 'Y'
  );
END;
/

PROMPT Source workflow complete. Staging is TBL_ST_STG_SQL / TBL_ST_STG_BIND.
PROMPT User: expdp tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND dumpfile=&tuning_set_name..dmp
PROMPT       scp -rp <directory OS path> <target>:<path>
PROMPT       impdp on Target, then ST_UNPACK_TUNING_SET
