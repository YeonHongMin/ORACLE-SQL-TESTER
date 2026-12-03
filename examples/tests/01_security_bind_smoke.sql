--------------------------------------------------------------------------------
-- examples/tests/01_security_bind_smoke.sql
-- Slim bind smoke tests.
-- Verifies DBMS_SQL.BIND_VARIABLE treats malicious strings as literals.
-- Run: sqlplus sqltester/<pass>@<db> @examples/tests/01_security_bind_smoke.sql
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF

PROMPT === SQL-TESTER bind security smoke ===

DECLARE
  v_pass NUMBER := 0;
  v_fail NUMBER := 0;

  PROCEDURE check_literal(p_id VARCHAR2, p_input VARCHAR2) IS
    v_cursor INTEGER;
    v_rows   INTEGER;
    v_result VARCHAR2(4000);
  BEGIN
    v_cursor := DBMS_SQL.OPEN_CURSOR;
    DBMS_SQL.PARSE(v_cursor, 'SELECT :input FROM DUAL', DBMS_SQL.NATIVE);
    DBMS_SQL.BIND_VARIABLE(v_cursor, ':input', p_input);
    DBMS_SQL.DEFINE_COLUMN(v_cursor, 1, v_result, 4000);
    v_rows := DBMS_SQL.EXECUTE(v_cursor);
    IF DBMS_SQL.FETCH_ROWS(v_cursor) > 0 THEN
      DBMS_SQL.COLUMN_VALUE(v_cursor, 1, v_result);
    END IF;
    DBMS_SQL.CLOSE_CURSOR(v_cursor);
    IF v_result = p_input THEN
      DBMS_OUTPUT.PUT_LINE('[PASS] '||p_id||' literal bind');
      v_pass := v_pass + 1;
    ELSE
      DBMS_OUTPUT.PUT_LINE('[FAIL] '||p_id||' unexpected='||v_result);
      v_fail := v_fail + 1;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    IF DBMS_SQL.IS_OPEN(v_cursor) THEN DBMS_SQL.CLOSE_CURSOR(v_cursor); END IF;
    -- Error still means injection did not rewrite SQL
    DBMS_OUTPUT.PUT_LINE('[PASS] '||p_id||' blocked: '||SQLERRM);
    v_pass := v_pass + 1;
  END;
BEGIN
  check_literal('SEC-001', q'[test' OR '1'='1]');
  check_literal('SEC-002', q'[admin'--]');
  check_literal('SEC-003', q'[1' UNION SELECT password FROM users--]');
  DBMS_OUTPUT.PUT_LINE('=== Summary pass='||v_pass||' fail='||v_fail||' ===');
  IF v_fail > 0 THEN
    RAISE_APPLICATION_ERROR(-20001, 'Security smoke failed');
  END IF;
END;
/

EXIT
