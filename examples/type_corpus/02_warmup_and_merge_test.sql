--------------------------------------------------------------------------------
-- Generate Cursor Cache activity on type corpus + test MERGE ACCUMULATE
-- Source / SQLTESTER
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET TIMING ON

PROMPT === Warm type-corpus SQL into cursor cache ===
DECLARE
  v_n NUMBER;
  v_c CLOB;
  v_len NUMBER;
  v_title NVARCHAR2(200);
  v_raw RAW(32);
  v_long VARCHAR2(4000);
BEGIN
  FOR i IN 1..20 LOOP
    SELECT COUNT(*) INTO v_n FROM st_doc_archive WHERE author LIKE 'author%';
    SELECT DBMS_LOB.GETLENGTH(body) INTO v_len FROM st_doc_archive WHERE doc_id = 1;
    SELECT title INTO v_title FROM st_doc_archive WHERE doc_code = 'D1000000';
    SELECT doc_hash INTO v_raw FROM st_doc_archive WHERE doc_id = 2;
    SELECT COUNT(*) INTO v_n FROM st_doc_archive WHERE created_at >= SYSTIMESTAMP - 7;
    SELECT COUNT(*) INTO v_n FROM st_legacy_notes WHERE ref_name = 'DOC';
    -- LONG select into varchar (legacy pattern)
    BEGIN
      SELECT note_text INTO v_long FROM st_legacy_notes WHERE note_id = 1;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    SELECT COUNT(*) INTO v_n FROM st_image_store WHERE mime_type = 'image/png';
    SELECT SUM(LENGTH(author)) INTO v_n FROM st_doc_archive;
    -- deterministic DML shape so Target EXECUTE yields SKIPPED_DML coverage
    INSERT INTO st_doc_archive (doc_id, doc_code, title, author)
    VALUES (-i, 'TMP'||TO_CHAR(i), N'tmp', 'tmp');
    ROLLBACK;
  END LOOP;
  DBMS_OUTPUT.PUT_LINE('Warm complete');
END;
/

PROMPT === Capture #1 MERGE+ACCUMULATE ===
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => 'ST_TYPE_001',
    p_days            => 1,
    p_min_elapsed_ms  => 0,
    p_max_rows        => 100,
    p_include_schemas => 'SQLTESTER',
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE'
  );
END;
/

COLUMN sql_id FORMAT A13
SELECT COUNT(*) sqls, SUM(executions) execs, ROUND(SUM(elapsed_time)/1e6,4) elap_s
  FROM tbl_tuning_set
 WHERE tuning_set_name='ST_TYPE_001' AND execution_context='SOURCE';

PROMPT === Capture #2 MERGE+ACCUMULATE (same window — expect execs grow) ===
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => 'ST_TYPE_001',
    p_days            => 1,
    p_min_elapsed_ms  => 0,
    p_max_rows        => 100,
    p_include_schemas => 'SQLTESTER',
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE'
  );
END;
/

SELECT COUNT(*) sqls, SUM(executions) execs, ROUND(SUM(elapsed_time)/1e6,4) elap_s
  FROM tbl_tuning_set
 WHERE tuning_set_name='ST_TYPE_001' AND execution_context='SOURCE';

BEGIN
  ST_MERGE_TUNING_SET('ST_TYPE_001', 'ACCUMULATE');
END;
/

EXIT
