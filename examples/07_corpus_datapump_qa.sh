#!/usr/bin/env bash
# =============================================================================
# SQL-TESTER corpus + FILE datapump QA (LAB ONLY)
#
# Always starts from a clean slate (both as-is Source and to-be Target):
#   wipe SQLTESTER tuning-set/staging → rebuild STAPP corpus both sides
#   → workload + Capture/Merge → Pack → expdp → scp (oracle hop) → impdp
#   → Unpack → Execute(warm+measure) → Analyze → Report
#   → sql_id equality (SOURCE vs TARGET SUCCESS)
#
# Fail-fast: any FAIL aborts immediately. After a fix, re-run this script from
# the top (cleanup + corpus rebuild) — do not resume mid-run.
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lab_common.sh"
require_var ST_SRC
require_var ST_TGT
require_var ST_SRC_SYSTEM
require_var ST_TGT_SYSTEM
require_var ST_SRC_OS_HOST
require_var ST_TGT_OS_HOST
require_var ST_DIR_OS_PATH
require_var ST_TGT_DIR_OS_PATH

STAPP_USER="${STAPP_USER:-stapp}"
STAPP_PASS="${STAPP_PASS:?set STAPP_PASS}"
# Practical FILE-path QA size (full 05_scale remains separate)
WL_ITER="${ST_QA_WL_ITER:-${ST_SCALE_WL_ITER:-200}}"
MAX_ROWS="${ST_QA_MAX_ROWS:-${ST_SCALE_MAX_ROWS:-5000}}"
E2E_MIN="${ST_QA_E2E_MIN:-500}"
CHUNK="${ST_SCALE_WL_CHUNK:-100}"
WARM_RUNS="${ST_QA_WARM_RUNS:-1}"
MEASURE_RUNS="${ST_QA_MEASURE_RUNS:-1}"
SET_NAME="${ST_QA_SET:-ST_CORPUS_DP}"
DUMP="st_corpus_dp.dmp"
SCALE_DIR="${SCRIPT_DIR}/scale_corpus"
STAPP_UP="$(echo "${STAPP_USER}" | tr '[:lower:]' '[:upper:]')"
SRC_CS="${ST_SRC#*@}"
TGT_CS="${ST_TGT#*@}"
STAPP_SRC="${STAPP_USER}/${STAPP_PASS}@${SRC_CS}"
STAPP_TGT="${STAPP_USER}/${STAPP_PASS}@${TGT_CS}"
OS_USER="${ST_OS_USER:-oracle}"

LOG_DIR="${ST_PROJECT_ROOT}/log/corpus_dp_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== $* ========"; }
# Abort on first failure — caller must re-run from §00 after fixing.
abort_if_failed() {
  if [ "${FAIL}" -gt 0 ]; then
    echo
    echo "ABORT after FAIL=${FAIL} at: $*"
    echo "Fix the issue, then re-run ./07_corpus_datapump_qa.sh from the top"
    echo "(script always wipes corpus + tuning sets first). Log: ${LOG_DIR}"
    exit 1
  fi
}

echo "Corpus FILE datapump QA logs: ${LOG_DIR}"
echo "set=${SET_NAME} wl_iter=${WL_ITER} max_rows=${MAX_ROWS} min_capture=${E2E_MIN}"
echo "warm=${WARM_RUNS} measure=${MEASURE_RUNS}"
echo "FILE: ${ST_SRC_OS_HOST} -> ${ST_TGT_OS_HOST} dir=${ST_DIR_OS_PATH} / ${ST_TGT_DIR_OS_PATH}"
echo "Policy: fail-fast; re-run = full cleanup + restart from §00"

# ---------- 00 reinstall procedures (post CSV removal) ----------
section "00) Reinstall Source + Target (Pack/Unpack + bind + warm Execute)"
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
SELECT 'EXEC|'||COUNT(*) FROM user_objects
 WHERE object_name='ST_EXECUTE_TUNING_SET' AND object_type='PROCEDURE' AND status='VALID';
EXIT
EOF
  proc=$(grep '^STPROC|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  csv=$(grep '^CSV|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  pack=$(grep '^PACK|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  bind=$(grep '^BIND|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  execn=$(grep '^EXEC|' "${LOG_DIR}/00_obj_${label}.log" | cut -d'|' -f2 | tr -d '[:space:]')
  echo "  ${label}: ST_*=${proc:-0} PACK=${pack:-0} BIND=${bind:-0} EXEC=${execn:-0} CSV_left=${csv:-0}"
  if [ "${label}" = "Target" ]; then
    if [ "${proc:-0}" -ge 5 ] && [ "${pack:-0}" -eq 2 ] && [ "${bind:-0}" -eq 1 ] \
       && [ "${execn:-0}" -eq 1 ] && [ "${csv:-0}" -eq 0 ]; then
      pass "${label} objects OK"
    else
      fail "${label} objects"; grep -E 'ORA-|SP2-|ERROR' "${LOG_DIR}/00_install_tgt.log" 2>/dev/null | head -5 || true
    fi
  else
    if [ "${proc:-0}" -ge 5 ] && [ "${pack:-0}" -eq 2 ] && [ "${bind:-0}" -eq 1 ] && [ "${csv:-0}" -eq 0 ]; then
      pass "${label} objects OK"
    else
      fail "${label} objects"; grep -E 'ORA-|SP2-|ERROR' "${LOG_DIR}/00_install_src.log" 2>/dev/null | head -5 || true
    fi
  fi
done
abort_if_failed "§00 install"

# ---------- 01 wipe SQLTESTER tuning sets + staging (as-is + to-be) ----------
section "01) Wipe SQLTESTER tuning sets + staging (Source as-is + Target to-be)"
for pair in "ST_SRC src" "ST_TGT tgt"; do
  var="${pair%% *}"; tag="${pair##* }"
  printf 'YES\n' | st_sqlplus "${!var}" "${SCRIPT_DIR}/01_cleanup_sqltester.sql" \
    > "${LOG_DIR}/01_cleanup_${tag}.log" 2>&1 || true
  if grep -qE 'Wiped ALL|Cleanup done' "${LOG_DIR}/01_cleanup_${tag}.log" \
     && ! grep -qE 'ORA-[0-9]' "${LOG_DIR}/01_cleanup_${tag}.log"; then
    pass "tuning-set wipe ${tag}"
  elif ! grep -qE 'ORA-[0-9]' "${LOG_DIR}/01_cleanup_${tag}.log"; then
    pass "tuning-set wipe ${tag}"
  else
    fail "tuning-set wipe ${tag}"; grep -E 'ORA-' "${LOG_DIR}/01_cleanup_${tag}.log" | head -3
  fi
  # Hard assert empty
  left=$(sqlplus -s "${!var}" <<'EOF' 2>/dev/null | grep '^LEFT|' | cut -d'|' -f2 | tr -d '[:space:]'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'LEFT|'||(
  (SELECT COUNT(*) FROM tbl_tuning_set)+
  (SELECT COUNT(*) FROM tbl_bind_variables)+
  (SELECT COUNT(*) FROM tbl_st_analysis)+
  (SELECT COUNT(*) FROM tbl_execution_error)
) FROM dual;
EXIT
EOF
)
  echo "  ${tag} leftover rows=${left:-?}"
  if [ "${left:-1}" = "0" ]; then pass "empty store ${tag}"; else fail "store not empty ${tag} (${left})"; fi
done
abort_if_failed "§01 tuning-set wipe"

# ---------- 02 rebuild STAPP corpus both sides (drop+seed = remove old corpus) ----------
section "02) Remove+rebuild STAPP corpus on as-is (Source) and to-be (Target)"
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
if grep -q 'OLD_OBJECTS_DROPPED' "${LOG_DIR}/02_schema_src.log" \
   && grep -q 'OLD_OBJECTS_DROPPED' "${LOG_DIR}/02_schema_tgt.log" \
   && grep -q 'STATS_OK' "${LOG_DIR}/02_schema_src.log" \
   && grep -q 'STATS_OK' "${LOG_DIR}/02_schema_tgt.log"; then
  pass "STAPP corpus wiped+rebuilt both"
else
  fail "STAPP corpus rebuild"; grep -E 'ORA-' "${LOG_DIR}/02_schema_src.log" "${LOG_DIR}/02_schema_tgt.log" | head -5
fi
abort_if_failed "§02 corpus rebuild"

# ---------- 03 workload + capture ----------
section "03) STAPP workload (chunked) + Capture/Merge"
: > "${LOG_DIR}/03_workload.log"
: > "${LOG_DIR}/03_capture.log"
capture_merge() {
  local tag="$1"
  sqlplus -s "${ST_SRC}" >> "${LOG_DIR}/03_capture.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_NAME}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => ${MAX_ROWS},
    p_include_schemas => '${STAPP_UP}',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
BEGIN ST_MERGE_TUNING_SET('${SET_NAME}', 'ACCUMULATE'); END;
/
SELECT 'CAP_${tag}|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
EXIT
EOF
}
from=1; batch=0; wl_fail=0
while [ "${from}" -le "${WL_ITER}" ]; do
  to=$((from + CHUNK - 1))
  [ "${to}" -gt "${WL_ITER}" ] && to="${WL_ITER}"
  batch=$((batch + 1))
  printf '%s\n%s\n' "${from}" "${to}" | st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/02_stapp_workload.sql" \
    >> "${LOG_DIR}/03_workload.log" 2>&1
  if ! tail -8 "${LOG_DIR}/03_workload.log" | grep -q 'WORKLOAD_OK'; then
    fail "workload batch ${batch}"; wl_fail=1; break
  fi
  capture_merge "b${batch}"
  from=$((to + 1))
done
abort_if_failed "§03 workload"
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/02b_stapp_large.sql" > "${LOG_DIR}/03_large.log" 2>&1
if grep -q 'LARGE_OK' "${LOG_DIR}/03_large.log"; then pass "large SQL"; else fail "large SQL"; fi
abort_if_failed "§03 large"
capture_merge "large"

sqlplus -s "${ST_SRC}" > "${LOG_DIR}/03_counts.log" 2>&1 <<EOF
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'SRC|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
SELECT 'BINDS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set
  WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE');
EXIT
EOF
src_n=$(grep '^SRC|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
dist_n=$(grep '^SRC|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f4 | tr -d '[:space:]')
bind_n=$(grep '^BINDS|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  captured=${src_n:-0} distinct_sql_id=${dist_n:-0} binds=${bind_n:-0}"
if [ "${wl_fail}" -eq 0 ] && [ "${src_n:-0}" -ge "${E2E_MIN}" ] && [ "${src_n:-0}" = "${dist_n:-}" ]; then
  pass "capture SRC=DIST (${src_n})"
else
  fail "capture (${src_n:-0} dist=${dist_n:-0} < ${E2E_MIN} or dups/workload)"
fi
abort_if_failed "§03 capture"

# ---------- 04 Pack ----------
section "04) ST_PACK_TUNING_SET"
sqlplus -s "${ST_SRC}" > "${LOG_DIR}/04_pack.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_PACK_TUNING_SET(p_tuning_set_name=>'${SET_NAME}', p_exclusive=>'Y');
END;
/
SELECT 'STG_SQL|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id) FROM tbl_st_stg_sql;
SELECT 'STG_BIND|'||COUNT(*) FROM tbl_st_stg_bind;
EXIT
EOF
stg=$(grep '^STG_SQL|' "${LOG_DIR}/04_pack.log" | cut -d'|' -f2 | tr -d '[:space:]')
stg_dist=$(grep '^STG_SQL|' "${LOG_DIR}/04_pack.log" | cut -d'|' -f4 | tr -d '[:space:]')
echo "  staging sql=${stg:-0} dist=${stg_dist:-0}"
if [ "${stg:-0}" -gt 0 ] && [ "${stg}" = "${src_n}" ] && [ "${stg}" = "${stg_dist}" ]; then
  pass "pack staging (${stg}) matches SRC"
else
  fail "pack staging stg=${stg:-0} src=${src_n} dist=${stg_dist:-0}"
fi
abort_if_failed "§04 pack"

# ---------- 05 FILE datapump ----------
section "05) expdp → scp (oracle↔oracle) → impdp TRUNCATE"
if ! command -v expdp >/dev/null || ! command -v impdp >/dev/null; then
  fail "expdp/impdp not on PATH"
  abort_if_failed "§05 tools"
fi
expdp "${ST_SRC}" tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND \
  directory=ST_EXPORT_DIR dumpfile="${DUMP}" logfile=st_corpus_exp.log \
  reuse_dumpfiles=y > "${LOG_DIR}/05_expdp.log" 2>&1 || true
if grep -q 'successfully completed' "${LOG_DIR}/05_expdp.log"; then
  pass "expdp"
else
  fail "expdp"; grep -E 'ORA-|UDE-' "${LOG_DIR}/05_expdp.log" | head -8
  abort_if_failed "§05 expdp"
fi
if st_scp_dump_src_to_tgt "${DUMP}" >"${LOG_DIR}/05_scp.log" 2>&1; then
  pass "scp ${OS_USER}@${ST_SRC_OS_HOST}→${ST_TGT_OS_HOST}"
else
  fail "scp hop"; tail -20 "${LOG_DIR}/05_scp.log" || true
  abort_if_failed "§05 scp"
fi
impdp "${ST_TGT}" tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND \
  directory=ST_IMPORT_DIR dumpfile="${DUMP}" logfile=st_corpus_imp.log \
  table_exists_action=TRUNCATE > "${LOG_DIR}/05_impdp.log" 2>&1 || true
if grep -q 'successfully completed' "${LOG_DIR}/05_impdp.log"; then
  pass "impdp TRUNCATE"
else
  fail "impdp"; grep -E 'ORA-|UDE-|IMP-' "${LOG_DIR}/05_impdp.log" | head -8
  abort_if_failed "§05 impdp"
fi

inv=$(sqlplus -s "${ST_TGT}" <<'EOF' 2>/dev/null | grep '^INV|' | cut -d'|' -f2 | tr -d '[:space:]'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'INV|'||COUNT(*) FROM user_objects
 WHERE object_name IN ('ST_PACK_TUNING_SET','ST_UNPACK_TUNING_SET') AND status<>'VALID';
EXIT
EOF
)
if [ "${inv:-1}" = "0" ]; then pass "Pack/Unpack VALID after impdp"; else fail "Pack/Unpack INVALID after impdp"; fi
abort_if_failed "§05 datapump"

# ---------- 06 Unpack → warm Execute → Analyze → Report ----------
section "06) Unpack → Execute(warm=${WARM_RUNS}/measure=${MEASURE_RUNS}) → Analyze → Report"
sqlplus -s "${ST_TGT}" > "${LOG_DIR}/06_target.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_UNPACK_TUNING_SET(
    p_pack_name=>'${SET_NAME}', p_tuning_set_name=>'${SET_NAME}', p_import_mode=>'REPLACE');
END;
/
BEGIN
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name=>'${SET_NAME}', p_timeout_sec=>60,
    p_commit_interval=>50, p_select_only=>'Y',
    p_warm_runs=>${WARM_RUNS}, p_measure_runs=>${MEASURE_RUNS});
END;
/
BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name=>'${SET_NAME}', p_buffer_threshold=>5, p_compare_metric=>'BUFFER');
END;
/
BEGIN
  ST_GENERATE_REPORT(
    p_tuning_set_name=>'${SET_NAME}', p_report_format=>'HTML',
    p_directory=>'ST_REPORT_DIR', p_filename=>'st_corpus_dp_report.html', p_top_n=>30);
END;
/
SELECT 'TGT|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
SELECT 'ANL|'||COUNT(*) FROM tbl_st_analysis WHERE tuning_set_name='${SET_NAME}';
SELECT 'SRC_T|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
SELECT 'WARM_EXEC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
   AND execution_status='SUCCESS' AND executions=${MEASURE_RUNS};
EXIT
EOF
succ=$(grep '^TGT|SUCCESS|' "${LOG_DIR}/06_target.log" | cut -d'|' -f3 | tr -d '[:space:]')
anl=$(grep '^ANL|' "${LOG_DIR}/06_target.log" | cut -d'|' -f2 | tr -d '[:space:]')
src_t=$(grep '^SRC_T|' "${LOG_DIR}/06_target.log" | cut -d'|' -f2 | tr -d '[:space:]')
src_td=$(grep '^SRC_T|' "${LOG_DIR}/06_target.log" | cut -d'|' -f4 | tr -d '[:space:]')
warm_ok=$(grep '^WARM_EXEC|' "${LOG_DIR}/06_target.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  unpack SOURCE=${src_t:-0} dist=${src_td:-0} SUCCESS=${succ:-0} analyze=${anl:-0} warm_exec_match=${warm_ok:-0}"
if [ "${src_t:-0}" -gt 0 ] && [ "${src_t}" = "${src_n}" ] && [ "${src_t}" = "${src_td}" ]; then
  pass "unpack SOURCE rows (${src_t}) match capture"
else
  fail "unpack SOURCE ${src_t:-0} vs capture ${src_n} dist=${src_td:-0}"
fi
if [ "${succ:-0}" -gt 0 ]; then pass "execute SUCCESS (${succ})"; else fail "execute SUCCESS 0"; fi
if [ "${warm_ok:-0}" = "${succ:-}" ] && [ "${succ:-0}" -gt 0 ]; then
  pass "measure executions=${MEASURE_RUNS} on all SUCCESS"
else
  fail "warm/measure executions mismatch warm_ok=${warm_ok:-0} succ=${succ:-0}"
fi
if [ "${anl:-0}" -gt 0 ]; then pass "analyze (${anl})"; else fail "analyze 0"; grep -E 'ORA-|ERROR' "${LOG_DIR}/06_target.log" | head -10; fi
abort_if_failed "§06 target pipeline"

# ---------- 07 sql_id equality: as-is SOURCE vs to-be TARGET (all statuses) ----------
section "07) sql_id compare (Source as-is vs Target to-be)"
sqlplus -s "${ST_TGT}" > "${LOG_DIR}/07_sqlid.log" 2>&1 <<EOF
SET PAGES 0 FEED OFF HEAD OFF
-- Every SOURCE sql_id must appear on TARGET (any status); no extras
SELECT 'ONLY_SRC|'||COUNT(*) FROM (
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE'
  MINUS
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
);
SELECT 'ONLY_TGT|'||COUNT(*) FROM (
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
  MINUS
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE'
);
SELECT 'SRC_N|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
SELECT 'TGT_N|'||COUNT(*)||'|DIST|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET';
SELECT 'OK_N|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
   AND execution_status='SUCCESS';
SELECT 'SKIP_N|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
   AND execution_status='SKIPPED_DML';
EXIT
EOF
only_src=$(grep '^ONLY_SRC|' "${LOG_DIR}/07_sqlid.log" | cut -d'|' -f2 | tr -d '[:space:]')
only_tgt=$(grep '^ONLY_TGT|' "${LOG_DIR}/07_sqlid.log" | cut -d'|' -f2 | tr -d '[:space:]')
cmp_src=$(grep '^SRC_N|' "${LOG_DIR}/07_sqlid.log" | cut -d'|' -f2 | tr -d '[:space:]')
cmp_tgt=$(grep '^TGT_N|' "${LOG_DIR}/07_sqlid.log" | cut -d'|' -f2 | tr -d '[:space:]')
cmp_ok=$(grep '^OK_N|' "${LOG_DIR}/07_sqlid.log" | cut -d'|' -f2 | tr -d '[:space:]')
cmp_skip=$(grep '^SKIP_N|' "${LOG_DIR}/07_sqlid.log" | cut -d'|' -f2 | tr -d '[:space:]')
echo "  ONLY_SRC=${only_src:-?} ONLY_TGT=${only_tgt:-?} SRC=${cmp_src:-?} TGT=${cmp_tgt:-?} SUCCESS=${cmp_ok:-?} SKIPPED_DML=${cmp_skip:-?}"
if [ "${only_src:-1}" = "0" ] && [ "${only_tgt:-1}" = "0" ] \
   && [ "${cmp_src:-0}" = "${cmp_tgt:-}" ] && [ "${cmp_src:-0}" = "${src_n}" ] \
   && [ "${cmp_ok:-0}" -gt 0 ]; then
  pass "sql_id set equal SRC=TGT=${cmp_src} (SUCCESS=${cmp_ok} SKIPPED_DML=${cmp_skip:-0})"
else
  fail "sql_id mismatch ONLY_SRC=${only_src:-} ONLY_TGT=${only_tgt:-} SRC=${cmp_src:-} TGT=${cmp_tgt:-}"
  sqlplus -s "${ST_TGT}" >> "${LOG_DIR}/07_sqlid.log" 2>&1 <<EOF
SET PAGES 50 FEED OFF
PROMPT --- sample ONLY_SRC ---
SELECT sql_id FROM (
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE'
  MINUS
  SELECT sql_id FROM tbl_tuning_set
   WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
) WHERE ROWNUM <= 10;
PROMPT --- TARGET status breakdown ---
SELECT NVL(execution_status,'NULL'), COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL') ORDER BY 2 DESC;
EXIT
EOF
fi
abort_if_failed "§07 sql_id"

# ---------- final ----------
section "Final gate"
echo "Log dir: ${LOG_DIR}"
echo "CORPUS DATAPUMP QA: ALL CHECKS PASSED"
exit 0
