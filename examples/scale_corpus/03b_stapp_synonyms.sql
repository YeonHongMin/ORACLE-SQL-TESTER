--------------------------------------------------------------------------------
-- LAB ONLY — SQL-TESTER scale corpus
-- 03b_stapp_synonyms.sql (run as SQLTESTER, Source AND Target)
-- Private synonyms so replayed unqualified corpus SQL resolves to STAPP objects.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED
SET VERIFY OFF

DECLARE
  v_n NUMBER := 0;
  PROCEDURE syn (p_name IN VARCHAR2, p_target IN VARCHAR2) IS
  BEGIN
    EXECUTE IMMEDIATE 'CREATE OR REPLACE SYNONYM ' || p_name ||
                      ' FOR ' || p_target;
    v_n := v_n + 1;
  END;
BEGIN
  syn('st_customers',   'stapp.st_customers');
  syn('st_products',    'stapp.st_products');
  syn('st_orders',      'stapp.st_orders');
  syn('st_order_items', 'stapp.st_order_items');

  FOR r IN (
    SELECT object_name
      FROM all_objects
     WHERE owner = 'STAPP'
       AND object_type = 'PROCEDURE'
  ) LOOP
    syn(r.object_name, 'stapp.' || r.object_name);
  END LOOP;

  DBMS_OUTPUT.PUT_LINE('SYN_OK|' || v_n);
END;
/

PROMPT SQLTESTER synonyms done.
EXIT
