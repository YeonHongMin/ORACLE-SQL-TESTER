#!/usr/bin/env bash
# =============================================================================
# SQL-TESTER — Capture×2 + AWR → Merge → Target QA (LAB ONLY)
#
# Pipeline under test (README path):
#   wipe → STAPP SELECT corpus → Cursor Capture #1
#        → overlapping Cursor Capture #2 (MERGE/ACCUMULATE)
#        → AWR Capture (same set, MERGE)
#        → ST_MERGE_TUNING_SET
#        → dblink transfer (SQL + binds) → EXECUTE → ANALYZE
#   + bind unit (both DBs) + bind peek E2E
#
# Gates (strict):
#   SRC_AFTER_MERGE == DISTINCT_SQL_ID == XFER_SQL == TGT_SUCCESS == ANL
#   Bind: 05_bind_storage fail=0 both; peek E2E SUCCESS + MISSING_BIND=0
#
# Logs: ${ST_PROJECT_ROOT}/log/merge_qa_<stamp>/  only (never under examples/)
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lab_common.sh"
require_var ST_SRC
require_var ST_TGT
require_var ST_SRC_SYSTEM
require_var ST_TGT_SYSTEM
require_var ST_SRC_DBLINK_USING
require_var ST_SRC_DBLINK_PASS

STAPP_USER="${STAPP_USER:-stapp}"
STAPP_PASS="${STAPP_PASS:?set STAPP_PASS in examples/config_lab.env}"
STAPP_UP="$(echo "${STAPP_USER}" | tr '[:lower:]' '[:upper:]')"
SRC_CS="${ST_SRC#*@}"
TGT_CS="${ST_TGT#*@}"
STAPP_SRC="${STAPP_USER}/${STAPP_PASS}@${SRC_CS}"
STAPP_TGT="${STAPP_USER}/${STAPP_PASS}@${TGT_CS}"
SCALE_DIR="${SCRIPT_DIR}/scale_corpus"

SET_MAIN="${ST_MERGE_QA_SET:-ST_MERGE_QA}"
SET_BIND="ST_BIND_E2E"
# SELECT-only ranges (no BEGIN/CALL) so select_only=Y → SUCCESS == SOURCE
WL_A_FROM="${ST_MERGE_QA_A_FROM:-1}"
WL_A_TO="${ST_MERGE_QA_A_TO:-40}"
WL_B_FROM="${ST_MERGE_QA_B_FROM:-21}"   # overlap with A → intentional duplicate sql_ids
WL_B_TO="${ST_MERGE_QA_B_TO:-60}"
MAX_ROWS="${ST_MERGE_QA_MAX_ROWS:-5000}"
MIN_SRC="${ST_MERGE_QA_MIN_SRC:-50}"

LOG_DIR="${ST_PROJECT_ROOT}/log/merge_qa_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== $* ========"; }

wipe_set() {
  local conn="$1" setn="$2" tag="$3"
  sqlplus -s "${conn}" > "${LOG_DIR}/wipe_${tag}.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${setn}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${setn}';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${setn}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${setn}';
  BEGIN
    EXECUTE IMMEDIATE 'DELETE FROM tbl_st_stg_bind';
    EXECUTE IMMEDIATE 'DELETE FROM tbl_st_stg_sql';
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('WIPE_OK|${setn}');
END;
/
EXIT
EOF
  if grep -q 'WIPE_OK' "${LOG_DIR}/wipe_${tag}.log"; then
    pass "wipe ${tag} ${setn}"
  else
    fail "wipe ${tag} ${setn}"; grep -E 'ORA-' "${LOG_DIR}/wipe_${tag}.log" | head -3 || true
  fi
}

# SELECT-only STAPP shapes (no procedure calls) — distinct /* mq_ */ markers
run_select_workload() {
  local from="$1" to="$2" tag="$3"
  sqlplus -s "${STAPP_SRC}" > "${LOG_DIR}/wl_${tag}.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET ECHO OFF
DECLARE
  v_n   NUMBER;
  v_txt VARCHAR2(200);
  v_cnt NUMBER := 0;
BEGIN
  DBMS_APPLICATION_INFO.SET_MODULE('ST_MERGE_QA', '${tag}');
  FOR i IN ${from} .. ${to} LOOP
    EXECUTE IMMEDIATE
      'SELECT /* mq1_' || i || ' */ COUNT(*) FROM st_orders o ' ||
      'JOIN st_order_items d ON d.order_id = o.order_id ' ||
      'WHERE o.customer_id = ' || (MOD(i, 1000) + 1)
      INTO v_n;
    v_cnt := v_cnt + 1;
    EXECUTE IMMEDIATE
      'SELECT /* mq2_' || i || ' */ COUNT(*) FROM st_orders ' ||
      'WHERE order_status = ''' || CHR(65 + MOD(i, 5)) ||
      ''' AND order_date >= DATE ''2026-01-01'' + ' || MOD(i, 180)
      INTO v_n;
    v_cnt := v_cnt + 1;
    EXECUTE IMMEDIATE
      'SELECT /* mq3_' || i || ' */ SUM(d.qty) FROM st_order_items d ' ||
      'JOIN st_products p ON p.product_id = d.product_id ' ||
      'WHERE p.category = ''CAT_' || MOD(i, 10) || ''''
      INTO v_n;
    v_cnt := v_cnt + 1;
    EXECUTE IMMEDIATE
      'SELECT /* mq4_' || i || ' */ cust_name FROM st_customers ' ||
      'WHERE customer_id = ' || (MOD(i, 1000) + 1)
      INTO v_txt;
    v_cnt := v_cnt + 1;
    EXECUTE IMMEDIATE
      'SELECT /* mq5_' || i || ' */ COUNT(*) FROM st_customers c ' ||
      'WHERE c.region = ''' ||
      CASE MOD(i, 5) WHEN 0 THEN 'EAST' WHEN 1 THEN 'WEST'
                     WHEN 2 THEN 'NORTH' WHEN 3 THEN 'SOUTH'
                     ELSE 'CENTRAL' END ||
      ''' AND c.segment = ' || MOD(i, 8)
      INTO v_n;
    v_cnt := v_cnt + 1;
  END LOOP;
  DBMS_APPLICATION_INFO.SET_MODULE(NULL, NULL);
  DBMS_OUTPUT.PUT_LINE('WL_OK|' || v_cnt || '|from=${from}|to=${to}');
END;
/
EXIT
EOF
  if grep -q 'WL_OK|' "${LOG_DIR}/wl_${tag}.log"; then
    pass "workload ${tag}: $(grep 'WL_OK|' "${LOG_DIR}/wl_${tag}.log")"
  else
    fail "workload ${tag}"; grep -E 'ORA-' "${LOG_DIR}/wl_${tag}.log" | head -5 || true
  fi
}

capture_cursor() {
  local tag="$1"
  sqlplus -s "${ST_SRC}" > "${LOG_DIR}/cap_${tag}.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_MAIN}',
    p_days            => 1,
    p_min_elapsed_ms  => 0,
    p_max_rows        => ${MAX_ROWS},
    p_include_schemas => '${STAPP_UP}',
    p_module_like     => 'ST_MERGE_QA',
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE');
END;
/
SELECT 'SRC|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id)
  FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE';
EXIT
EOF
  local line
  line=$(grep '^SRC|' "${LOG_DIR}/cap_${tag}.log" | head -1 || true)
  echo "  capture ${tag}: ${line:-none}"
  if [ -n "${line}" ]; then pass "capture ${tag}"; else fail "capture ${tag}"; fi
}

echo "Capture×2+AWR Merge QA logs: ${LOG_DIR}"
echo "set=${SET_MAIN} wl_A=${WL_A_FROM}..${WL_A_TO} wl_B=${WL_B_FROM}..${WL_B_TO} min_src=${MIN_SRC}"

# ---------- 00 install / object gates ----------
section "00) Reinstall + object gates (CSV=0)"
st_sqlplus "${ST_SRC}" "${ST_PROJECT_ROOT}/src/source_db/01_install_source.sql" \
  > "${LOG_DIR}/00_install_src.log" 2>&1 || true
st_sqlplus "${ST_TGT}" "${ST_PROJECT_ROOT}/src/target_db/01_install_target.sql" \
  > "${LOG_DIR}/00_install_tgt.log" 2>&1 || true
for pair in "ST_SRC Source" "ST_TGT Target"; do
  var="${pair%% *}"; label="${pair##* }"
  sqlplus -s "${!var}" > "${LOG_DIR}/00_obj_${label}.log" 2>&1 <<'EOF'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'STPROC|'||COUNT(*) FROM user_objects
 WHERE object_type='PROCEDURE' AND object_name LIKE 'ST_%' AND status='VALID';
SELECT 'CSV|'||COUNT(*) FROM user_objects
 WHERE object_name IN ('ST_EXPORT_TUNING_SET','ST_IMPORT_TUNING_SET');
SELECT 'PACK|'||COUNT(*) FROM user_objects
 WHERE object_name IN ('ST_PACK_TUNING_SET','ST_UNPACK_TUNING_SET') AND status='VALID';
SELECT 'BIND|'||COUNT(*) FROM user_objects
 WHERE object_name='ST_BIND_UTIL' AND object_type='PACKAGE' AND status='VALID';
EXIT
EOF
  proc=$(grep '^STPROC|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  csv=$(grep '^CSV|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  pack=$(grep '^PACK|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  bind=$(grep '^BIND|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  echo "  ${label}: ST_*=${proc:-0} PACK=${pack:-0} BIND=${bind:-0} CSV=${csv:-0}"
  if [ "${proc:-0}" -ge 5 ] && [ "${pack:-0}" -eq 2 ] && [ "${bind:-0}" -eq 1 ] && [ "${csv:-0}" -eq 0 ]; then
    pass "${label} objects OK"
  else
    fail "${label} objects"
  fi
done

# ---------- 01 full wipe ----------
section "01) Full wipe tuning sets + staging (both DBs)"
wipe_set "${ST_SRC}" "${SET_MAIN}" "src_main"
wipe_set "${ST_TGT}" "${SET_MAIN}" "tgt_main"
wipe_set "${ST_SRC}" "${SET_BIND}" "src_bind"
wipe_set "${ST_TGT}" "${SET_BIND}" "tgt_bind"

# ---------- 02 STAPP corpus reload ----------
section "02) Reload STAPP corpus (both DBs)"
st_sqlplus "${ST_SRC_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/02_stapp_user_src.log" 2>&1
st_sqlplus "${ST_TGT_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/02_stapp_user_tgt.log" 2>&1
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/01_stapp_schema.sql" > "${LOG_DIR}/02_schema_src.log" 2>&1
st_sqlplus "${STAPP_TGT}" "${SCALE_DIR}/01_stapp_schema.sql" > "${LOG_DIR}/02_schema_tgt.log" 2>&1
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/03a_stapp_grants.sql" > "${LOG_DIR}/02_grants_src.log" 2>&1
st_sqlplus "${STAPP_TGT}" "${SCALE_DIR}/03a_stapp_grants.sql" > "${LOG_DIR}/02_grants_tgt.log" 2>&1
st_sqlplus "${ST_SRC}" "${SCALE_DIR}/03b_stapp_synonyms.sql" > "${LOG_DIR}/02_syn_src.log" 2>&1
st_sqlplus "${ST_TGT}" "${SCALE_DIR}/03b_stapp_synonyms.sql" > "${LOG_DIR}/02_syn_tgt.log" 2>&1
if grep -q 'STATS_OK' "${LOG_DIR}/02_schema_src.log" && grep -q 'STATS_OK' "${LOG_DIR}/02_schema_tgt.log" \
   && grep -q 'GRANTS_OK' "${LOG_DIR}/02_grants_src.log" && grep -q 'SYN_OK' "${LOG_DIR}/02_syn_tgt.log"; then
  pass "STAPP schema+grants+synonyms"
else
  fail "STAPP reload"; grep -E 'ORA-' "${LOG_DIR}"/02_*.log | head -8 || true
fi

# ---------- 03 workload A + Capture #1 ----------
section "03) SELECT workload A + Cursor Capture #1"
run_select_workload "${WL_A_FROM}" "${WL_A_TO}" "A"
capture_cursor "1"

# ---------- 04 overlapping workload B + Capture #2 ----------
section "04) SELECT workload B (overlap) + Cursor Capture #2"
run_select_workload "${WL_B_FROM}" "${WL_B_TO}" "B"
capture_cursor "2"
src_after_c2=$(grep '^SRC|' "${LOG_DIR}/cap_2.log" | head -1 | cut -d'|' -f2 | tr -d '[:space:]')

# ---------- 05 AWR into same set ----------
section "05) AWR Capture into ${SET_MAIN} (MERGE)"
sqlplus -s "${ST_SRC}" > "${LOG_DIR}/05_awr.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'SNAPS|'||COUNT(*) FROM dba_hist_snapshot
 WHERE begin_interval_time >= SYSDATE - 7;
BEGIN
  ST_CAPTURE_AWR_STATS(
    p_tuning_set_name => '${SET_MAIN}',
    p_begin_snap      => NULL,
    p_end_snap        => NULL,
    p_days            => 7,
    p_min_elapsed_ms  => 0,
    p_max_rows        => ${MAX_ROWS},
    p_include_schemas => '${STAPP_UP}',
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE');
END;
/
SELECT 'SRC|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id)
  FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE';
EXIT
EOF
snaps=$(grep '^SNAPS|' "${LOG_DIR}/05_awr.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  AWR snaps(7d)=${snaps:-0} line=$(grep '^SRC|' "${LOG_DIR}/05_awr.log" | head -1 || true)"
if [ "${snaps:-0}" -ge 2 ]; then
  if grep -q '^SRC|' "${LOG_DIR}/05_awr.log"; then pass "AWR capture (snaps=${snaps})"; else fail "AWR capture"; fi
else
  fail "AWR needs >=2 snapshots (have ${snaps:-0})"
fi

# ---------- 06 ST_MERGE_TUNING_SET ----------
section "06) ST_MERGE_TUNING_SET (dedupe sql_id)"
sqlplus -s "${ST_SRC}" > "${LOG_DIR}/06_merge.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_MERGE_TUNING_SET(p_tuning_set_name=>'${SET_MAIN}', p_update_option=>'ACCUMULATE');
END;
/
-- Drop any non-SELECT corpus rows so Target select_only=Y SUCCESS == SOURCE
DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
  SELECT tuning_set_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE'
     AND UPPER(TRIM(DBMS_LOB.SUBSTR(sql_text, 32, 1))) NOT LIKE 'SELECT%');
DELETE FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE'
   AND UPPER(TRIM(DBMS_LOB.SUBSTR(sql_text, 32, 1))) NOT LIKE 'SELECT%';
COMMIT;
BEGIN ST_BIND_UTIL.refresh_health('${SET_MAIN}'); END;
/
SELECT 'MERGED|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE';
SELECT 'DIST|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE';
SELECT 'DUP|'||COUNT(*) FROM (
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE'
   GROUP BY sql_id HAVING COUNT(*) > 1);
SELECT 'BINDS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set
  WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE');
EXIT
EOF
src_n=$(grep '^MERGED|' "${LOG_DIR}/06_merge.log" | cut -d'|' -f2 | tr -d '[:space:]')
dist_n=$(grep '^DIST|' "${LOG_DIR}/06_merge.log" | cut -d'|' -f2 | tr -d '[:space:]')
dup_n=$(grep '^DUP|' "${LOG_DIR}/06_merge.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  after merge: SRC=${src_n:-0} DIST=${dist_n:-0} DUP_GROUPS=${dup_n:-0}"
if [ "${src_n:-0}" -ge "${MIN_SRC}" ] && [ "${src_n}" = "${dist_n}" ] && [ "${dup_n:-1}" = "0" ]; then
  pass "merge counts SRC=DIST=${src_n} (no dups)"
else
  fail "merge counts SRC=${src_n:-0} DIST=${dist_n:-0} DUP=${dup_n:-0} (min ${MIN_SRC})"
fi

# ---------- 07 Target transfer + execute + analyze ----------
section "07) Transfer (SQL+binds) → EXECUTE → ANALYZE"
sqlplus -s "${ST_TGT}" > "${LOG_DIR}/07_target.log" 2>&1 <<EOF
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
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_MAIN}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_MAIN}';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_MAIN}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_MAIN}';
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
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_MAIN}', p_timeout_sec=>30,
                        p_commit_interval=>50, p_select_only=>'Y');
END;
/
BEGIN
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name=>'${SET_MAIN}',
    p_buffer_threshold=>5, p_compare_metric=>'BUFFER');
END;
/
SELECT 'TGT_SRC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='SOURCE';
SELECT 'TGT_SUCCESS|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='TARGET'
   AND execution_status='SUCCESS';
SELECT 'TGT_ALL|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_MAIN}' AND execution_context='TARGET';
SELECT 'TGT_ST|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_MAIN}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
SELECT 'ANL|'||COUNT(*) FROM tbl_st_analysis WHERE tuning_set_name='${SET_MAIN}';
EXIT
EOF
if grep -q 'DBLINK_OK' "${LOG_DIR}/07_target.log"; then pass "dblink"; else fail "dblink"; fi
xfer_sql=$(grep '^XFER|' "${LOG_DIR}/07_target.log" | head -1 | cut -d'|' -f2 | tr -d '[:space:]' || true)
xfer_bind=$(grep '^XFER|' "${LOG_DIR}/07_target.log" | head -1 | cut -d'|' -f3 | tr -d '[:space:]' || true)
tgt_src=$(grep '^TGT_SRC|' "${LOG_DIR}/07_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
tgt_ok=$(grep '^TGT_SUCCESS|' "${LOG_DIR}/07_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
tgt_all=$(grep '^TGT_ALL|' "${LOG_DIR}/07_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
anl=$(grep '^ANL|' "${LOG_DIR}/07_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
echo "  counts: SRC_MERGE=${src_n} XFER=${xfer_sql:-0} TGT_SRC=${tgt_src:-0} SUCCESS=${tgt_ok:-0} TGT_ALL=${tgt_all:-0} ANL=${anl:-0} binds=${xfer_bind:-0}"
if [ "${src_n}" = "${xfer_sql:-}" ] && [ "${src_n}" = "${tgt_src:-}" ] \
   && [ "${src_n}" = "${tgt_ok:-}" ] && [ "${src_n}" = "${tgt_all:-}" ] && [ "${src_n}" = "${anl:-}" ]; then
  pass "count equality SRC=XFER=TGT_SRC=SUCCESS=TGT_ALL=ANL=${src_n}"
else
  fail "count mismatch SRC=${src_n} XFER=${xfer_sql:-} TGT_SRC=${tgt_src:-} SUCCESS=${tgt_ok:-} TGT_ALL=${tgt_all:-} ANL=${anl:-}"
  grep '^TGT_ST|' "${LOG_DIR}/07_target.log" || true
fi

# ---------- 08 bind unit both DBs ----------
section "08) Bind unit (05_bind_storage) Source + Target"
sqlplus -s "${ST_SRC}" @"${SCRIPT_DIR}/tests/05_bind_storage.sql" \
  > "${LOG_DIR}/08_bind_src.log" 2>&1 || true
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/tests/05_bind_storage.sql" \
  > "${LOG_DIR}/08_bind_tgt.log" 2>&1 || true
for side in src tgt; do
  if grep -q 'pass=11 fail=0' "${LOG_DIR}/08_bind_${side}.log"; then
    pass "bind unit ${side} 11/11"
  else
    fail "bind unit ${side}"; grep -E '\[FAIL\]|fail=' "${LOG_DIR}/08_bind_${side}.log" | head -5 || true
  fi
done

# ---------- 09 bind peek E2E ----------
section "09) Bind peek E2E (07a → capture → transfer → execute)"
st_sqlplus "${STAPP_SRC}" "${SCRIPT_DIR}/tests/07a_stapp_bound_sql.sql" \
  > "${LOG_DIR}/09_07a.log" 2>&1
if grep -q 'BIND_E2E_RUN' "${LOG_DIR}/09_07a.log"; then pass "07a peek"; else fail "07a peek"; fi

sqlplus -s "${ST_SRC}" > "${LOG_DIR}/09_cap.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}';
  COMMIT;
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_BIND}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => 50,
    p_include_schemas => '${STAPP_UP}',
    p_module_like => '${SET_BIND}',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
  ST_BIND_UTIL.refresh_health('${SET_BIND}');
END;
/
SELECT 'BIND_SRC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_BIND}' AND execution_context='SOURCE';
SELECT 'BIND_ROWS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}');
SELECT 'HEALTH|'||NVL(bind_capture_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}' AND execution_context='SOURCE'
 GROUP BY bind_capture_status;
EXIT
EOF
bind_src=$(grep '^BIND_SRC|' "${LOG_DIR}/09_cap.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
bind_rows=$(grep '^BIND_ROWS|' "${LOG_DIR}/09_cap.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
echo "  bind capture SQL=${bind_src:-0} rows=${bind_rows:-0}"
if [ "${bind_src:-0}" -ge 1 ] && [ "${bind_rows:-0}" -ge 1 ]; then
  pass "bind capture (${bind_src} SQL, ${bind_rows} binds)"
else
  fail "bind capture empty"
fi

sqlplus -s "${ST_TGT}" > "${LOG_DIR}/09_tgt.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
DECLARE
  v_cnt NUMBER; v_new NUMBER; v_sql NUMBER := 0; v_bind NUMBER := 0;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM user_db_links WHERE db_link = 'ST_SRC_LINK';
  IF v_cnt = 0 THEN
    EXECUTE IMMEDIATE
      'CREATE DATABASE LINK ST_SRC_LINK CONNECT TO SQLTESTER IDENTIFIED BY "${ST_SRC_DBLINK_PASS}" USING ''${ST_SRC_DBLINK_USING}''';
  END IF;
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_BIND}';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}';
  FOR r IN (
    SELECT tuning_set_id FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name='${SET_BIND}' AND execution_context='SOURCE'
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
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_BIND}', p_timeout_sec=>30, p_select_only=>'Y');
END;
/
SELECT 'TGT_ST|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
SELECT 'MISS|'||COUNT(*) FROM tbl_execution_error
 WHERE tuning_set_name='${SET_BIND}' AND error_code='MISSING_BIND';
EXIT
EOF
bind_ok=$(grep '^TGT_ST|SUCCESS|' "${LOG_DIR}/09_tgt.log" | cut -d'|' -f3 | tr -d '[:space:]')
miss=$(grep '^MISS|' "${LOG_DIR}/09_tgt.log" | cut -d'|' -f2 | tr -d '[:space:]')
xfer_b=$(grep '^XFER|' "${LOG_DIR}/09_tgt.log" | head -1 || true)
echo "  ${xfer_b:-no xfer} SUCCESS=${bind_ok:-0} MISSING_BIND=${miss:-0}"
if [ "${bind_ok:-0}" -ge 1 ] && [ "${miss:-1}" = "0" ] \
   && [ "${bind_ok}" = "$(echo "${xfer_b:-X|0|0}" | cut -d'|' -f2 | tr -d '[:space:]')" ]; then
  pass "bind E2E SUCCESS=${bind_ok} MISSING_BIND=0"
else
  fail "bind E2E SUCCESS=${bind_ok:-0} MISSING_BIND=${miss:-}"
fi

# ---------- final ----------
section "Final gate"
echo "Log dir: ${LOG_DIR}"
if [ "${FAIL}" -eq 0 ]; then
  echo "CAPTURE MERGE QA: ALL CHECKS PASSED"
  exit 0
else
  echo "CAPTURE MERGE QA: FAILED CHECKS: ${FAIL}"
  exit 1
fi
