--------------------------------------------------------------------------------
-- examples/tests/12_pack_roundtrip.sql
-- Pack/Unpack full roundtrip on a REAL captured set. Run as SQLTESTER on Target.
--   &1 = pack_name (must exist in Source staging TBL_ST_STG_*)
--   &2 = destination tuning set name on Target
--   &3 = COPY (pull staging via ST_SRC_LINK) | NOCOPY (staging already local,
--        e.g. arrived via user expdp/impdp)
-- Verifies: row counts, CLOB length, bind values, then EXECUTE replay.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

DEFINE P_PACK = '&1'
DEFINE P_DEST = '&2'
DEFINE P_MODE = '&3'

PROMPT === SQL-TESTER pack/unpack roundtrip: pack=&1 dest=&2 mode=&3 ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_src_sql  NUMBER;
  v_src_bind NUMBER;
  v_src_len  NUMBER;
  v_n        NUMBER;
  v_m        NUMBER;
  v_val      VARCHAR2(4000);

  PROCEDURE ok(p_id VARCHAR2, p_cond BOOLEAN, p_detail VARCHAR2 DEFAULT NULL) IS
  BEGIN
    IF p_cond THEN
      DBMS_OUTPUT.PUT_LINE('[PASS] '||p_id);
      v_pass := v_pass + 1;
    ELSE
      DBMS_OUTPUT.PUT_LINE('[FAIL] '||p_id||' '||p_detail);
      v_fail := v_fail + 1;
    END IF;
  END;
BEGIN
  SELECT COUNT(*) INTO v_src_sql FROM tbl_st_stg_sql@ST_SRC_LINK
   WHERE pack_name = '&P_PACK';
  SELECT COUNT(*) INTO v_src_bind FROM tbl_st_stg_bind@ST_SRC_LINK
   WHERE pack_name = '&P_PACK';
  SELECT NVL(MAX(LENGTH(sql_text)), 0) INTO v_src_len
    FROM tbl_st_stg_sql@ST_SRC_LINK WHERE pack_name = '&P_PACK';
  DBMS_OUTPUT.PUT_LINE('SRC_STG|sql='||v_src_sql||'|bind='||v_src_bind||'|maxlen='||v_src_len);

  IF UPPER('&P_MODE') = 'COPY' THEN
    EXECUTE IMMEDIATE 'TRUNCATE TABLE tbl_st_stg_bind';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE tbl_st_stg_sql';
    INSERT INTO tbl_st_stg_sql
      SELECT * FROM tbl_st_stg_sql@ST_SRC_LINK WHERE pack_name = '&P_PACK';
    INSERT INTO tbl_st_stg_bind
      SELECT * FROM tbl_st_stg_bind@ST_SRC_LINK WHERE pack_name = '&P_PACK';
    COMMIT;
    SELECT COUNT(*) INTO v_n FROM tbl_st_stg_sql WHERE pack_name = '&P_PACK';
    SELECT COUNT(*) INTO v_m FROM tbl_st_stg_bind WHERE pack_name = '&P_PACK';
    ok('P1-STG-SQL-COPY', v_n = v_src_sql, 'local='||v_n||' src='||v_src_sql);
    ok('P2-STG-BIND-COPY', v_m = v_src_bind, 'local='||v_m||' src='||v_src_bind);
  ELSE
    SELECT COUNT(*) INTO v_n FROM tbl_st_stg_sql WHERE pack_name = '&P_PACK';
    SELECT COUNT(*) INTO v_m FROM tbl_st_stg_bind WHERE pack_name = '&P_PACK';
    ok('P1-STG-SQL-PRESENT', v_n = v_src_sql, 'local='||v_n||' src='||v_src_sql);
    ok('P2-STG-BIND-PRESENT', v_m = v_src_bind, 'local='||v_m||' src='||v_src_bind);
  END IF;

  -- rerun hygiene: clear prior TARGET execution rows / results for the dest set
  DELETE FROM tbl_st_analysis WHERE tuning_set_name = '&P_DEST';
  DELETE FROM tbl_execution_error WHERE tuning_set_name = '&P_DEST';
  DELETE FROM tbl_tuning_set
   WHERE tuning_set_name = '&P_DEST' AND execution_context = 'TARGET';
  COMMIT;

  ST_UNPACK_TUNING_SET(p_pack_name => '&P_PACK',
                       p_tuning_set_name => '&P_DEST',
                       p_import_mode => 'REPLACE');

  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = '&P_DEST' AND execution_context = 'SOURCE';
  ok('P3-UNPACK-SQL-COUNT', v_n = v_src_sql, 'unpacked='||v_n||' src='||v_src_sql);

  SELECT COUNT(*) INTO v_n FROM tbl_bind_variables b
   JOIN tbl_tuning_set t ON t.tuning_set_id = b.tuning_set_id
   WHERE t.tuning_set_name = '&P_DEST';
  ok('P4-UNPACK-BIND-COUNT', v_n = v_src_bind, 'unpacked='||v_n||' src='||v_src_bind);

  SELECT NVL(MAX(DBMS_LOB.GETLENGTH(sql_text)), 0) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = '&P_DEST' AND execution_context = 'SOURCE';
  ok('P5-UNPACK-SQL-LEN', v_n = v_src_len, 'unpacked='||v_n||' src='||v_src_len);

  -- canonical DATE bind must survive the roundtrip (ST_BIND_E2E corpus)
  BEGIN
    SELECT b.bind_value INTO v_val
      FROM tbl_tuning_set t
      JOIN tbl_bind_variables b ON b.tuning_set_id = t.tuning_set_id
     WHERE t.tuning_set_name = '&P_DEST'
       AND b.bind_datatype_name = 'DATE' AND ROWNUM = 1;
    ok('P6-DATE-CANONICAL', v_val = '2026-08-18 00:00:00', 'got='||v_val);
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      DBMS_OUTPUT.PUT_LINE('[SKIP] P6-DATE-CANONICAL (no DATE bind in pack)');
  END;

  -- replay the unpacked set on Target
  ST_EXECUTE_TUNING_SET(p_tuning_set_name => '&P_DEST',
                        p_timeout_sec => 15, p_select_only => 'Y');
  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = '&P_DEST' AND execution_context = 'TARGET'
     AND execution_status = 'SUCCESS';
  ok('P7-REPLAY-SUCCESS', v_n = v_src_sql, 'success='||v_n||' expected='||v_src_sql);

  SELECT COUNT(*) INTO v_n FROM tbl_tuning_set
   WHERE tuning_set_name = '&P_DEST' AND execution_context = 'TARGET'
     AND execution_status = 'MISSING_BIND';
  ok('P8-NO-MISSING-BIND', v_n = 0, 'missing='||v_n);

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'pack/unpack roundtrip failed');
  END IF;
END;
/

EXIT
