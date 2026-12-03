#!/usr/bin/env bash
# LAB ONLY E2E — all file references are relative to the repo (via lab_common.sh).
# Customer sites: use README.md; do not require this script.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lab_common.sh"
require_var ST_SRC
require_var ST_TGT
require_var ST_TUNING_SET

LOG_DIR="${ST_PROJECT_ROOT}/log/lab_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${LOG_DIR}"
echo "Logs: ${LOG_DIR}"
echo "Project root: ${ST_PROJECT_ROOT}"

echo "=== 0) Reinstall capture ==="
sqlplus -s "${ST_SRC}" \
  @"${ST_PROJECT_ROOT}/src/source_db/procedures/01_st_capture_query_stats.sql" \
  > "${LOG_DIR}/00_reinstall_capture.log" 2>&1
grep -E 'ERROR|VALID|created successfully|Warning' "${LOG_DIR}/00_reinstall_capture.log" | head -20 || true

echo "=== 1) Cleanup Source + Target ==="
printf 'YES\n' | sqlplus -s "${ST_SRC}" \
  @"${SCRIPT_DIR}/01_cleanup_sqltester.sql" > "${LOG_DIR}/01_cleanup_src.log" 2>&1
printf 'YES\n' | sqlplus -s "${ST_TGT}" \
  @"${SCRIPT_DIR}/01_cleanup_sqltester.sql" > "${LOG_DIR}/01_cleanup_tgt.log" 2>&1

echo "=== 2) charbench ==="
"${SCRIPT_DIR}/02_run_charbench.sh" 2>&1 | tee "${LOG_DIR}/02_charbench.log"

echo "=== 3) Capture on Source ==="
sqlplus -s "${ST_SRC}" <<EOF > "${LOG_DIR}/03_capture.log" 2>&1
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => '${ST_TUNING_SET}',
    p_days            => 1,
    p_min_elapsed_ms  => 0,
    p_max_rows        => 200,
    p_include_schemas => '${ST_INCLUDE_SCHEMAS}'
  );
END;
/
BEGIN ST_MERGE_TUNING_SET(p_tuning_set_name => '${ST_TUNING_SET}'); END;
/
BEGIN
  ST_PACK_TUNING_SET(
    p_tuning_set_name => '${ST_TUNING_SET}',
    p_exclusive       => 'Y'
  );
END;
/
SELECT COUNT(*) soe_sqls FROM tbl_tuning_set
 WHERE tuning_set_name='${ST_TUNING_SET}' AND execution_context='SOURCE';
EXIT
EOF
tail -40 "${LOG_DIR}/03_capture.log"

echo "=== 4) Target transfer + execute + report ==="
# Generate run script from template with env-substituted DEFINE values (no hardcoded hosts in repo template)
sed \
  -e "s|__ST_SET__|${ST_TUNING_SET}|g" \
  -e "s|__ST_DBLINK_USING__|${ST_SRC_DBLINK_USING}|g" \
  -e "s|__ST_DBLINK_USER__|${ST_SRC_DBLINK_USER}|g" \
  -e "s|__ST_DBLINK_PASS__|${ST_SRC_DBLINK_PASS}|g" \
  "${SCRIPT_DIR}/04_lab_run_target.sql" > "${LOG_DIR}/04_lab_run_target.sql"
sqlplus -s "${ST_TGT}" @"${LOG_DIR}/04_lab_run_target.sql" \
  > "${LOG_DIR}/04_target.log" 2>&1
tail -60 "${LOG_DIR}/04_target.log"

echo "=== LAB E2E complete. See ${LOG_DIR} ==="
