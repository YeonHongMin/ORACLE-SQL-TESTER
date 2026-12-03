--------------------------------------------------------------------------------
-- examples/tests/06_pack_unpack.sql
-- In-DB pack → unpack (user Data Pump/scp is out of band).
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER pack/unpack staging ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;
  v_id   NUMBER;
  v_n    NUMBER;
  v_b    NUMBER;
  v_txt  CLOB;
  v_val  VARCHAR2(4000);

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
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set
     WHERE tuning_set_name IN ('ST_PACK_SRC','ST_PACK_DST'));
  DELETE FROM tbl_tuning_set
   WHERE tuning_set_name IN ('ST_PACK_SRC','ST_PACK_DST');

  v_id := seq_tuning_set_id.NEXTVAL;
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, execution_context,
    elapsed_time, executions, is_executable, execution_status)
  VALUES (
    v_id, 'ST_PACK_SRC', 'bbbbbbbbbbbbb',
    TO_CLOB('SELECT 1 FROM dual WHERE x = :x'),
    'SOURCE', 100, 1, 'Y', 'SUCCESS');
  INSERT INTO tbl_bind_variables (
    bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
    bind_datatype_code, bind_datatype_name, bind_value, bind_length)
  VALUES (
    seq_bind_var_id.NEXTVAL, v_id, 'bbbbbbbbbbbbb', 1, ':X',
    1, 'VARCHAR2', 'hello', 5);
  COMMIT;

  ST_PACK_TUNING_SET('ST_PACK_SRC', 'ST_PACK_SRC', 'Y');
  SELECT COUNT(*) INTO v_n FROM tbl_st_stg_sql WHERE pack_name = 'ST_PACK_SRC';
  SELECT COUNT(*) INTO v_b FROM tbl_st_stg_bind WHERE pack_name = 'ST_PACK_SRC';
  ok('PACK-SQL', v_n = 1, TO_CHAR(v_n));
  ok('PACK-BIND', v_b = 1, TO_CHAR(v_b));

  ST_UNPACK_TUNING_SET('ST_PACK_SRC', 'ST_PACK_DST', 'REPLACE');
  SELECT sql_text, bind_capture_status INTO v_txt, v_val
    FROM tbl_tuning_set
   WHERE tuning_set_name = 'ST_PACK_DST' AND execution_context = 'SOURCE';
  ok('UNPACK-SQL', DBMS_LOB.INSTR(v_txt, ':x') > 0);
  SELECT bind_value INTO v_val FROM tbl_bind_variables b
   JOIN tbl_tuning_set t ON t.tuning_set_id = b.tuning_set_id
   WHERE t.tuning_set_name = 'ST_PACK_DST';
  ok('UNPACK-BIND', v_val = 'hello', v_val);

  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set
     WHERE tuning_set_name IN ('ST_PACK_SRC','ST_PACK_DST'));
  DELETE FROM tbl_tuning_set
   WHERE tuning_set_name IN ('ST_PACK_SRC','ST_PACK_DST');
  COMMIT;

  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'pack/unpack tests failed');
  END IF;
END;
/

EXIT
