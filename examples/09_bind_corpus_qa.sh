#!/usr/bin/env bash
# =============================================================================
# SQL-TESTER — Bind corpus QA (LAB ONLY)
#
# Grows bind coverage beyond the 3-SQL peek smoke (07a):
#   wipe → STAPP ready → chunked bind workload (02c) → Capture/Merge
#        → dblink transfer (SQL+binds) → EXECUTE → assert MISSING_BIND=0
#
# Gates:
#   BIND_SQL >= MIN, BIND_ROWS >= MIN, COMPLETE-heavy health
#   XFER_SQL == SRC, SUCCESS == SRC (SELECT-only bind corpus)
#   MISSING_BIND == 0
#
# Logs: ${ST_PROJECT_ROOT}/log/bind_corpus_<stamp>/  only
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
STAPP_PASS="${STAPP_PASS:?set STAPP_PASS}"
STAPP_UP="$(echo "${STAPP_USER}" | tr '[:lower:]' '[:upper:]')"
SRC_CS="${ST_SRC#*@}"
TGT_CS="${ST_TGT#*@}"
STAPP_SRC="${STAPP_USER}/${STAPP_PASS}@${SRC_CS}"
STAPP_TGT="${STAPP_USER}/${STAPP_PASS}@${TGT_CS}"
SCALE_DIR="${SCRIPT_DIR}/scale_corpus"

SET_NAME="${ST_BIND_CORPUS_SET:-ST_BIND_CORPUS}"
WL_ITER="${ST_BIND_WL_ITER:-200}"          # ×5 shapes ≈ 1000 SQLs
CHUNK="${ST_BIND_WL_CHUNK:-50}"
MAX_ROWS="${ST_BIND_MAX_ROWS:-5000}"
MIN_SQL="${ST_BIND_MIN_SQL:-500}"
MIN_BINDS="${ST_BIND_MIN_ROWS:-800}"
MIN_COMPLETE="${ST_BIND_MIN_COMPLETE:-400}"

LOG_DIR="${ST_PROJECT_ROOT}/log/bind_corpus_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== $* ========"; }

echo "Bind corpus QA logs: ${LOG_DIR}"
echo "set=${SET_NAME} wl_iter=${WL_ITER} chunk=${CHUNK} min_sql=${MIN_SQL} min_binds=${MIN_BINDS}"

# ---------- 00 objects ----------
section "00) Object gates"
for pair in "ST_SRC Source" "ST_TGT Target"; do
  var="${pair%% *}"; label="${pair##* }"
  cnt=$(sqlplus -s "${!var}" <<'EOF' 2>/dev/null | grep '^STPROC|' | cut -d'|' -f2 | tr -d '[:space:]' || true
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'STPROC|'||COUNT(*) FROM user_objects
 WHERE object_type='PROCEDURE' AND object_name LIKE 'ST_%' AND status='VALID';
EXIT
EOF
)
  bind=$(sqlplus -s "${!var}" <<'EOF' 2>/dev/null | grep '^BIND|' | cut -d'|' -f2 | tr -d '[:space:]' || true
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'BIND|'||COUNT(*) FROM user_objects
 WHERE object_name='ST_BIND_UTIL' AND object_type='PACKAGE' AND status='VALID';
EXIT
EOF
)
  if [ "${cnt:-0}" -ge 5 ] && [ "${bind:-0}" -eq 1 ]; then
    pass "${label} ST_*=${cnt} BIND_UTIL=1"
  else
    fail "${label} objects ST_*=${cnt:-0} BIND=${bind:-0}"
  fi
done

# ---------- 01 wipe ----------
section "01) Wipe ${SET_NAME} both DBs"
for pair in "ST_SRC src" "ST_TGT tgt"; do
  var="${pair%% *}"; tag="${pair##* }"
  sqlplus -s "${!var}" > "${LOG_DIR}/01_wipe_${tag}.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_NAME}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_NAME}';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}';
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('WIPE_OK');
END;
/
EXIT
EOF
  if grep -q 'WIPE_OK' "${LOG_DIR}/01_wipe_${tag}.log"; then pass "wipe ${tag}"; else fail "wipe ${tag}"; fi
done

# ---------- 02 STAPP ready ----------
section "02) STAPP schema (ensure tables)"
st_sqlplus "${ST_SRC_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/02_user_src.log" 2>&1
st_sqlplus "${ST_TGT_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/02_user_tgt.log" 2>&1
# Only rebuild schema if missing core table (faster re-runs)
need_schema=$(sqlplus -s "${STAPP_SRC}" <<'EOF' 2>/dev/null | grep '^NEED|' | cut -d'|' -f2 | tr -d '[:space:]' || true
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'NEED|'||CASE WHEN COUNT(*)=0 THEN 1 ELSE 0 END FROM user_tables WHERE table_name='ST_ORDERS';
EXIT
EOF
)
if [ "${need_schema:-1}" = "1" ]; then
  st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/01_stapp_schema.sql" > "${LOG_DIR}/02_schema_src.log" 2>&1
  st_sqlplus "${STAPP_TGT}" "${SCALE_DIR}/01_stapp_schema.sql" > "${LOG_DIR}/02_schema_tgt.log" 2>&1
  st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/03a_stapp_grants.sql" > "${LOG_DIR}/02_grants_src.log" 2>&1
  st_sqlplus "${STAPP_TGT}" "${SCALE_DIR}/03a_stapp_grants.sql" > "${LOG_DIR}/02_grants_tgt.log" 2>&1
  st_sqlplus "${ST_SRC}" "${SCALE_DIR}/03b_stapp_synonyms.sql" > "${LOG_DIR}/02_syn_src.log" 2>&1
  st_sqlplus "${ST_TGT}" "${SCALE_DIR}/03b_stapp_synonyms.sql" > "${LOG_DIR}/02_syn_tgt.log" 2>&1
fi
ord=$(sqlplus -s "${STAPP_SRC}" <<'EOF' 2>/dev/null | grep '^ORD|' | cut -d'|' -f2 | tr -d '[:space:]' || true
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'ORD|'||COUNT(*) FROM user_tables WHERE table_name='ST_ORDERS';
EXIT
EOF
)
if [ "${ord:-0}" -eq 1 ]; then pass "STAPP tables present"; else fail "STAPP ST_ORDERS missing"; fi

# ---------- 03 chunked bind workload + capture ----------
section "03) Bind workload (02c) + Capture (chunk=${CHUNK})"
capture_chunk() {
  local tag="$1"
  sqlplus -s "${ST_SRC}" >> "${LOG_DIR}/03_capture.log" 2>&1 <<EOF
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_NAME}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => ${MAX_ROWS},
    p_include_schemas => '${STAPP_UP}',
    p_module_like => 'ST_BIND_CORPUS',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
BEGIN ST_MERGE_TUNING_SET('${SET_NAME}', 'ACCUMULATE'); END;
/
BEGIN ST_BIND_UTIL.refresh_health('${SET_NAME}'); END;
/
SELECT 'CAP_${tag}|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
EXIT
EOF
}

: > "${LOG_DIR}/03_workload.log"
: > "${LOG_DIR}/03_capture.log"
from=1
batch=0
wl_fail=0
while [ "${from}" -le "${WL_ITER}" ]; do
  to=$((from + CHUNK - 1))
  if [ "${to}" -gt "${WL_ITER}" ]; then to="${WL_ITER}"; fi
  batch=$((batch + 1))
  printf '%s\n%s\n' "${from}" "${to}" | st_sqlplus "${STAPP_SRC}" \
    "${SCALE_DIR}/02c_stapp_bind_workload.sql" >> "${LOG_DIR}/03_workload.log" 2>&1
  if ! grep -q 'BIND_WL_OK|' "${LOG_DIR}/03_workload.log"; then
    # last lines may have older OK; check tail
    if ! tail -20 "${LOG_DIR}/03_workload.log" | grep -q 'BIND_WL_OK|'; then
      fail "bind workload batch ${batch} (${from}-${to})"
      grep -E 'ORA-' "${LOG_DIR}/03_workload.log" | tail -5 || true
      wl_fail=1
      break
    fi
  fi
  capture_chunk "b${batch}"
  from=$((to + 1))
done
if [ "${wl_fail}" -eq 0 ]; then pass "bind workload batches=${batch} iter=1..${WL_ITER}"; fi

sqlplus -s "${ST_SRC}" > "${LOG_DIR}/03_counts.log" 2>&1 <<EOF
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'SRC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
SELECT 'DIST|'||COUNT(DISTINCT sql_id) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
SELECT 'BINDS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set
  WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE');
SELECT 'HEALTH|'||NVL(bind_capture_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE'
 GROUP BY bind_capture_status;
SELECT 'MARKER|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE'
   AND sql_text LIKE '%ST_BC_%';
EXIT
EOF
src_n=$(grep '^SRC|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
dist_n=$(grep '^DIST|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
bind_n=$(grep '^BINDS|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
comp_n=$(grep '^HEALTH|COMPLETE|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f3 | tr -d '[:space:]' || true)
marker_n=$(grep '^MARKER|' "${LOG_DIR}/03_counts.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
echo "  SRC=${src_n:-0} DIST=${dist_n:-0} BINDS=${bind_n:-0} COMPLETE=${comp_n:-0} MARKER=${marker_n:-0}"
grep '^HEALTH|' "${LOG_DIR}/03_counts.log" || true
if [ "${src_n:-0}" -ge "${MIN_SQL}" ] && [ "${src_n}" = "${dist_n}" ]; then
  pass "bind SQL corpus SRC=DIST=${src_n} (>=${MIN_SQL})"
else
  fail "bind SQL SRC=${src_n:-0} DIST=${dist_n:-0} (min ${MIN_SQL})"
fi
if [ "${bind_n:-0}" -ge "${MIN_BINDS}" ]; then
  pass "bind rows=${bind_n} (>=${MIN_BINDS})"
else
  fail "bind rows=${bind_n:-0} < ${MIN_BINDS}"
fi
if [ "${comp_n:-0}" -ge "${MIN_COMPLETE}" ]; then
  pass "COMPLETE health=${comp_n} (>=${MIN_COMPLETE})"
else
  fail "COMPLETE health=${comp_n:-0} < ${MIN_COMPLETE}"
fi
if [ "${marker_n:-0}" -ge "${MIN_SQL}" ]; then
  pass "ST_BC_ markers=${marker_n}"
else
  fail "ST_BC_ markers=${marker_n:-0}"
fi

# ---------- 04 transfer + execute ----------
section "04) Transfer binds → EXECUTE (select_only=Y)"
sqlplus -s "${ST_TGT}" > "${LOG_DIR}/04_target.log" 2>&1 <<EOF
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
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_NAME}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_NAME}';
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}';
  FOR r IN (
    SELECT tuning_set_id FROM tbl_tuning_set@ST_SRC_LINK
     WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE'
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
  ST_BIND_UTIL.refresh_health('${SET_NAME}');
  DBMS_OUTPUT.PUT_LINE('XFER|'||v_sql||'|'||v_bind);
END;
/
BEGIN
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_NAME}', p_timeout_sec=>60,
                        p_commit_interval=>50, p_select_only=>'Y');
END;
/
SELECT 'TGT_SRC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='SOURCE';
SELECT 'TGT_SUCCESS|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
   AND execution_status='SUCCESS';
SELECT 'TGT_ST|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
SELECT 'MISS|'||COUNT(*) FROM tbl_execution_error
 WHERE tuning_set_name='${SET_NAME}' AND error_code='MISSING_BIND';
SELECT 'ERR|'||NVL(error_code,'NULL')||'|'||COUNT(*)
  FROM tbl_execution_error WHERE tuning_set_name='${SET_NAME}'
 GROUP BY NVL(error_code,'NULL');
SELECT 'TGT_BINDS|'||COUNT(*) FROM tbl_bind_variables
 WHERE tuning_set_id IN (SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_NAME}');
EXIT
EOF
if grep -q 'DBLINK_OK' "${LOG_DIR}/04_target.log"; then pass "dblink"; else fail "dblink"; fi
xfer_sql=$(grep '^XFER|' "${LOG_DIR}/04_target.log" | head -1 | cut -d'|' -f2 | tr -d '[:space:]' || true)
xfer_bind=$(grep '^XFER|' "${LOG_DIR}/04_target.log" | head -1 | cut -d'|' -f3 | tr -d '[:space:]' || true)
tgt_src=$(grep '^TGT_SRC|' "${LOG_DIR}/04_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
tgt_ok=$(grep '^TGT_SUCCESS|' "${LOG_DIR}/04_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
miss=$(grep '^MISS|' "${LOG_DIR}/04_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
tgt_binds=$(grep '^TGT_BINDS|' "${LOG_DIR}/04_target.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
echo "  XFER=${xfer_sql:-0}|${xfer_bind:-0} TGT_SRC=${tgt_src:-0} SUCCESS=${tgt_ok:-0} MISSING_BIND=${miss:-0} TGT_BINDS=${tgt_binds:-0}"
grep -E '^(TGT_ST|ERR)\|' "${LOG_DIR}/04_target.log" || true
if [ "${src_n}" = "${xfer_sql:-}" ] && [ "${src_n}" = "${tgt_src:-}" ] && [ "${src_n}" = "${tgt_ok:-}" ]; then
  pass "count equality SRC=XFER=TGT_SRC=SUCCESS=${src_n}"
else
  fail "count mismatch SRC=${src_n} XFER=${xfer_sql:-} TGT_SRC=${tgt_src:-} SUCCESS=${tgt_ok:-}"
fi
if [ "${miss:-1}" = "0" ]; then
  pass "MISSING_BIND=0"
else
  fail "MISSING_BIND=${miss:-}"
fi
if [ "${xfer_bind:-0}" -ge "${MIN_BINDS}" ] && [ "${tgt_binds:-0}" -ge "${MIN_BINDS}" ]; then
  pass "binds transferred=${xfer_bind} kept=${tgt_binds}"
else
  fail "binds xfer=${xfer_bind:-0} kept=${tgt_binds:-0} (min ${MIN_BINDS})"
fi

# ---------- 05 smoke unit still ok ----------
section "05) Bind unit smoke (Target)"
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/tests/05_bind_storage.sql" \
  > "${LOG_DIR}/05_unit.log" 2>&1 || true
if grep -q 'pass=11 fail=0' "${LOG_DIR}/05_unit.log"; then
  pass "bind unit 11/11"
else
  fail "bind unit"; grep -E '\[FAIL\]|fail=' "${LOG_DIR}/05_unit.log" | head -5 || true
fi

# ---------- final ----------
section "Final gate"
echo "Log dir: ${LOG_DIR}"
if [ "${FAIL}" -eq 0 ]; then
  echo "BIND CORPUS QA: ALL CHECKS PASSED"
  exit 0
else
  echo "BIND CORPUS QA: FAILED CHECKS: ${FAIL}"
  exit 1
fi
