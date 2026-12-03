#!/usr/bin/env bash
# =============================================================================
# SQL-TESTER logic QA (LAB ONLY) — corpus-driven semantic validation of the
# whole pipeline. Complements 00_full_regression.sh (functional smoke) and
# 05_scale_regression.sh (scale).
#
# Sections:
#   S0 prereqs: ST_* VALID, STAPP corpus user/schema, grants/synonyms, type tables
#   S1 bind replay E2E: 07a peek -> capture -> 07b assert -> transfer(binds)
#        -> Target EXECUTE (SUCCESS=3, MISSING_BIND=0)
#   S2 bind negative paths            (tests/08)
#   S3 verdict logic                  (tests/09)
#   S4 select_only Y/N/Q matrix       (tests/10)
#   S4b execute warm/measure          (tests/14)
#   S5 type corpus semantics          (type_corpus 02/03 + tests/11)
#   S6 pack/unpack roundtrip (dblink) (tests/12 COPY)
#   S7 AWR capture tier               (03b path, gated; explicit SKIP if no snaps)
#   S8 report content                 (tests/13, UTL_FILE read-back)
#   S9 user datapump expdp/impdp      (file+scp or network_link; explicit SKIP)
#
# Every gate is strict: in-DB [PASS]/[FAIL] + "fail=0" + RAISE, or exact
# status/count comparisons. No advisory passes.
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
SCALE_DIR="${SCRIPT_DIR}/scale_corpus"
SET_BIND="ST_BIND_E2E"
PACK="ST_QA_PACK"

LOG_DIR="${ST_PROJECT_ROOT}/log/qa_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== $* ========"; }
# strict gate for assertive test scripts: need [PASS] and fail=0, no ORA-
gate_test() { # gate_test LOG LABEL
  if grep -q 'fail=0' "$1" && grep -q '\[PASS\]' "$1" && ! grep -qE 'ORA-[0-9]' "$1"; then
    pass "$2"
  else
    grep -E '\[FAIL\]|ORA-|ERROR' "$1" | head -10 || true
    fail "$2"
  fi
}

echo "Logic QA logs: ${LOG_DIR}"

# ---------- S0 prerequisites ----------
section "S0) Prerequisites — ST_*, STAPP corpus, type tables"
for pair in "ST_SRC Source" "ST_TGT Target"; do
  var="${pair%% *}"; label="${pair##* }"
  cnt=$(sqlplus -s "${!var}" <<'EOF' 2>/dev/null | grep '^STPROC|' | cut -d'|' -f2 | tr -d '[:space:]'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'STPROC|'||COUNT(*) FROM user_objects
 WHERE object_type='PROCEDURE' AND object_name LIKE 'ST_%' AND status='VALID';
EXIT
EOF
  )
  if [ "${cnt:-0}" -ge 7 ]; then pass "${label} ST_* VALID (${cnt})"; else fail "${label} ST_* (${cnt:-0} < 7)"; fi
done

st_sqlplus "${ST_SRC_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/s0_stapp_user_src.log" 2>&1
st_sqlplus "${ST_TGT_SYSTEM}" "${SCALE_DIR}/00_create_stapp_user.sql" \
  "${STAPP_USER}" "${STAPP_PASS}" > "${LOG_DIR}/s0_stapp_user_tgt.log" 2>&1
st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/01_stapp_schema.sql" \
  > "${LOG_DIR}/s0_schema_src.log" 2>&1
st_sqlplus "${STAPP_USER}/${STAPP_PASS}@${TGT_CS}" "${SCALE_DIR}/01_stapp_schema.sql" \
  > "${LOG_DIR}/s0_schema_tgt.log" 2>&1
if grep -q 'STATS_OK' "${LOG_DIR}/s0_schema_src.log" && ! grep -qE 'ORA-[0-9]' "${LOG_DIR}/s0_schema_src.log"; then
  pass "STAPP schema (src)"
else
  fail "STAPP schema (src)"; grep -E 'ORA-' "${LOG_DIR}/s0_schema_src.log" | head -3
fi
if grep -q 'STATS_OK' "${LOG_DIR}/s0_schema_tgt.log" && ! grep -qE 'ORA-[0-9]' "${LOG_DIR}/s0_schema_tgt.log"; then
  pass "STAPP schema (tgt)"
else
  fail "STAPP schema (tgt)"; grep -E 'ORA-' "${LOG_DIR}/s0_schema_tgt.log" | head -3
fi

st_sqlplus "${STAPP_SRC}" "${SCALE_DIR}/03a_stapp_grants.sql" > "${LOG_DIR}/s0_grants_src.log" 2>&1
st_sqlplus "${STAPP_USER}/${STAPP_PASS}@${TGT_CS}" "${SCALE_DIR}/03a_stapp_grants.sql" > "${LOG_DIR}/s0_grants_tgt.log" 2>&1
st_sqlplus "${ST_SRC}" "${SCALE_DIR}/03b_stapp_synonyms.sql" > "${LOG_DIR}/s0_syn_src.log" 2>&1
st_sqlplus "${ST_TGT}" "${SCALE_DIR}/03b_stapp_synonyms.sql" > "${LOG_DIR}/s0_syn_tgt.log" 2>&1
if grep -q 'GRANTS_OK' "${LOG_DIR}/s0_grants_src.log" && grep -q 'GRANTS_OK' "${LOG_DIR}/s0_grants_tgt.log" \
   && grep -q 'SYN_OK' "${LOG_DIR}/s0_syn_tgt.log"; then
  pass "grants + synonyms"
else
  fail "grants/synonyms"; grep -E 'ORA-' "${LOG_DIR}"/s0_grants_*.log "${LOG_DIR}"/s0_syn_*.log | head -3
fi

sqlplus -s "${ST_SRC}" @"${SCRIPT_DIR}/type_corpus/01_create_type_tables.sql" \
  > "${LOG_DIR}/s0_type_src.log" 2>&1
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/type_corpus/01_create_type_tables.sql" \
  > "${LOG_DIR}/s0_type_tgt.log" 2>&1
if ! grep -qiE 'ORA-[0-9]' "${LOG_DIR}/s0_type_src.log" && ! grep -qiE 'ORA-[0-9]' "${LOG_DIR}/s0_type_tgt.log"; then
  pass "type tables (both)"
else
  fail "type tables"; grep -E 'ORA-' "${LOG_DIR}"/s0_type_*.log | head -3
fi

# ---------- S1 bind replay E2E ----------
section "S1) Bind replay E2E (07a -> capture -> 07b -> transfer -> execute)"
st_sqlplus "${STAPP_SRC}" "${SCRIPT_DIR}/tests/07a_stapp_bound_sql.sql" \
  > "${LOG_DIR}/s1_07a_stapp.log" 2>&1
if grep -q 'BIND_E2E_RUN' "${LOG_DIR}/s1_07a_stapp.log"; then pass "07a peek run"; else fail "07a peek run"; fi

sqlplus -s "${ST_SRC}" <<EOF > "${LOG_DIR}/s1_capture.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}';
  COMMIT;
END;
/
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${SET_BIND}',
    p_days => 1, p_min_elapsed_ms => 0, p_max_rows => 100,
    p_include_schemas => '${STAPP_UP}',
    p_module_like => '${SET_BIND}',
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
BEGIN ST_MERGE_TUNING_SET('${SET_BIND}', 'ACCUMULATE'); END;
/
EXIT
EOF
st_sqlplus "${ST_SRC}" "${SCRIPT_DIR}/tests/07b_bind_capture_check.sql" \
  > "${LOG_DIR}/s1_07b_src.log" 2>&1 || true
gate_test "${LOG_DIR}/s1_07b_src.log" "07b bind capture asserts (Source)"

sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/s1_target.log" 2>&1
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
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}';
  DELETE FROM tbl_st_analysis WHERE tuning_set_name='${SET_BIND}';
  DELETE FROM tbl_execution_error WHERE tuning_set_name='${SET_BIND}';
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
  ST_EXECUTE_TUNING_SET(p_tuning_set_name=>'${SET_BIND}', p_timeout_sec=>15,
                        p_select_only=>'Y');
END;
/
SELECT 'TGT_ST|'||NVL(execution_status,'NULL')||'|'||COUNT(*)
  FROM tbl_tuning_set WHERE tuning_set_name='${SET_BIND}' AND execution_context='TARGET'
 GROUP BY NVL(execution_status,'NULL');
EXIT
EOF
if grep -q 'DBLINK_OK' "${LOG_DIR}/s1_target.log"; then pass "dblink"; else fail "dblink"; fi
xfer=$(grep '^XFER|' "${LOG_DIR}/s1_target.log" | head -1 || true)
echo "  ${xfer:-no xfer line}"
xfer_bind=$(echo "${xfer:-X|0|0}" | cut -d'|' -f3 | tr -d '[:space:]')
if [ "${xfer_bind:-0}" -ge 5 ]; then pass "bind rows transferred (${xfer_bind})"; else fail "bind rows transferred (${xfer_bind:-0} < 5)"; fi
succ=$(grep '^TGT_ST|SUCCESS|' "${LOG_DIR}/s1_target.log" | cut -d'|' -f3 | tr -d '[:space:]' || true)
miss=$(grep '^TGT_ST|MISSING_BIND|' "${LOG_DIR}/s1_target.log" | cut -d'|' -f3 | tr -d '[:space:]' || true)
if [ "${succ:-0}" -eq 3 ]; then pass "target replay SUCCESS=3"; else fail "target replay SUCCESS (${succ:-0} != 3)"; fi
if [ "${miss:-0}" -eq 0 ]; then pass "MISSING_BIND=0"; else fail "MISSING_BIND=${miss}"; fi

# ---------- S2 bind negative paths ----------
section "S2) Bind negative paths (tests/08)"
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/08_bind_negative.sql" \
  > "${LOG_DIR}/s2_bind_negative.log" 2>&1 || true
gate_test "${LOG_DIR}/s2_bind_negative.log" "bind negative paths"

# ---------- S3 verdict logic ----------
section "S3) Verdict logic (tests/09)"
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/09_verdict_logic.sql" \
  > "${LOG_DIR}/s3_verdict.log" 2>&1 || true
gate_test "${LOG_DIR}/s3_verdict.log" "verdict logic"

# ---------- S4 select_only Y/N/Q ----------
section "S4) select_only Y/N/Q matrix (tests/10)"
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/10_select_only_modes.sql" \
  > "${LOG_DIR}/s4_select_only.log" 2>&1 || true
gate_test "${LOG_DIR}/s4_select_only.log" "select_only modes"

# ---------- S4b execute warm/measure ----------
section "S4b) execute warm/measure (tests/14)"
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/14_execute_warm_measure.sql" \
  > "${LOG_DIR}/s4b_warm_measure.log" 2>&1 || true
gate_test "${LOG_DIR}/s4b_warm_measure.log" "warm/measure"

# ---------- S5 type corpus semantics ----------
section "S5) Type corpus semantics (02 warm/capture -> 03 target -> 11 check)"
sqlplus -s "${ST_SRC}" @"${SCRIPT_DIR}/type_corpus/02_warmup_and_merge_test.sql" \
  > "${LOG_DIR}/s5_type_src.log" 2>&1
if grep -q 'Warm complete' "${LOG_DIR}/s5_type_src.log" && ! grep -qE 'ORA-[0-9]' "${LOG_DIR}/s5_type_src.log"; then
  pass "type warm+capture (src)"
else
  fail "type warm+capture (src)"; grep -E 'ORA-' "${LOG_DIR}/s5_type_src.log" | head -3
fi
sqlplus -s "${ST_TGT}" @"${SCRIPT_DIR}/type_corpus/03_target_type_run.sql" \
  > "${LOG_DIR}/s5_type_tgt.log" 2>&1
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/11_type_status_check.sql" \
  > "${LOG_DIR}/s5_type_check.log" 2>&1 || true
gate_test "${LOG_DIR}/s5_type_check.log" "type corpus semantics"

# ---------- S6 pack/unpack roundtrip via dblink ----------
section "S6) Pack/unpack roundtrip — real set via dblink (tests/12 COPY)"
sqlplus -s "${ST_SRC}" <<EOF > "${LOG_DIR}/s6_pack_src.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN ST_PACK_TUNING_SET('${SET_BIND}', '${PACK}', 'Y'); END;
/
SELECT 'PACK_STG|'||COUNT(*) FROM tbl_st_stg_sql WHERE pack_name='${PACK}';
EXIT
EOF
if grep -qE '^PACK_STG\|[1-9]' "${LOG_DIR}/s6_pack_src.log"; then
  pass "source pack ($(grep '^PACK_STG|' "${LOG_DIR}/s6_pack_src.log"))"
else
  fail "source pack"; grep -E 'ORA-' "${LOG_DIR}/s6_pack_src.log" | head -3
fi
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/12_pack_roundtrip.sql" \
  "${PACK}" "ST_QA_PACKED" "COPY" > "${LOG_DIR}/s6_pack_roundtrip.log" 2>&1 || true
gate_test "${LOG_DIR}/s6_pack_roundtrip.log" "pack/unpack roundtrip (dblink)"

# ---------- S7 AWR capture tier ----------
section "S7) AWR capture tier"
snaps=$(sqlplus -s "${ST_SRC}" <<'EOF' 2>/dev/null | grep '^SNAP|' | cut -d'|' -f2 | tr -d '[:space:]'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'SNAP|'||COUNT(*) FROM dba_hist_snapshot
 WHERE begin_interval_time > SYSDATE - 7;
EXIT
EOF
)
if [ "${snaps:-0}" -lt 2 ]; then
  echo "  AWR_SKIP: only ${snaps:-0} snapshots in 7 days (need >=2)"
  pass "AWR tier skipped (no snapshots) — explicit SKIP"
else
  sqlplus -s "${ST_SRC}" <<EOF > "${LOG_DIR}/s7_awr.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  DELETE FROM tbl_bind_variables WHERE tuning_set_id IN (
    SELECT tuning_set_id FROM tbl_tuning_set WHERE tuning_set_name='ST_AWR_QA');
  DELETE FROM tbl_tuning_set WHERE tuning_set_name='ST_AWR_QA';
  COMMIT;
END;
/
BEGIN
  ST_CAPTURE_AWR_STATS(
    p_tuning_set_name => 'ST_AWR_QA',
    p_days => 7, p_min_elapsed_ms => 0, p_max_rows => 200,
    p_load_option => 'MERGE', p_update_option => 'ACCUMULATE');
END;
/
SELECT 'AWR_SRC|'||COUNT(*) FROM tbl_tuning_set
 WHERE tuning_set_name='ST_AWR_QA' AND execution_context='SOURCE';
EXIT
EOF
  awr_n=$(grep '^AWR_SRC|' "${LOG_DIR}/s7_awr.log" | cut -d'|' -f2 | tr -d '[:space:]' || true)
  if [ "${awr_n:-0}" -ge 1 ]; then
    pass "AWR capture (${awr_n} rows, snaps=${snaps})"
  else
    fail "AWR capture 0 rows (snaps=${snaps})"; grep -E 'ORA-' "${LOG_DIR}/s7_awr.log" | head -3
  fi
fi

# ---------- S8 report content ----------
section "S8) Report content (tests/13)"
sqlplus -s "${ST_TGT}" <<EOF > "${LOG_DIR}/s8_report_gen.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_ANALYZE_PERFORMANCE(p_tuning_set_name=>'${SET_BIND}', p_buffer_threshold=>5);
END;
/
BEGIN
  ST_GENERATE_REPORT(p_tuning_set_name=>'${SET_BIND}', p_report_format=>'HTML',
    p_directory=>'ST_REPORT_DIR', p_filename=>'qa_logic_report.html', p_top_n=>10);
END;
/
EXIT
EOF
st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/13_report_content_check.sql" \
  "ST_REPORT_DIR" "qa_logic_report.html" "${SET_BIND}" \
  > "${LOG_DIR}/s8_report_check.log" 2>&1 || true
gate_test "${LOG_DIR}/s8_report_check.log" "report content"

# ---------- S9 user datapump expdp/impdp roundtrip ----------
section "S9) User datapump roundtrip (expdp -> scp/impdp or network_link)"
if ! command -v expdp >/dev/null 2>&1 || ! command -v impdp >/dev/null 2>&1; then
  echo "  DP_MODE|SKIP: expdp/impdp not on PATH"
  pass "datapump skipped (no binaries) — explicit SKIP"
elif [ "${ST_EXPDP_ENABLE:-Y}" = "N" ]; then
  echo "  DP_MODE|SKIP: ST_EXPDP_ENABLE=N"
  pass "datapump skipped (disabled) — explicit SKIP"
else
  DP_MODE=""
  if [ -n "${ST_SRC_OS_HOST:-}" ] && [ -n "${ST_TGT_OS_HOST:-}" ] && [ -n "${ST_TGT_DIR_OS_PATH:-}" ]; then
    # Mode A: file path — expdp on Source, scp between DB hosts, impdp on Target
    DP_MODE="FILE"
    expdp "${ST_SRC}" tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND \
      directory=ST_EXPORT_DIR dumpfile=st_qa_pack.dmp logfile=st_qa_exp.log \
      reuse_dumpfiles=y > "${LOG_DIR}/s9_expdp.log" 2>&1 || true
    if grep -q 'successfully completed' "${LOG_DIR}/s9_expdp.log"; then
      if st_scp_dump_src_to_tgt "st_qa_pack.dmp" >"${LOG_DIR}/s9_scp.log" 2>&1; then
        impdp "${ST_TGT}" tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND \
          directory=ST_IMPORT_DIR dumpfile=st_qa_pack.dmp logfile=st_qa_imp.log \
          table_exists_action=TRUNCATE > "${LOG_DIR}/s9_impdp.log" 2>&1 || true
      else
        echo "  scp hop failed — falling back to network_link" | tee -a "${LOG_DIR}/s9_scp.log"
        DP_MODE=""
      fi
    else
      echo "  expdp failed — falling back to network_link"; DP_MODE=""
    fi
  fi
  if [ -z "${DP_MODE}" ]; then
    # Mode B: impdp network_link (no file shipping; still datapump w/ CLOB staging)
    DP_MODE="NETWORK_LINK"
    impdp "${ST_TGT}" network_link=ST_SRC_LINK \
      tables=SQLTESTER.TBL_ST_STG_SQL,SQLTESTER.TBL_ST_STG_BIND \
      directory=ST_IMPORT_DIR logfile=st_qa_impnl.log \
      table_exists_action=TRUNCATE > "${LOG_DIR}/s9_impdp.log" 2>&1 || true
  fi
  echo "  DP_MODE|${DP_MODE}"
  if grep -q 'successfully completed' "${LOG_DIR}/s9_impdp.log" 2>/dev/null; then
    pass "datapump import (${DP_MODE})"
    # impdp REPLACE would invalidate ST_PACK/UNPACK (drops staging tables);
    # TRUNCATE keeps them VALID — assert it.
    inv=$(sqlplus -s "${ST_TGT}" <<'EOF' 2>/dev/null | grep '^INV|' | cut -d'|' -f2 | tr -d '[:space:]'
SET PAGES 0 FEED OFF HEAD OFF
SELECT 'INV|'||COUNT(*) FROM user_objects
 WHERE object_name IN ('ST_PACK_TUNING_SET','ST_UNPACK_TUNING_SET') AND status<>'VALID';
EXIT
EOF
)
    if [ "${inv:-1}" = "0" ]; then pass "ST_PACK/UNPACK still VALID after impdp"; else fail "ST_PACK/UNPACK INVALID after impdp"; fi
    st_sqlplus "${ST_TGT}" "${SCRIPT_DIR}/tests/12_pack_roundtrip.sql" \
      "${PACK}" "ST_QA_DP" "NOCOPY" > "${LOG_DIR}/s9_dp_verify.log" 2>&1 || true
    gate_test "${LOG_DIR}/s9_dp_verify.log" "datapump roundtrip verify"
  else
    grep -E 'ORA-|UDE-|IMP-' "${LOG_DIR}/s9_impdp.log" 2>/dev/null | head -5 || true
    fail "datapump import (${DP_MODE})"
  fi
fi

# ---------- final gate ----------
section "Final gate"
echo "Log dir: ${LOG_DIR}"
if [ "${FAIL}" -eq 0 ]; then
  echo "LOGIC QA: ALL CHECKS PASSED"
  exit 0
else
  echo "LOGIC QA: FAILED CHECKS: ${FAIL}"
  exit 1
fi
