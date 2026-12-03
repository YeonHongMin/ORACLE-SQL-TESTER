SET SERVEROUTPUT ON
SET ECHO OFF
SET VERIFY OFF

ACCEPT tuning_set_name CHAR PROMPT 'Tuning set name [ST_SET_001]: ' DEFAULT 'ST_SET_001'
ACCEPT timeout_sec NUMBER PROMPT 'Execution timeout sec [30]: ' DEFAULT 30
ACCEPT commit_interval NUMBER PROMPT 'Commit interval [100]: ' DEFAULT 100
ACCEPT select_only CHAR PROMPT 'Select-only Y/N [Y]: ' DEFAULT 'Y'
ACCEPT warm_runs NUMBER PROMPT 'Warm runs (discard) [1]: ' DEFAULT 1
ACCEPT measure_runs NUMBER PROMPT 'Measure runs (average) [1]: ' DEFAULT 1
ACCEPT buffer_threshold NUMBER PROMPT 'Buffer regress threshold pct [5]: ' DEFAULT 5
ACCEPT elapsed_threshold NUMBER PROMPT 'Elapsed regress threshold pct [0]: ' DEFAULT 0
ACCEPT report_dir CHAR PROMPT 'Report directory object [ST_REPORT_DIR]: ' DEFAULT 'ST_REPORT_DIR'
ACCEPT report_file CHAR PROMPT 'Report filename [st_report.html]: ' DEFAULT 'st_report.html'
ACCEPT top_n NUMBER PROMPT 'Top N report rows [20]: ' DEFAULT 20

PROMPT Running target workflow (Unpack staging → Execute → Analyze → Report)...
PROMPT Prerequisite: you already impdp TBL_ST_STG_SQL / TBL_ST_STG_BIND (or packed on this DB).

BEGIN
  ST_UNPACK_TUNING_SET(
    p_pack_name       => '&tuning_set_name',
    p_tuning_set_name => '&tuning_set_name',
    p_import_mode     => 'REPLACE'
  );
END;
/

BEGIN
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => '&tuning_set_name',
    p_timeout_sec     => &timeout_sec,
    p_commit_interval => &commit_interval,
    p_select_only     => '&select_only',
    p_warm_runs       => &warm_runs,
    p_measure_runs    => &measure_runs
  );
END;
/

BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name   => '&tuning_set_name',
    p_buffer_threshold  => &buffer_threshold,
    p_elapsed_threshold => &elapsed_threshold
  );
END;
/

BEGIN
  ST_GENERATE_REPORT(
    p_tuning_set_name => '&tuning_set_name',
    p_report_format   => 'HTML',
    p_directory       => '&report_dir',
    p_filename        => '&report_file',
    p_top_n           => &top_n
  );
END;
/

PROMPT Target workflow complete.
