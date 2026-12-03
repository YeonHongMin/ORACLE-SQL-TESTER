--------------------------------------------------------------------------------
-- ST_MERGE_TUNING_SET
-- Prefer Capture p_load_option/p_update_option for window merges.
-- This procedure re-applies ACCUMULATE|REPLACE across duplicate sql_id rows
-- if any slipped in, then keeps one row per sql_id.
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON
SET ECHO ON

PROMPT ============================================
PROMPT Creating ST_MERGE_TUNING_SET
PROMPT ============================================

CREATE OR REPLACE PROCEDURE ST_MERGE_TUNING_SET (
    p_tuning_set_name IN VARCHAR2 DEFAULT 'DEFAULT_SET',
    p_update_option   IN VARCHAR2 DEFAULT 'ACCUMULATE'  -- ACCUMULATE | REPLACE
)
AS
    v_upd             VARCHAR2(20) := UPPER(TRIM(NVL(p_update_option, 'ACCUMULATE')));
    v_before          NUMBER;
    v_after           NUMBER;
    v_deleted         NUMBER := 0;
    v_start_time      TIMESTAMP := SYSTIMESTAMP;
BEGIN
    IF v_upd NOT IN ('ACCUMULATE', 'REPLACE') THEN
        RAISE_APPLICATION_ERROR(-20022, 'p_update_option must be ACCUMULATE|REPLACE');
    END IF;

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Tuning Set Merge');
    DBMS_OUTPUT.PUT_LINE('Tuning Set: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('Update Option: ' || v_upd);
    DBMS_OUTPUT.PUT_LINE('============================================');

    SELECT COUNT(*) INTO v_before
      FROM tbl_tuning_set
     WHERE tuning_set_name = p_tuning_set_name
       AND execution_context = 'SOURCE';

    -- Fold duplicates into the MIN(tuning_set_id) survivor
    FOR r IN (
        SELECT sql_id, COUNT(*) cnt
          FROM tbl_tuning_set
         WHERE tuning_set_name = p_tuning_set_name
           AND execution_context = 'SOURCE'
         GROUP BY sql_id
        HAVING COUNT(*) > 1
    ) LOOP
        DECLARE
            v_keep NUMBER;
        BEGIN
            SELECT MIN(tuning_set_id) INTO v_keep
              FROM tbl_tuning_set
             WHERE tuning_set_name = p_tuning_set_name
               AND execution_context = 'SOURCE'
               AND sql_id = r.sql_id;

            IF v_upd = 'ACCUMULATE' THEN
                UPDATE tbl_tuning_set t
                   SET (elapsed_time, cpu_time, buffer_gets, disk_reads,
                        rows_processed, parse_calls, executions, modified_date) = (
                        SELECT SUM(s.elapsed_time), SUM(s.cpu_time), SUM(s.buffer_gets),
                               SUM(s.disk_reads), SUM(s.rows_processed), SUM(s.parse_calls),
                               SUM(s.executions), SYSTIMESTAMP
                          FROM tbl_tuning_set s
                         WHERE s.tuning_set_name = p_tuning_set_name
                           AND s.execution_context = 'SOURCE'
                           AND s.sql_id = r.sql_id
                    )
                 WHERE t.tuning_set_id = v_keep;
            ELSE
                UPDATE tbl_tuning_set t
                   SET (elapsed_time, cpu_time, buffer_gets, disk_reads,
                        rows_processed, parse_calls, executions,
                        plan_hash_value, last_active_time, sql_text, modified_date) = (
                        SELECT s.elapsed_time, s.cpu_time, s.buffer_gets, s.disk_reads,
                               s.rows_processed, s.parse_calls, s.executions,
                               s.plan_hash_value, s.last_active_time, s.sql_text, SYSTIMESTAMP
                          FROM tbl_tuning_set s
                         WHERE s.tuning_set_id = (
                               SELECT MAX(tuning_set_id)
                                 FROM tbl_tuning_set
                                WHERE tuning_set_name = p_tuning_set_name
                                  AND execution_context = 'SOURCE'
                                  AND sql_id = r.sql_id)
                    )
                 WHERE t.tuning_set_id = v_keep;
            END IF;

            DELETE FROM tbl_bind_variables
             WHERE tuning_set_id IN (
                   SELECT tuning_set_id FROM tbl_tuning_set
                    WHERE tuning_set_name = p_tuning_set_name
                      AND execution_context = 'SOURCE'
                      AND sql_id = r.sql_id
                      AND tuning_set_id <> v_keep);

            DELETE FROM tbl_tuning_set
             WHERE tuning_set_name = p_tuning_set_name
               AND execution_context = 'SOURCE'
               AND sql_id = r.sql_id
               AND tuning_set_id <> v_keep;

            v_deleted := v_deleted + SQL%ROWCOUNT;
        END;
    END LOOP;

    COMMIT;

    SELECT COUNT(*) INTO v_after
      FROM tbl_tuning_set
     WHERE tuning_set_name = p_tuning_set_name
       AND execution_context = 'SOURCE';

    DBMS_OUTPUT.PUT_LINE('Before: ' || v_before || ' After: ' || v_after ||
                         ' Dup rows removed: ' || v_deleted);
    DBMS_OUTPUT.PUT_LINE('Elapsed: ' ||
        ROUND(EXTRACT(SECOND FROM (SYSTIMESTAMP - v_start_time)), 2) || ' sec');
EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('ERROR: ' || SQLERRM);
        RAISE;
END ST_MERGE_TUNING_SET;
/

SHOW ERRORS
PROMPT ST_MERGE_TUNING_SET created successfully.
