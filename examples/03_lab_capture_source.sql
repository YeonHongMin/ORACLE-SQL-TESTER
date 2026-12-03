--------------------------------------------------------------------------------
-- LAB ONLY: capture SOE after charbench (Source / SQLTESTER)
-- Customer: call ST_CAPTURE_QUERY_STATS with your schemas / NULL include
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET VERIFY OFF

DEFINE st_set = 'ST_LAB_001'
DEFINE st_include = 'SOE'

PROMPT Lab capture: &&st_set include=&&st_include

BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '&st_set',
    p_days            => 1,
    p_min_elapsed_ms  => 0,
    p_max_rows        => 200,
    p_include_schemas => '&st_include'
  );
END;
/

BEGIN
  ST_MERGE_TUNING_SET(p_tuning_set_name => '&st_set');
END;
/

BEGIN
  ST_PACK_TUNING_SET(
    p_tuning_set_name => '&st_set',
    p_exclusive       => 'Y'
  );
END;
/

SELECT COUNT(*) soe_sqls
  FROM tbl_tuning_set
 WHERE tuning_set_name = '&st_set' AND execution_context = 'SOURCE';

SELECT COUNT(*) binds
  FROM tbl_bind_variables b
  JOIN tbl_tuning_set t ON t.tuning_set_id = b.tuning_set_id
 WHERE t.tuning_set_name = '&st_set';

EXIT
