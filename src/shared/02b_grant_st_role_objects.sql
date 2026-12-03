--------------------------------------------------------------------------------
-- Grant SQL-TESTER objects to ST_* roles (run as SQLTESTER owner)
-- Prerequisite: 02_create_st_roles.sql as SYSTEM
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON SIZE UNLIMITED

PROMPT === Grant objects to ST_OPERATOR / ST_REVIEWER / ST_ADMIN ===

-- Tables (read for reviewer; full DML for operator/admin on product tables)
BEGIN
  FOR r IN (
    SELECT table_name FROM user_tables
     WHERE table_name IN (
       'TBL_TUNING_SET','TBL_BIND_VARIABLES','TBL_ST_ANALYSIS',
       'TBL_EXECUTION_ERROR','PLAN_TABLE','TBL_ST_STG_SQL','TBL_ST_STG_BIND')
  ) LOOP
    EXECUTE IMMEDIATE 'GRANT SELECT ON '||r.table_name||' TO ST_REVIEWER';
    EXECUTE IMMEDIATE 'GRANT SELECT, INSERT, UPDATE, DELETE ON '||r.table_name||
                      ' TO ST_OPERATOR';
    EXECUTE IMMEDIATE 'GRANT SELECT, INSERT, UPDATE, DELETE ON '||r.table_name||
                      ' TO ST_ADMIN';
    DBMS_OUTPUT.PUT_LINE('TABLE '||r.table_name||' → roles');
  END LOOP;
END;
/

-- Views (read for all ST_* roles — query-based result extraction)
BEGIN
  FOR r IN (
    SELECT view_name FROM user_views
     WHERE view_name LIKE 'VW_ST_%'
  ) LOOP
    EXECUTE IMMEDIATE 'GRANT SELECT ON '||r.view_name||' TO ST_REVIEWER';
    EXECUTE IMMEDIATE 'GRANT SELECT ON '||r.view_name||' TO ST_OPERATOR';
    EXECUTE IMMEDIATE 'GRANT SELECT ON '||r.view_name||' TO ST_ADMIN';
    DBMS_OUTPUT.PUT_LINE('VIEW '||r.view_name||' → roles');
  END LOOP;
END;
/

-- Sequences
BEGIN
  FOR r IN (
    SELECT sequence_name FROM user_sequences
     WHERE sequence_name LIKE 'SEQ_%'
  ) LOOP
    EXECUTE IMMEDIATE 'GRANT SELECT ON '||r.sequence_name||' TO ST_OPERATOR';
    EXECUTE IMMEDIATE 'GRANT SELECT ON '||r.sequence_name||' TO ST_ADMIN';
    DBMS_OUTPUT.PUT_LINE('SEQ '||r.sequence_name);
  END LOOP;
END;
/

-- Packages (bind helpers)
BEGIN
  FOR r IN (
    SELECT object_name FROM user_objects
     WHERE object_type = 'PACKAGE' AND object_name LIKE 'ST_%'
  ) LOOP
    EXECUTE IMMEDIATE 'GRANT EXECUTE ON '||r.object_name||' TO ST_OPERATOR';
    EXECUTE IMMEDIATE 'GRANT EXECUTE ON '||r.object_name||' TO ST_ADMIN';
    EXECUTE IMMEDIATE 'GRANT EXECUTE ON '||r.object_name||' TO ST_REVIEWER';
    DBMS_OUTPUT.PUT_LINE('PKG '||r.object_name);
  END LOOP;
END;
/

-- Procedures (execute for operator/admin; reviewer: report only if present)
BEGIN
  FOR r IN (
    SELECT object_name FROM user_procedures
     WHERE object_type = 'PROCEDURE' AND object_name LIKE 'ST_%'
  ) LOOP
    EXECUTE IMMEDIATE 'GRANT EXECUTE ON '||r.object_name||' TO ST_OPERATOR';
    EXECUTE IMMEDIATE 'GRANT EXECUTE ON '||r.object_name||' TO ST_ADMIN';
    IF r.object_name = 'ST_GENERATE_REPORT' THEN
      EXECUTE IMMEDIATE 'GRANT EXECUTE ON '||r.object_name||' TO ST_REVIEWER';
    END IF;
    DBMS_OUTPUT.PUT_LINE('PROC '||r.object_name);
  END LOOP;
END;
/

-- Directory (names are public synonyms style — grant on directory needs SYSTEM often)
PROMPT
PROMPT Directory READ/WRITE: grant as SYSTEM if needed:
PROMPT   GRANT READ, WRITE ON DIRECTORY ST_EXPORT_DIR TO ST_OPERATOR;
PROMPT   GRANT READ, WRITE ON DIRECTORY ST_IMPORT_DIR TO ST_OPERATOR;
PROMPT   GRANT READ, WRITE ON DIRECTORY ST_REPORT_DIR TO ST_OPERATOR;
PROMPT   GRANT READ ON DIRECTORY ST_REPORT_DIR TO ST_REVIEWER;

PROMPT Done. Assign: GRANT ST_OPERATOR TO <user>;
EXIT
