--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 02b_stapp_large.sql (run as STAPP on Source, immediately before Capture)
-- Large SQL must be captured before V$SQL ages it out of the cursor cache.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
SET VERIFY OFF

DECLARE
  v_clob  CLOB;
  v_head  VARCHAR2(400);
  v_chunk VARCHAR2(32767);
  v_token VARCHAR2(100);
  v_large NUMBER := 0;
  v_cnt   NUMBER;

  FUNCTION build_large_sql (p_tag IN VARCHAR2, p_target_len IN NUMBER) RETURN CLOB IS
    v_c CLOB;
  BEGIN
    DBMS_LOB.CREATETEMPORARY(v_c, TRUE);
    v_head := 'SELECT /* stapp_large_' || p_tag || ' */ COUNT(*) FROM st_orders o WHERE 1=1';
    DBMS_LOB.WRITEAPPEND(v_c, LENGTH(v_head), v_head);
    WHILE DBMS_LOB.GETLENGTH(v_c) < p_target_len LOOP
      DBMS_LOB.WRITEAPPEND(v_c, LENGTH(v_chunk), v_chunk);
    END LOOP;
    RETURN v_c;
  END;
BEGIN
  v_chunk := '';
  FOR k IN 1..90 LOOP
    v_token := ' AND o.channel >= 0 /* pad' || k || ' */';
    v_chunk := v_chunk || v_token;
  END LOOP;

  FOR t IN 1..3 LOOP
    v_clob := build_large_sql('1k_' || t, 1100);
    EXECUTE IMMEDIATE v_clob INTO v_cnt;
    v_large := v_large + 1;
    DBMS_LOB.FREETEMPORARY(v_clob);
  END LOOP;
  FOR t IN 1..2 LOOP
    v_clob := build_large_sql('8k_' || t, 8200);
    EXECUTE IMMEDIATE v_clob INTO v_cnt;
    v_large := v_large + 1;
    DBMS_LOB.FREETEMPORARY(v_clob);
  END LOOP;
  v_clob := build_large_sql('30k_1', 30500);
  EXECUTE IMMEDIATE v_clob INTO v_cnt;
  v_large := v_large + 1;
  DBMS_LOB.FREETEMPORARY(v_clob);
  v_clob := build_large_sql('1m_1', 1050000);
  EXECUTE IMMEDIATE v_clob INTO v_cnt;
  v_large := v_large + 1;
  DBMS_LOB.FREETEMPORARY(v_clob);

  DBMS_OUTPUT.PUT_LINE('LARGE_OK|' || v_large);
END;
/

PROMPT Large SQL workload complete.
EXIT
