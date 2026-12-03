--------------------------------------------------------------------------------
-- Optional: capture from AWR instead of (or in addition to) cursor cache
-- Example — last N days or explicit snap IDs
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED

-- List recent snaps (helper)
COLUMN begin_interval_time FORMAT A30
SELECT snap_id, begin_interval_time
  FROM dba_hist_snapshot
 WHERE dbid = (SELECT dbid FROM v$database)
 ORDER BY snap_id DESC
 FETCH FIRST 10 ROWS ONLY;

PROMPT === Capture from AWR into ST_AWR_001 ===
BEGIN
  ST_CAPTURE_AWR_STATS(
    p_tuning_set_name => 'ST_AWR_001',
    p_begin_snap      => NULL,          -- or explicit begin snap_id
    p_end_snap        => NULL,          -- or explicit end snap_id
    p_days            => 1,
    p_min_elapsed_ms  => 100,
    p_max_rows        => 200,
    p_include_schemas => NULL,          -- e.g. 'SOE,APP'
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE'
  );
END;
/

SELECT COUNT(*) sqls, SUM(executions) execs, ROUND(SUM(elapsed_time)/1e6,2) elap_s
  FROM tbl_tuning_set
 WHERE tuning_set_name='ST_AWR_001' AND execution_context='SOURCE';

EXIT
