#!/usr/bin/env bash
# =============================================================================
# SQL-TESTER scale corpus regression (LAB ONLY).
#
# Mirrors the production topology:
#   STAPP     = application schema — owns the workload corpus (tables, procs,
#               large SQL, procedure calls)
#   SQLTESTER = tuning-set repository (DBA) user — capture/store/analyze only
# The pre-existing APP schema and SOE are NOT touched.
#
# Tiers:
#   A) E2E corpus: real workload on STAPP -> V$SQL capture -> dblink transfer
#      -> EXECUTE -> ANALYZE -> REPORT -> query-based extraction.
#   B) Synthetic scale set: deterministic N-row corpus (default 100000) with
#      exact plan-change / per-exec-buffer-up ratios, asserted count-for-count.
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
SCALE_N="${ST_SCALE_N:-100000}"
# Default 1000 × 20 shapes + 4 proc forms ≈ 24k distinct SQLs (≥20k gate).
WL_ITER="${ST_SCALE_WL_ITER:-1000}"
MAX_ROWS="${ST_SCALE_MAX_ROWS:-30000}"
E2E_MIN="${ST_SCALE_E2E_MIN:-20000}"
E2E_PROC_MIN="${ST_SCALE_E2E_PROC_MIN:-1000}"
PROC_OBJ_MIN="${ST_SCALE_PROC_OBJ_MIN:-1000}"
CHUNK="${ST_SCALE_WL_CHUNK:-100}"
SET_E2E="ST_SCALE_E2E"
SET_SYNTH="ST_SCALE_SYNTH"
SCALE_DIR="${SCRIPT_DIR}/scale_corpus"
STAPP_UP="$(echo "${STAPP_USER}" | tr '[:lower:]' '[:upper:]')"
SRC_CS="${ST_SRC#*@}"
TGT_CS="${ST_TGT#*@}"
STAPP_SRC="${STAPP_USER}/${STAPP_PASS}@${SRC_CS}"
STAPP_TGT="${STAPP_USER}/${STAPP_PASS}@${TGT_CS}"

LOG_DIR="${ST_PROJECT_ROOT}/log/scale_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== $* ========"; }

echo "Scale regression logs: ${LOG_DIR}"
echo "STAPP user: ${STAPP_USER} | E2E set: ${SET_E2E} (wl_iter=${WL_ITER} max_rows=${MAX_ROWS} min_capture=${E2E_MIN})"
echo "synth set: ${SET_SYNTH} (N=${SCALE_N})"

# ---------- 00 prerequisites ----------
section "00) Prerequisites — ST_* VALID on both DBs"
for pair in "ST_SRC Source" "ST_TGT Target"; do
  var="${pair%% *}"; label="${pair##* }"
  cnt=$(sqlplus -s "${!var}" <<'EOF' 2>/dev/null | grep '^STPROC|' | cut -d'|' -f2 | tr -d '[:space:]'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'STPROC|'||COUNT(*) FROM user_objects
 WHERE object_type='PROCEDURE' AND object_name LIKE 'ST_%' AND status='VALID';
EXIT
EOF
  )
  echo "  ${label}: ST_* VALID = ${cnt:-0}"
  if [ "${cnt:-0}" -ge 5 ]; then pass "${label} ST_* present"; else fail "${label} missing ST_*"; fi
done

# ---------- 01 STAPP user (SYSTEM, both DBs) ----------
section "01) Ensure STAPP user on Source + Target"
st_sqlplus "${ST_SRC_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/01_stapp_user_src.log" 2>&1
st_sqlplus "${ST_TGT_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/01_stapp_user_tgt.log" 2>&1
for f in src tgt; do
  if grep -q 'STAPP_' "${LOG_DIR}/01_stapp_user_${f}.log"; then
    pass "STAPP user (${f}): $(grep 'STAPP_' "${LOG_DIR}/01_stapp_user_${f}.log" | head -1)"
  else
    fail "STAPP user (${f})"; grep -E 'ORA-|SP2-' "${LOG_DIR}/01_stapp_user_${f}.log" | head -3
  fi
done

# ---------- 02 corpus schema (STAPP, both DBs) ----------
section "02) Load corpus schema (tables + user procedures)"
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/01_stapp_schema.sql" \
  > "${LOG_DIR}/02_schema_src.log" 2>&1
st_sqlplus "${STAPP_TGT}" "${SCALE_DIR}/01_stapp_schema.sql" \
  > "${LOG_DIR}/02_schema_tgt.log" 2>&1
for f in src tgt; do
  if grep -q 'STATS_OK' "${LOG_DIR}/02_schema_${f}.log" \
     && ! grep -qE 'ORA-[0-9]' "${LOG_DIR}/02_schema_${f}.log"; then
    proc_n=$(grep '^STAPP_PROC_CNT|' "${LOG_DIR}/02_schema_${f}.log" | cut -d'|' -f2 | tr -d '[:space:]')
    if [ "${proc_n:-0}" -ge "${PROC_OBJ_MIN}" ]; then
      pass "corpus schema (${f}) procs=${proc_n}"
    else
      fail "corpus schema (${f}) too few procedures (${proc_n:-0} < ${PROC_OBJ_MIN})"
    fi
  else
    fail "corpus schema (${f})"; grep -E 'ORA-' "${LOG_DIR}/02_schema_${f}.log" | head -3
  fi
done

# ---------- 03 grants + synonyms (both DBs) ----------
section "03) Grants (STAPP) + synonyms (SQLTESTER)"
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/03a_stapp_grants.sql" \
  > "${LOG_DIR}/03_grants_src.log" 2>&1
st_sqlplus "${STAPP_TGT}" "${SCALE_DIR}/03a_stapp_grants.sql" \
  > "${LOG_DIR}/03_grants_tgt.log" 2>&1
st_sqlplus "${ST_SRC}" "${SCALE_DIR}/03b_stapp_synonyms.sql" \
  > "${LOG_DIR}/03_syn_src.log" 2>&1
st_sqlplus "${ST_TGT}" "${SCALE_DIR}/03b_stapp_synonyms.sql" \
  > "${LOG_DIR}/03_syn_tgt.log" 2>&1
grant_n=$(grep '^GRANTS_OK|' "${LOG_DIR}/03_grants_src.log" | cut -d'|' -f3 | cut -d= -f2 | tr -d '[:space:]')
if [ "${grant_n:-0}" -ge "${PROC_OBJ_MIN}" ]; then
  pass "grants (src) procs=${grant_n}"
else
  fail "grants (src)"; grep -E 'ORA-|GRANTS_OK' "${LOG_DIR}/03_grants_src.log" | head -5
fi
grant_n=$(grep '^GRANTS_OK|' "${LOG_DIR}/03_grants_tgt.log" | cut -d'|' -f3 | cut -d= -f2 | tr -d '[:space:]')
if [ "${grant_n:-0}" -ge "${PROC_OBJ_MIN}" ]; then
  pass "grants (tgt) procs=${grant_n}"
else
  fail "grants (tgt)"; grep -E 'ORA-|GRANTS_OK' "${LOG_DIR}/03_grants_tgt.log" | head -5
fi
syn_cnt=$(grep '^SYN_OK|' "${LOG_DIR}/03_syn_tgt.log" | cut -d'|' -f2 | tr -d '[:space:]')
if [ "${syn_cnt:-0}" -ge $((PROC_OBJ_MIN + 4)) ]; then
  pass "synonyms (tgt) ${syn_cnt}"
else
  fail "synonyms (tgt) ${syn_cnt:-0}"
fi

# ---------- 04+05 batched workload + capture (V$SQL ages out if we run all 24k first) ----------
section "04) Batched STAPP workload + Capture (chunk=${CHUNK})"
sqlplus -s "${ST_SRC}" > "${LOG_DIR}/05_wipe.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_E2E}';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_E2E}');
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_E2E}';
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_E2E}';
  COMMIT;
END;
/
EXIT
EOF

capture_merge() {
  local tag="$1"
  sqlplus -s "${ST_SRC}" >> "${LOG_DIR}/05_capture.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_E2E}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => ${MAX_ROWS},
    p_include_schemas => '${STAPP_UP}',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
BEGIN ST_MERGE_TUNING_SET('${SET_E2E}', 'ACCUMULATE'); END;
/
SELECT 'CAP_${tag}|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE';
EXIT
EOF
}

: > "${LOG_DIR}/04_workload.log"
: > "${LOG_DIR}/05_capture.log"
from=1
batch=0
wl_fail=0
while [ "${from}" -le "${WL_ITER}" ]; do
  to=$((from + CHUNK - 1))
  if [ "${to}" -gt "${WL_ITER}" ]; then to="${WL_ITER}"; fi
  batch=$((batch + 1))
  printf '%s\n%s\n' "${from}" "${to}" | st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/02_stapp_workload.sql" \
    >> "${LOG_DIR}/04_workload.log" 2>&1
  if ! tail -5 "${LOG_DIR}/04_workload.log" | grep -q 'WORKLOAD_OK'; then
    fail "workload batch ${batch} (${from}-${to})"
    grep -E 'ORA-' "${LOG_DIR}/04_workload.log" | tail -5
    wl_fail=1
    break
  fi
  capture_merge "b${batch}"
  from=$((to + 1))
done
if [ "${wl_fail}" -eq 0 ] && grep -q 'WORKLOAD_OK' "${LOG_DIR}/04_workload.log"; then
  pass "workload batches=${batch} iter=1..${WL_ITER}"
fi

section "04b) Large SQL then immediate capture"
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/02b_stapp_large.sql" \
  > "${LOG_DIR}/04b_large.log" 2>&1
if grep -q 'LARGE_OK' "${LOG_DIR}/04b_large.log"; then
  pass "large SQL: $(grep 'LARGE_OK' "${LOG_DIR}/04b_large.log")"
else
  fail "large SQL"; grep -E 'ORA-' "${LOG_DIR}/04b_large.log" | head -3
fi
capture_merge "large"

# ---------- 04c bind corpus (NUMBER/DATE/VARCHAR2 peeked binds) ----------
section "04c) Bind corpus workload + capture"
BIND_ITER="${ST_BIND_WL_ITER:-100}"
BIND_CHUNK="${ST_BIND_WL_CHUNK:-50}"
BIND_MIN_SQL="${ST_BIND_SCALE_MIN_SQL:-200}"
BIND_MIN_ROWS="${ST_BIND_SCALE_MIN_ROWS:-300}"
: > "${LOG_DIR}/04c_bind_wl.log"
from=1
bbatch=0
b_fail=0
while [ "${from}" -le "${BIND_ITER}" ]; do
  to=$((from + BIND_CHUNK - 1))
  if [ "${to}" -gt "${BIND_ITER}" ]; then to="${BIND_ITER}"; fi
  bbatch=$((bbatch + 1))
  printf '%s\n%s\n' "${from}" "${to}" | st_sqlplus "${STAPP_SRC}" \
    "${SCALE_DIR}/02c_stapp_bind_workload.sql" >> "${LOG_DIR}/04c_bind_wl.log" 2>&1
  if ! tail -15 "${LOG_DIR}/04c_bind_wl.log" | grep -q 'BIND_WL_OK|'; then
    fail "bind workload batch ${bbatch}"; b_fail=1; break
  fi
  capture_merge "bind${bbatch}"
  from=$((to + 1))
done
if [ "${b_fail}" -eq 0 ]; then pass "bind workload batches=${bbatch} iter=1..${BIND_ITER}"; fi
sqlplus -s "${ST_SRC}" > "${LOG_DIR}/04c_bind_counts.log" 2>&1 <<EOF
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'BIND_MARK|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE'
   AND sql_text LIKE '%ST_BC_%';
SELECT 'BIND_ROWS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set
  WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE');
EXIT
EOF
bmark=$(grep '^BIND_MARK|' "${LOG_DIR}/04c_bind_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
brows=$(grep '^BIND_ROWS|' "${LOG_DIR}/04c_bind_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  bind markers=${bmark:-0} bind_rows=${brows:-0}"
if [ "${bmark:-0}" -ge "${BIND_MIN_SQL}" ]; then pass "bind marker SQLs (${bmark})"; else fail "bind markers ${bmark:-0} < ${BIND_MIN_SQL}"; fi
if [ "${brows:-0}" -ge "${BIND_MIN_ROWS}" ]; then pass "bind rows (${brows})"; else fail "bind rows ${brows:-0} < ${BIND_MIN_ROWS}"; fi

sqlplus -s "${ST_SRC}" > "${LOG_DIR}/05_counts.log" 2>&1 <<EOF
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'E2E_SRC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE';
SELECT 'E2E_DISTINCT|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE';
SELECT 'E2E_MAXLEN|'||MAX(DBMS_LOB.GETLENGTH(sql_text)) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE';
SELECT 'E2E_PROC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE'
   AND (sql_text LIKE 'BEGIN%' OR sql_text LIKE 'CALL%');
SELECT 'E2E_BINDS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set
  WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE');
EXIT
EOF
cat "${LOG_DIR}/05_counts.log" >> "${LOG_DIR}/05_capture.log"
e2e_src=$(grep '^E2E_SRC|' "${LOG_DIR}/05_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
e2e_dist=$(grep '^E2E_DISTINCT|' "${LOG_DIR}/05_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
e2e_max=$(grep '^E2E_MAXLEN|' "${LOG_DIR}/05_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
e2e_proc=$(grep '^E2E_PROC|' "${LOG_DIR}/05_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
e2e_binds=$(grep '^E2E_BINDS|' "${LOG_DIR}/05_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  captured=${e2e_src:-0} distinct_sql_id=${e2e_dist:-0} max_sql_len=${e2e_max:-0} proc_forms=${e2e_proc:-0} bind_rows=${e2e_binds:-0}"
if [ "${e2e_src:-0}" -ge "${E2E_MIN}" ]; then
  pass "capture (${e2e_src} SQLs, min ${E2E_MIN})"
else
  fail "capture too few (${e2e_src:-0} < ${E2E_MIN}) — raise ST_SCALE_WL_ITER / ST_SCALE_MAX_ROWS or check V\$SQL retention"
fi
if [ "${e2e_dist:-0}" -ge "${E2E_MIN}" ]; then
  pass "distinct sql_id (${e2e_dist})"
else
  fail "distinct sql_id too few (${e2e_dist:-0} < ${E2E_MIN})"
fi
if [ "${e2e_max:-0}" -gt 100000 ]; then pass "large SQL captured (${e2e_max} bytes)"; else fail "no >=100KB SQL captured (${e2e_max:-0})"; fi
if [ "${e2e_proc:-0}" -ge "${E2E_PROC_MIN}" ]; then
  pass "procedure-call forms captured (${e2e_proc})"
else
  fail "procedure calls too few (${e2e_proc:-0} < ${E2E_PROC_MIN})"
fi

# ---------- 06 transfer + EXECUTE + ANALYZE + REPORT (Target) ----------
section "06) Transfer + EXECUTE + ANALYZE + REPORT (Target)"
sqlplus -s "${ST_TGT}" > "${LOG_DIR}/06_target.log" 2>&1 <<EOF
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
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_E2E}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_E2E}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_E2E}';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_E2E}';
  FOR r IN (
    SELECT tuning_set_id FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name='${SET_E2E}' AND execution_context='SOURCE'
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
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_E2E}', p_timeout_sec=>30,
                        p_commit_interval=>50, p_select_only=>'Y');
END;
/
BEGIN
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name=>'${SET_E2E}',
    p_buffer_threshold=>5, p_compare_metric=>'BUFFER');
END;
/
BEGIN
  DBMS_STATS.GATHER_TABLE_STATS(USER, 'TBL_TUNING_SET');
  DBMS_STATS.GATHER_TABLE_STATS(USER, 'TBL_ST_ANALYSIS');
END;
/
BEGIN
  ST_GENERATE_REPORT(p_tuning_set_name=>'${SET_E2E}', p_report_format=>'HTML',
    p_directory=>'ST_REPORT_DIR', p_filename=>'st_scale_e2e_report.html', p_top_n=>30);
END;
/
SELECT 'E2E_TGTST|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_E2E}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
SELECT 'E2E_ANL|'||COUNT(*) FROM tbl_st_analysis WHERE tuning_set_name='${SET_E2E}';
EXIT
EOF
if grep -q 'DBLINK_OK' "${LOG_DIR}/06_target.log"; then pass "dblink"; else fail "dblink"; fi
xfer=$(grep '^XFER|' "${LOG_DIR}/06_target.log" | cut -d'|' -f2 | tr -d '[:space:]')
xfer_bind=$(grep '^XFER|' "${LOG_DIR}/06_target.log" | cut -d'|' -f3 | tr -d '[:space:]')
echo "  transferred=${xfer:-0} bind_rows=${xfer_bind:-0}"
if [ "${xfer:-0}" -gt 100 ]; then pass "transfer (${xfer})"; else fail "transfer (${xfer:-0})"; fi
if [ "${xfer_bind:-0}" = "${e2e_binds:-0}" ]; then
  pass "bind rows copied (${xfer_bind:-0}/${e2e_binds:-0})"
else
  fail "bind rows copied (${xfer_bind:-0} != source ${e2e_binds:-0})"
fi
skipped=$(grep '^E2E_TGTST|SKIPPED' "${LOG_DIR}/06_target.log" | cut -d'|' -f3 | tr -d '[:space:]')
if [ "${skipped:-0}" -gt 0 ]; then
  pass "procedure/PLSQL rows skipped under select_only=Y (${skipped})"
else
  fail "no SKIPPED_DML rows (procedure-call coverage missing)"
fi
succ=$(grep '^E2E_TGTST|SUCCESS' "${LOG_DIR}/06_target.log" | cut -d'|' -f3 | tr -d '[:space:]')
if [ "${succ:-0}" -gt 100 ]; then pass "execute SUCCESS (${succ})"; else fail "execute SUCCESS low (${succ:-0})"; fi
anl=$(grep '^E2E_ANL|' "${LOG_DIR}/06_target.log" | cut -d'|' -f2 | tr -d '[:space:]')
if [ "${anl:-0}" -gt 0 ]; then pass "analyze (${anl} rows)"; else fail "analyze 0 rows"; fi

section "06b) Sentinel trace (wl1_1 / wl7_500 / wl20_1000 / stapp_large_1m_1)"
st_sqlplus "${ST_TGT}" "${SCALE_DIR}/06_sentinel_trace.sql" "${SET_E2E}" \
  > "${LOG_DIR}/06b_sentinel.log" 2>&1 || true
grep '^CHECK|' "${LOG_DIR}/06b_sentinel.log" || true
if grep -q 'TRACE_RESULT|PASS' "${LOG_DIR}/06b_sentinel.log"; then
  pass "sentinel trace"
else
  fail "sentinel trace"; grep -E 'FAIL|ORA-' "${LOG_DIR}/06b_sentinel.log" | head -5
fi

# ---------- 07 query-based extraction on the E2E set ----------
section "07) Query-based result extraction (E2E set)"
printf '%s\n%s\n%s\n' "${SET_E2E}" 5 30 | \
  st_sqlplus "${ST_TGT}" src/target_db/04_st_result_queries.sql \
  > "${LOG_DIR}/07_extract_e2e.log" 2>&1
if grep -q '^FUNNEL|' "${LOG_DIR}/07_extract_e2e.log" && grep -q '^CONCLUSION|' "${LOG_DIR}/07_extract_e2e.log"; then
  pass "extraction funnel: $(grep '^FUNNEL|' "${LOG_DIR}/07_extract_e2e.log")"
  pass "conclusion: $(grep '^CONCLUSION|' "${LOG_DIR}/07_extract_e2e.log")"
else
  fail "extraction funnel/conclusion missing"; grep -E 'ORA-|SP2-' "${LOG_DIR}/07_extract_e2e.log" | head -3
fi

# ---------- 08 synthetic scale set ----------
section "08) Synthetic scale set (N=${SCALE_N}) + analyze + verify"
printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
  "${SET_SYNTH}" "${SCALE_N}" 10 20 5 10 5 | \
  st_sqlplus "${ST_TGT}" "${SCALE_DIR}/04_gen_scale_set.sql" \
  > "${LOG_DIR}/08_gen.log" 2>&1
gen_rows=$(grep '^GEN_SOURCE|' "${LOG_DIR}/08_gen.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  generated SOURCE rows: ${gen_rows:-0}"
if [ "${gen_rows:-0}" -eq "${SCALE_N}" ]; then pass "synthetic generation"; else
  fail "synthetic generation (${gen_rows:-0}/${SCALE_N})"
  grep -E 'ORA-' "${LOG_DIR}/08_gen.log" | head -3
fi

printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
  "${SET_SYNTH}" "${SCALE_N}" 10 20 5 10 5 | \
  st_sqlplus "${ST_TGT}" "${SCALE_DIR}/05_scale_verify.sql" \
  > "${LOG_DIR}/09_verify.log" 2>&1
grep '^CHECK|' "${LOG_DIR}/09_verify.log" || true
grep '^ANALYZE_ELAPSED_SEC|' "${LOG_DIR}/09_verify.log" || true
if grep -q 'VERIFY_RESULT|PASS' "${LOG_DIR}/09_verify.log"; then
  pass "scale verification (count-for-count)"
else
  fail "scale verification"; grep -E 'CHECK.*FAIL|ORA-' "${LOG_DIR}/09_verify.log" | head -10
fi
echo "  verdicts: $(grep -c '^VERDICT|' "${LOG_DIR}/09_verify.log" || true) distinct"

# ---------- 09 extraction on the synthetic set (top candidates sample) ----------
section "09) Query-based extraction on synthetic set"
printf '%s\n%s\n%s\n' "${SET_SYNTH}" 20 10 | \
  st_sqlplus "${ST_TGT}" src/target_db/04_st_result_queries.sql \
  > "${LOG_DIR}/10_extract_synth.log" 2>&1
if grep -q '^FUNNEL|' "${LOG_DIR}/10_extract_synth.log" && grep -q '^CONCLUSION|' "${LOG_DIR}/10_extract_synth.log"; then
  pass "synthetic funnel: $(grep '^FUNNEL|' "${LOG_DIR}/10_extract_synth.log")"
  pass "synthetic conclusion: $(grep '^CONCLUSION|' "${LOG_DIR}/10_extract_synth.log")"
else
  fail "synthetic funnel/conclusion missing"
fi

# ---------- 10 final gate ----------
section "10) Final gate summary"
echo "Log dir: ${LOG_DIR}"
if [ "${FAIL}" -eq 0 ]; then
  echo "SCALE REGRESSION: ALL CHECKS PASSED"
  exit 0
else
  echo "SCALE REGRESSION: FAILED CHECKS: ${FAIL}"
  exit 1
fi
