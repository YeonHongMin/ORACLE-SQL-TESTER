--------------------------------------------------------------------------------
-- Source-side P1 verification: module filter + AWR merge smoke
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED

PROMPT === S1: Compile status ===
SELECT object_name, status FROM user_objects
 WHERE object_type='PROCEDURE'
   AND object_name IN (
     'ST_CAPTURE_QUERY_STATS','ST_CAPTURE_AWR_STATS','ST_CLONE_TUNING_SET')
 ORDER BY 1;

PROMPT === S2: Module filter capture (expect 0 or few if no module match) ===
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => 'ST_MOD_FILTER',
    p_days            => 7,
    p_min_elapsed_ms  => 0,
    p_max_rows        => 50,
    p_include_schemas => NULL,
    p_load_option     => 'INSERT',
    p_update_option   => 'REPLACE',
    p_module_like     => 'SQLTESTER_NO_SUCH_MODULE%',
    p_action_like     => NULL
  );
END;
/
SELECT COUNT(*) mod_filter_rows FROM tbl_tuning_set
 WHERE tuning_set_name='ST_MOD_FILTER' AND execution_context='SOURCE';

PROMPT === S3: Clone on source ===
BEGIN
  -- Ensure a small set exists; reuse ST_TYPE_001 if present else skip
  DECLARE
    v_n NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
     WHERE tuning_set_name='ST_TYPE_001' AND execution_context='SOURCE';
    IF v_n > 0 THEN
      ST_CLONE_TUNING_SET('ST_TYPE_001', 'ST_SRC_CLONE', 'N');
    ELSE
      DBMS_OUTPUT.PUT_LINE('SKIP clone: ST_TYPE_001 not on source');
    END IF;
  END;
END;
/
SELECT COUNT(*) src_clone FROM tbl_tuning_set WHERE tuning_set_name='ST_SRC_CLONE';

EXIT
