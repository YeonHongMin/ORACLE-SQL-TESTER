--------------------------------------------------------------------------------
-- ST_LIST_PLAN_BASELINES (optional / informational)
-- Lists SQL Plan Baselines whose signature matches sql_id in a tuning set.
-- Join via V$SQL.exact_matching_signature (no SQL_ID on older DBA_SQL_PLAN_BASELINES).
-- Does NOT create / evolve / enable / fix baselines.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON
PROMPT Creating ST_LIST_PLAN_BASELINES (read-only helper)...

CREATE OR REPLACE PROCEDURE ST_LIST_PLAN_BASELINES (
    p_tuning_set_name   IN VARCHAR2,
    p_execution_context IN VARCHAR2 DEFAULT 'SOURCE'
)
AS
    v_cnt NUMBER := 0;
BEGIN
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Plan baselines for: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('Context: ' || NVL(p_execution_context, 'SOURCE'));
    DBMS_OUTPUT.PUT_LINE('Mode: READ-ONLY (no CREATE/ENABLE/EVOLVE/FIX)');
    DBMS_OUTPUT.PUT_LINE('============================================');

    FOR r IN (
        SELECT DISTINCT
               t.sql_id,
               t.plan_hash_value AS ts_plan_hash,
               b.plan_name,
               b.enabled,
               b.accepted,
               b.fixed,
               b.origin,
               TO_CHAR(b.created, 'YYYY-MM-DD HH24:MI') AS created_at
          FROM tbl_tuning_set t
          JOIN v$sql s
            ON s.sql_id = t.sql_id
          JOIN dba_sql_plan_baselines b
            ON b.signature = s.exact_matching_signature
         WHERE t.tuning_set_name = p_tuning_set_name
           AND t.execution_context = NVL(p_execution_context, 'SOURCE')
         ORDER BY t.sql_id, b.plan_name
    ) LOOP
        v_cnt := v_cnt + 1;
        DBMS_OUTPUT.PUT_LINE(
          r.sql_id ||
          ' ts_ph=' || NVL(TO_CHAR(r.ts_plan_hash), '?') ||
          ' plan=' || r.plan_name ||
          ' en=' || r.enabled ||
          ' acc=' || r.accepted ||
          ' fix=' || r.fixed ||
          ' origin=' || r.origin ||
          ' @' || r.created_at);
    END LOOP;

    IF v_cnt = 0 THEN
        DBMS_OUTPUT.PUT_LINE('(no matching baselines — sql may be aged out of V$SQL, or none exist)');
    ELSE
        DBMS_OUTPUT.PUT_LINE('Matched baseline rows: ' || v_cnt);
    END IF;
    DBMS_OUTPUT.PUT_LINE('============================================');
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE IN (-942, -904, -1031) THEN
            DBMS_OUTPUT.PUT_LINE('Unavailable: need SELECT on DBA_SQL_PLAN_BASELINES / V$SQL');
            DBMS_OUTPUT.PUT_LINE('SQLERRM=' || SQLERRM);
        ELSE
            RAISE;
        END IF;
END ST_LIST_PLAN_BASELINES;
/

SHOW ERRORS
PROMPT ST_LIST_PLAN_BASELINES created (optional).
