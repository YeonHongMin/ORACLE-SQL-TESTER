--------------------------------------------------------------------------------
-- LAB ONLY: cleanup SQL-TESTER analysis data (keep user / TS / procedures)
-- Run as SQLTESTER on Source and/or Target
-- Customer ops: delete by tuning_set_name instead of wiping all rows.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET VERIFY OFF

ACCEPT wipe_all CHAR PROMPT 'Delete ALL SQLTESTER rows? YES / or enter tuning_set_name: '

DECLARE
  v_in   VARCHAR2(128) := TRIM('&wipe_all');
  v_all  BOOLEAN := (UPPER(v_in) = 'YES');
  v_n1   NUMBER;
  v_n2   NUMBER;
  v_n3   NUMBER;
  v_n4   NUMBER;
BEGIN
  IF v_all THEN
    DELETE FROM tbl_execution_error;
    v_n4 := SQL%ROWCOUNT;
    DELETE FROM tbl_st_analysis;
    v_n3 := SQL%ROWCOUNT;
    DELETE FROM tbl_bind_variables;
    v_n2 := SQL%ROWCOUNT;
    DELETE FROM tbl_tuning_set;
    v_n1 := SQL%ROWCOUNT;
    BEGIN
      EXECUTE IMMEDIATE 'TRUNCATE TABLE tbl_st_stg_bind';
      EXECUTE IMMEDIATE 'TRUNCATE TABLE tbl_st_stg_sql';
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    DBMS_OUTPUT.PUT_LINE('Wiped ALL: tuning='||v_n1||' bind='||v_n2||
                         ' analysis='||v_n3||' error='||v_n4);
  ELSIF v_in IS NULL OR v_in = '' THEN
    RAISE_APPLICATION_ERROR(-20010, 'Enter YES or a tuning_set_name');
  ELSE
    DELETE FROM tbl_execution_error WHERE tuning_set_name = v_in;
    v_n4 := SQL%ROWCOUNT;
    DELETE FROM tbl_st_analysis WHERE tuning_set_name = v_in;
    v_n3 := SQL%ROWCOUNT;
    DELETE FROM tbl_bind_variables
     WHERE tuning_set_id IN (
       SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name = v_in);
    v_n2 := SQL%ROWCOUNT;
    DELETE FROM tbl_tuning_set WHERE tuning_set_name = v_in;
    v_n1 := SQL%ROWCOUNT;
    DBMS_OUTPUT.PUT_LINE('Wiped set '||v_in||': tuning='||v_n1||' bind='||v_n2||
                         ' analysis='||v_n3||' error='||v_n4);
  END IF;
  COMMIT;
END;
/

PROMPT Cleanup done. Objects (user/TS/procs) kept.
SELECT table_name, num_rows FROM user_tables WHERE table_name LIKE 'TBL_%' ORDER BY 1;
EXIT
