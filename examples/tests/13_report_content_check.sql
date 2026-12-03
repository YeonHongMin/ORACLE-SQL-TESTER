--------------------------------------------------------------------------------
-- examples/tests/13_report_content_check.sql
-- Read back a generated report via UTL_FILE and assert content markers.
-- Run as SQLTESTER on Target AFTER ST_GENERATE_REPORT.
--   &1 = directory object (e.g. ST_REPORT_DIR)
--   &2 = filename        (e.g. qa_report.html)
--   &3 = tuning set name that must appear in the report
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

DEFINE P_DIR  = '&1'
DEFINE P_FILE = '&2'
DEFINE P_SET  = '&3'

PROMPT === SQL-TESTER report content check: &1/&2 (set &3) ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_fh   UTL_FILE.FILE_TYPE;
  v_buf  VARCHAR2(32767);
  v_all  VARCHAR2(32767) := '';
  v_open BOOLEAN := FALSE;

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
  BEGIN
    v_fh := UTL_FILE.FOPEN('&P_DIR', '&P_FILE', 'R', 32767);
    v_open := TRUE;
    LOOP
      BEGIN
        UTL_FILE.GET_LINE(v_fh, v_buf);
        IF NVL(LENGTH(v_all), 0) < 30000 THEN
          v_all := v_all || v_buf || CHR(10);
        END IF;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN EXIT;
      END;
    END LOOP;
    UTL_FILE.FCLOSE(v_fh);
  EXCEPTION
    WHEN OTHERS THEN
      IF v_open THEN UTL_FILE.FCLOSE(v_fh); END IF;
      ok('R1-FILE-EXISTS', FALSE, SQLERRM);
      RAISE_APPLICATION_ERROR(-20001, 'report content check failed');
  END;

  ok('R1-FILE-EXISTS', TRUE);
  ok('R2-PRODUCT-NAME', INSTR(v_all, 'SQL-TESTER') > 0);
  ok('R3-SET-NAME', INSTR(UPPER(v_all), UPPER('&P_SET')) > 0);
  ok('R4-DECISION', INSTR(v_all, 'Decision:') > 0);
  ok('R5-VERDICT-LEGEND',
     INSTR(v_all, 'LIO_REGRESS') > 0 OR INSTR(v_all, 'badge') > 0);
  DBMS_OUTPUT.PUT_LINE('REPORT_LEN|'||LENGTH(v_all));

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'report content check failed');
  END IF;
END;
/

EXIT
