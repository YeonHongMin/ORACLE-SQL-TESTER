#!/usr/bin/env bash
# Full lab regression (SQL-TESTER ST_* APIs).
# Flow: cleanup → load → capture → transfer → execute → analyze → report → extras
# Customer sites: use README.md; this script is LAB ONLY.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lab_common.sh"
require_var ST_SRC
require_var ST_TGT
require_var ST_SRC_DBLINK_USING
require_var ST_SRC_DBLINK_USER
require_var ST_SRC_DBLINK_PASS

SET_MAIN="${ST_TUNING_SET:-ST_REG_001}"
SET_CLONE="ST_REG_CLONE"
SET_LARGE="ST_REG_LARGE"
SET_EXPLAIN="ST_REG_EXPLAIN"
LOG_DIR="${ST_PROJECT_ROOT}/log/full_reg_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== $* ========"; }

echo "Full regression logs: ${LOG_DIR}"
echo "Main set: ${SET_MAIN}"

# ---------- 00 prerequisites: ST_* objects VALID on both ----------
section "00) Prerequisites — ST_* VALID (no SP_*)"
check_objs() {
  local conn="$1" label="$2" log="$3"
  sqlplus -s "${conn}" <<EOF > "${log}" 2>&1
SET PAGES 0 FEED OFF HEAD OFF
SELECT object_name||'|'||status FROM user_objects
 WHERE object_type='PROCEDURE' AND object_name LIKE 'ST_%'
 ORDER BY 1;
SELECT 'PKG_ST|'||object_name||'|'||status FROM user_objects
 WHERE object_type='PACKAGE' AND object_name='ST_BIND_UTIL';
SELECT 'SP_LEFT|'||COUNT(*) FROM user_objects WHERE object_name LIKE 'SP_%';
SELECT 'TBL_ST|'||COUNT(*) FROM user_tables WHERE table_name='TBL_ST_ANALYSIS';
SELECT 'TBL_SPA_OLD|'||COUNT(*) FROM user_tables WHERE table_name='TBL_SPA_ANALYSIS';
EXIT
EOF
  local st_cnt sp_left tbl_ok tbl_old min_st="$4"
  st_cnt=$(grep -c '^ST_' "${log}" || true)
  sp_left=$(grep '^SP_LEFT|' "${log}" | cut -d'|' -f2 | tr -d '[:space:]')
  tbl_ok=$(grep '^TBL_ST|' "${log}" | cut -d'|' -f2 | tr -d '[:space:]')
  tbl_old=$(grep '^TBL_SPA_OLD|' "${log}" | cut -d'|' -f2 | tr -d '[:space:]')
  echo "  ${label}: ST_ procs=${st_cnt} (min ${min_st}) SP_left=${sp_left} tbl_st=${tbl_ok} tbl_spa_old=${tbl_old}"
  if [ "${st_cnt}" -lt "${min_st}" ]; then fail "${label} missing ST_* procedures"; else pass "${label} ST_* present (${st_cnt})"; fi
  if grep -q '^PKG_ST|ST_BIND_UTIL|VALID' "${log}"; then pass "${label} ST_BIND_UTIL VALID"; else fail "${label} missing ST_BIND_UTIL"; fi
  if [ "${sp_left}" != "0" ]; then fail "${label} still has SP_* objects"; else pass "${label} no SP_*"; fi
  if [ "${tbl_ok}" != "1" ]; then fail "${label} missing TBL_ST_ANALYSIS"; else pass "${label} TBL_ST_ANALYSIS"; fi
  if [ "${tbl_old}" != "0" ]; then fail "${label} TBL_SPA_ANALYSIS still exists"; else pass "${label} no old SPA table"; fi
  if grep -q '|INVALID' "${log}"; then fail "${label} has INVALID ST_*"; else pass "${label} all VALID"; fi
}
# Source: capture/awr/merge/export/clone + PACK + UNPACK (>=7).
# Target: execute/analyze/report/import/clone + PACK + UNPACK (>=7).
check_objs "${ST_SRC}" "Source" "${LOG_DIR}/00_src_objs.log" 7
check_objs "${ST_TGT}" "Target" "${LOG_DIR}/00_tgt_objs.log" 7

# ---------- 01 cleanup ----------
section "01) Cleanup Source + Target"
printf 'YES\n' | sqlplus -s "${ST_SRC}" @"${SCRIPT_DIR}/01_cleanup_sqltester.sql" \
  > "${LOG_DIR}/01_cleanup_src.log" 2>&1
printf 'YES\n' | sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/01_cleanup_sqltester.sql" \
  > "${LOG_DIR}/01_cleanup_tgt.log" 2>&1
if grep -q 'Wiped ALL' "${LOG_DIR}/01_cleanup_src.log"; then pass "Source wipe"; else fail "Source wipe"; fi
if grep -q 'Wiped ALL' "${LOG_DIR}/01_cleanup_tgt.log"; then pass "Target wipe"; else fail "Target wipe"; fi

# ---------- 02 load type corpus (both DBs — Target must have same tables for EXECUTE) ----------
section "02) Load type corpus (Source + Target)"
sqlplus -s "${ST_SRC}" @"${SCRIPT_DIR}/type_corpus/01_create_type_tables.sql" \
  > "${LOG_DIR}/02_type_tables_src.log" 2>&1
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/type_corpus/01_create_type_tables.sql" \
  > "${LOG_DIR}/02_type_tables_tgt.log" 2>&1
if grep -qiE 'ORA-[0-9]' "${LOG_DIR}/02_type_tables_src.log"; then
  grep -E 'ORA-[0-9]' "${LOG_DIR}/02_type_tables_src.log" | head -5
  fail "Source type tables"
else
  pass "Source type tables + seed"
fi
if grep -qiE 'ORA-[0-9]' "${LOG_DIR}/02_type_tables_tgt.log"; then
  grep -E 'ORA-[0-9]' "${LOG_DIR}/02_type_tables_tgt.log" | head -5
  fail "Target type tables"
else
  pass "Target type tables + seed"
fi

# ---------- 03 warm + capture + merge (Source) ----------
section "03) Warm + Capture MERGE/ACCUMULATE (Source)"
# Use SET_MAIN instead of hardcoded ST_TYPE_001
sqlplus -s "${ST_SRC}" <<EOF > "${LOG_DIR}/03_capture.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
DECLARE
  v_n NUMBER; v_len NUMBER; v_title NVARCHAR2(200); v_raw RAW(32); v_long VARCHAR2(4000);
BEGIN
  FOR i IN 1..15 LOOP
    SELECT COUNT(*) INTO v_n FROM st_doc_archive WHERE author LIKE 'author%';
    SELECT DBMS_LOB.GETLENGTH(body) INTO v_len FROM st_doc_archive WHERE doc_id = 1;
    SELECT title INTO v_title FROM st_doc_archive WHERE doc_code = 'D1000000';
    SELECT doc_hash INTO v_raw FROM st_doc_archive WHERE doc_id = 2;
    SELECT COUNT(*) INTO v_n FROM st_doc_archive WHERE created_at >= SYSTIMESTAMP - 7;
    SELECT COUNT(*) INTO v_n FROM st_legacy_notes WHERE ref_name = 'DOC';
    BEGIN SELECT note_text INTO v_long FROM st_legacy_notes WHERE note_id = 1; EXCEPTION WHEN OTHERS THEN NULL; END;
    SELECT COUNT(*) INTO v_n FROM st_image_store WHERE mime_type = 'image/png';
  END LOOP;
  DBMS_OUTPUT.PUT_LINE('WARM_OK');
END;
/
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_MAIN}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => 100,
    p_include_schemas => 'SQLTESTER',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_MAIN}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => 100,
    p_include_schemas => 'SQLTESTER',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
BEGIN ST_MERGE_TUNING_SET('${SET_MAIN}', 'ACCUMULATE'); END;
/
BEGIN
  ST_PACK_TUNING_SET(
    p_tuning_set_name => '${SET_MAIN}',
    p_exclusive       => 'Y');
END;
/
SELECT 'SRC_SQL|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE';
EXIT
EOF
src_sql=$(grep '^SRC_SQL|' "${LOG_DIR}/03_capture.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  Source SQL count: ${src_sql:-0}"
if [ "${src_sql:-0}" -gt 0 ]; then pass "capture+merge (${src_sql} SQLs)"; else fail "capture produced 0 SQLs"; fi
if grep -q 'WARM_OK' "${LOG_DIR}/03_capture.log"; then pass "warm"; else fail "warm"; fi

# ---------- 04 DB link + transfer + execute + analyze + report (Target) ----------
section "04) Transfer + EXECUTE + ANALYZE + REPORT (Target)"
sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/04_target.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
DECLARE
  v_cnt NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM user_db_links WHERE db_link = 'ST_SRC_LINK';
  IF v_cnt > 0 THEN EXECUTE IMMEDIATE 'DROP DATABASE LINK ST_SRC_LINK'; END IF;
  EXECUTE IMMEDIATE
    'CREATE DATABASE LINK ST_SRC_LINK CONNECT TO SQLTESTER IDENTIFIED BY "${ST_SRC_DBLINK_PASS}" USING ''${ST_SRC_DBLINK_USING}''';
  DBMS_OUTPUT.PUT_LINE('DBLINK_OK');
END;
/
DECLARE
  v_new NUMBER; v_sql NUMBER := 0; v_bind NUMBER := 0;
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_MAIN}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_MAIN}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_MAIN}';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_MAIN}';
  FOR r IN (
    SELECT tuning_set_id FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE'
  ) LOOP
    v_new := seq_tuning_set_id.NEXTVAL;
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
      buffer_gets, rows_processed, parse_calls, executions, last_active_time,
      is_executable, execution_status, error_message, created_date, modified_date)
    SELECT v_new, t.tuning_set_name, t.sql_id, t.sql_text, t.plan_hash_value,
           t.sql_exec_id, 'SOURCE', t.elapsed_time, t.cpu_time, t.disk_reads,
           t.buffer_gets, t.rows_processed, t.parse_calls, t.executions, t.last_active_time,
           t.is_executable, t.execution_status, t.error_message, t.created_date, t.modified_date
      FROM tbl_tuning_set@ST_SRC_LINK t WHERE t.tuning_set_id = r.tuning_set_id;
    v_sql := v_sql + SQL%ROWCOUNT;
    FOR b IN (
      SELECT sql_id, bind_position, bind_name, bind_datatype_code,
             bind_datatype_name, bind_value, bind_length, created_date
        FROM tbl_bind_variables@ST_SRC_LINK WHERE tuning_set_id = r.tuning_set_id
    ) LOOP
      INSERT INTO tbl_bind_variables (
        bind_var_id, tuning_set_id, sql_id, bind_position, bind_name,
        bind_datatype_code, bind_datatype_name, bind_value, bind_length, created_date)
      VALUES (
        seq_bind_var_id.NEXTVAL, v_new, b.sql_id, b.bind_position, b.bind_name,
        b.bind_datatype_code, b.bind_datatype_name, b.bind_value, b.bind_length, b.created_date);
      v_bind := v_bind + 1;
    END LOOP;
  END LOOP;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('XFER|'||v_sql||'|'||v_bind);
END;
/
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_MAIN}', p_timeout_sec=>15,
                        p_commit_interval=>20, p_select_only=>'Y');
END;
/
BEGIN
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name=>'${SET_MAIN}',
    p_buffer_threshold=>5, p_elapsed_threshold=>0);
END;
/
BEGIN
  ST_GENERATE_REPORT(p_tuning_set_name=>'${SET_MAIN}', p_report_format=>'HTML',
    p_directory=>'ST_REPORT_DIR', p_filename=>'st_reg_001_report.html', p_top_n=>20);
END;
/
BEGIN
  ST_GENERATE_REPORT(p_tuning_set_name=>'${SET_MAIN}', p_report_format=>'TEXT',
    p_directory=>'ST_REPORT_DIR', p_filename=>'st_reg_001_report.txt', p_top_n=>20);
END;
/
SELECT 'TGT_CTX|'||execution_context||'|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_MAIN}'
 GROUP BY execution_context, NVL(execution_status,'NULL');
SELECT 'ANL|'||COUNT(*) FROM tbl_st_analysis WHERE tuning_set_name='${SET_MAIN}';
SELECT 'VERDICT|'||compare_verdict||'|'||COUNT(*) FROM tbl_st_analysis
 WHERE tuning_set_name='${SET_MAIN}' GROUP BY compare_verdict;
EXIT
EOF
if grep -q 'DBLINK_OK' "${LOG_DIR}/04_target.log"; then pass "DB link"; else fail "DB link"; fi
xfer=$(grep '^XFER|' "${LOG_DIR}/04_target.log" | head -1)
echo "  ${xfer:-no xfer line}"
anl=$(grep '^ANL|' "${LOG_DIR}/04_target.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  Analysis rows: ${anl:-0}"
if [ "${anl:-0}" -gt 0 ]; then pass "analyze (${anl} rows)"; else fail "analyze 0 rows"; fi
if grep -qi 'ORA-[0-9]' "${LOG_DIR}/04_target.log" && ! grep -q 'ANL|' "${LOG_DIR}/04_target.log"; then
  fail "target pipeline ORA error"
else
  pass "execute+analyze+report completed"
fi

# ---------- 05 extras: clone, explain, large SQL, select_only N, metrics ----------
section "05a) Clone tuning set"
sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/05a_clone.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CLONE_TUNING_SET(p_source_set=>'${SET_MAIN}', p_dest_set=>'${SET_CLONE}');
END;
/
SELECT 'CLONE|'||COUNT(*) FROM tbl_tuning_set WHERE tuning_set_name='${SET_CLONE}';
EXIT
EOF
cl=$(grep '^CLONE|' "${LOG_DIR}/05a_clone.log" | cut -d'|' -f2 | tr -d '[:space:]')
if [ "${cl:-0}" -gt 0 ]; then pass "clone (${cl} rows)"; else fail "clone"; fi

section "05b) EXPLAIN mode + BUFFER metric (no false CPU improve)"
sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/05b_explain.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_CLONE}';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_CLONE}';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_CLONE}' AND execution_context='TARGET';
  COMMIT;
END;
/
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_CLONE}', p_timeout_sec=>15,
    p_commit_interval=>20, p_select_only=>'Y', p_exec_mode=>'EXPLAIN');
END;
/
BEGIN
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name=>'${SET_CLONE}',
    p_buffer_threshold=>5, p_elapsed_threshold=>0, p_compare_metric=>'BUFFER');
END;
/
SELECT 'EXPL_ST|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_CLONE}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
SELECT 'EXPL_VER|'||compare_verdict||'|'||COUNT(*) FROM tbl_st_analysis
 WHERE tuning_set_name='${SET_CLONE}' GROUP BY compare_verdict;
SELECT 'FALSE_CPU|'||COUNT(*) FROM tbl_st_analysis
 WHERE tuning_set_name='${SET_CLONE}' AND compare_verdict LIKE '%IMPROVED%';
EXIT
EOF
if grep -q 'EXPL_ST|' "${LOG_DIR}/05b_explain.log"; then pass "EXPLAIN execute"; else fail "EXPLAIN execute"; fi
fc=$(grep '^FALSE_CPU|' "${LOG_DIR}/05b_explain.log" | cut -d'|' -f2 | tr -d '[:space:]')
# PLAN_ONLY / ENV verdicts OK; IMPROVED on explain-only is a verdict-logic bug
if [ "${fc:-0}" = "0" ]; then
  pass "no false IMPROVED on EXPLAIN"
else
  grep 'EXPL_VER|' "${LOG_DIR}/05b_explain.log" || true
  fail "false IMPROVED on EXPLAIN-only rows (${fc})"
fi

section "05c) Large SQL (~1MB) store + execute"
sqlplus -s "${ST_SRC}" <<EOF > "${LOG_DIR}/05c_large_src.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
DECLARE
  v_sql CLOB;
  v_id  NUMBER;
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_LARGE}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_LARGE}';
  v_sql := 'SELECT COUNT(*) FROM dual WHERE 1=1';
  FOR i IN 1..20000 LOOP
    v_sql := v_sql || ' AND ''x' || TO_CHAR(i) || '''=''x' || TO_CHAR(i) || '''';
  END LOOP;
  v_id := seq_tuning_set_id.NEXTVAL;
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
    buffer_gets, rows_processed, parse_calls, executions, last_active_time,
    is_executable, execution_status, created_date, modified_date)
  VALUES (
    v_id, '${SET_LARGE}', 'largesql001', v_sql, 0,
    NULL, 'SOURCE', 1000, 500, 0, 10, 1, 1, 1, SYSDATE,
    'Y', NULL, SYSDATE, SYSDATE);
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('LARGE_LEN|'||DBMS_LOB.GETLENGTH(v_sql));
END;
/
EXIT
EOF
llen=$(grep '^LARGE_LEN|' "${LOG_DIR}/05c_large_src.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  Large SQL length: ${llen:-0}"
if [ "${llen:-0}" -gt 100000 ]; then pass "large CLOB stored (${llen})"; else fail "large SQL too small"; fi

sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/05c_large_tgt.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
DECLARE
  v_new NUMBER; v_len NUMBER;
BEGIN
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_LARGE}';
  FOR r IN (
    SELECT tuning_set_id FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name='${SET_LARGE}' AND execution_context='SOURCE'
  ) LOOP
    v_new := seq_tuning_set_id.NEXTVAL;
    INSERT INTO tbl_tuning_set (
      tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
      sql_exec_id, execution_context, elapsed_time, cpu_time, disk_reads,
      buffer_gets, rows_processed, parse_calls, executions, last_active_time,
      is_executable, execution_status, created_date, modified_date)
    SELECT v_new, t.tuning_set_name, t.sql_id, t.sql_text, t.plan_hash_value,
           t.sql_exec_id, 'SOURCE', t.elapsed_time, t.cpu_time, t.disk_reads,
           t.buffer_gets, t.rows_processed, t.parse_calls, t.executions, t.last_active_time,
           t.is_executable, t.execution_status, t.created_date, t.modified_date
      FROM tbl_tuning_set@ST_SRC_LINK t WHERE t.tuning_set_id = r.tuning_set_id;
  END LOOP;
  COMMIT;
  SELECT DBMS_LOB.GETLENGTH(sql_text) INTO v_len FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_LARGE}' AND ROWNUM=1;
  DBMS_OUTPUT.PUT_LINE('XFER_LEN|'||v_len);
END;
/
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_LARGE}', p_timeout_sec=>30,
    p_commit_interval=>5, p_select_only=>'Y');
END;
/
SELECT 'LSTAT|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_LARGE}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
EXIT
EOF
if grep -q 'XFER_LEN|' "${LOG_DIR}/05c_large_tgt.log"; then pass "large SQL transfer"; else fail "large SQL transfer"; fi
if grep -q 'LSTAT|SUCCESS' "${LOG_DIR}/05c_large_tgt.log" || grep -q 'LSTAT|COMPLETED' "${LOG_DIR}/05c_large_tgt.log"; then
  pass "large SQL execute SUCCESS"
else
  grep 'LSTAT|' "${LOG_DIR}/05c_large_tgt.log" || true
  fail "large SQL execute not SUCCESS"
fi

section "05d) PL/SQL block with select_only=Y (skip) vs N"
sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/05d_plsql.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
DECLARE
  v_id NUMBER;
BEGIN
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_REG_PLSQL';
  v_id := seq_tuning_set_id.NEXTVAL;
  INSERT INTO tbl_tuning_set (
    tuning_set_id, tuning_set_name, sql_id, sql_text, plan_hash_value,
    execution_context, elapsed_time, cpu_time, disk_reads, buffer_gets,
    rows_processed, parse_calls, executions, is_executable, created_date, modified_date)
  VALUES (
    v_id, 'ST_REG_PLSQL', 'plsql001',
    'BEGIN NULL; END;', 0, 'SOURCE', 100, 50, 0, 1, 0, 1, 1, 'Y', SYSDATE, SYSDATE);
  COMMIT;
END;
/
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'ST_REG_PLSQL', p_timeout_sec=>10,
    p_select_only=>'Y');
END;
/
SELECT 'SKIP|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='ST_REG_PLSQL' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
-- reset target rows and retry with N
DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_REG_PLSQL' AND execution_context='TARGET';
COMMIT;
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'ST_REG_PLSQL', p_timeout_sec=>10,
    p_select_only=>'N');
END;
/
SELECT 'RUNN|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='ST_REG_PLSQL' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
EXIT
EOF
if grep -q 'SKIP|SKIPPED_DML' "${LOG_DIR}/05d_plsql.log"; then
  pass "PL/SQL skipped with select_only=Y"
else
  grep 'SKIP|' "${LOG_DIR}/05d_plsql.log" || true
  fail "PL/SQL not SKIPPED_DML with select_only=Y"
fi
if grep -q 'RUNN|SUCCESS' "${LOG_DIR}/05d_plsql.log"; then pass "PL/SQL ran with select_only=N"; else
  grep 'RUNN|' "${LOG_DIR}/05d_plsql.log" || true
  fail "PL/SQL N-path not SUCCESS"
fi

section "05e) Security bind smoke"
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/tests/01_security_bind_smoke.sql" \
  > "${LOG_DIR}/05e_security.log" 2>&1 || true
if grep -q 'fail=0' "${LOG_DIR}/05e_security.log" && grep -q '\[PASS\]' "${LOG_DIR}/05e_security.log"; then
  pass "security smoke (fail=0)"
else
  grep -E 'FAIL|ORA-|ERROR' "${LOG_DIR}/05e_security.log" | head -10 || true
  fail "security smoke"
fi

section "05f) Bind storage (DATE/health)"
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/tests/05_bind_storage.sql" \
  > "${LOG_DIR}/05f_bind_storage.log" 2>&1 || true
if grep -q 'fail=0' "${LOG_DIR}/05f_bind_storage.log" && grep -q '\[PASS\]' "${LOG_DIR}/05f_bind_storage.log"; then
  pass "bind storage DATE/health"
else
  grep -E 'FAIL|ORA-|ERROR' "${LOG_DIR}/05f_bind_storage.log" | head -20 || true
  fail "bind storage"
fi

section "05g) Pack/unpack staging (user datapump/scp is out of band)"
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/tests/06_pack_unpack.sql" \
  > "${LOG_DIR}/05g_pack_unpack.log" 2>&1 || true
if grep -q 'fail=0' "${LOG_DIR}/05g_pack_unpack.log" && grep -q '\[PASS\]' "${LOG_DIR}/05g_pack_unpack.log"; then
  pass "pack/unpack staging"
else
  grep -E 'FAIL|ORA-|ERROR' "${LOG_DIR}/05g_pack_unpack.log" | head -20 || true
  fail "pack/unpack"
fi

# ---------- 06 final gate ----------
section "06) Final gate summary"
sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/06_gate.log" 2>&1
SET PAGES 100 LINES 200
COL set_name FORMAT A20
SELECT tuning_set_name set_name, execution_context ctx, COUNT(*) cnt
  FROM tbl_tuning_set
 WHERE tuning_set_name IN ('${SET_MAIN}','${SET_CLONE}','${SET_LARGE}','ST_REG_PLSQL')
    OR tuning_set_name LIKE 'ST_REG%'
 GROUP BY tuning_set_name, execution_context
 ORDER BY 1,2;
SELECT 'ANL_MAIN|'||COUNT(*) FROM tbl_st_analysis WHERE tuning_set_name='${SET_MAIN}';
SELECT 'PROC_ST|'||COUNT(*) FROM user_objects WHERE object_type='PROCEDURE' AND object_name LIKE 'ST_%' AND status='VALID';
SELECT 'PROC_SP|'||COUNT(*) FROM user_objects WHERE object_name LIKE 'SP_%';
EXIT
EOF
cat "${LOG_DIR}/06_gate.log"
echo
echo "======== RESULT ========"
echo "Log dir: ${LOG_DIR}"
if [ "${FAIL}" -eq 0 ]; then
  echo "ALL CHECKS PASSED"
  exit 0
else
  echo "FAILED CHECKS: ${FAIL}"
  exit 1
fi
