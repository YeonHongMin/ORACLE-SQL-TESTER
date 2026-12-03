#!/usr/bin/env bash
# =============================================================================
# SQL-TESTER — QA Plan runner (LAB ONLY)
#
# Ordered lab verification so the next test session can run one command.
# All child scripts write under ${ST_PROJECT_ROOT}/log/ only.
#
# Usage:
#   ./10_run_qa_plan.sh              # standard (default)
#   ./10_run_qa_plan.sh standard
#   ./10_run_qa_plan.sh bind         # bind-focused only (06 S-path via 09 + unit via 09)
#   ./10_run_qa_plan.sh full         # + scale + FILE datapump (long)
#
# Env:
#   ST_QA_PLAN=standard|bind|full   (overrides argv)
#   ST_QA_STOP_ON_FAIL=Y|N          (default Y)
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lab_common.sh"
require_var ST_SRC
require_var ST_TGT

PLAN="${ST_QA_PLAN:-${1:-standard}}"
STOP_ON_FAIL="${ST_QA_STOP_ON_FAIL:-Y}"
PLAN_LOG="${ST_PROJECT_ROOT}/log/qa_plan_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${PLAN_LOG}"
FAIL=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }
section() { echo; echo "======== QA Plan: $* ========"; }

run_step() {
  local name="$1"
  local script="$2"
  shift 2
  section "${name}"
  echo "  -> ${script} $*"
  local rc=0
  # shellcheck disable=SC2086
  ( cd "${SCRIPT_DIR}" && ./"${script}" "$@" ) > >(tee "${PLAN_LOG}/${name}.out") 2>&1 || rc=$?
  if [ "${rc}" -eq 0 ]; then
    pass "${name}"
  else
    fail "${name} (exit ${rc})"
    if [ "${STOP_ON_FAIL}" = "Y" ]; then
      echo "STOP_ON_FAIL=Y — aborting QA plan. Log: ${PLAN_LOG}"
      exit 1
    fi
  fi
}

echo "QA Plan runner"
echo "  plan=${PLAN} stop_on_fail=${STOP_ON_FAIL}"
echo "  summary log dir: ${PLAN_LOG}"
echo "  (each child also writes its own log/ subdirectory)"

case "${PLAN}" in
  bind)
    # Bind scale + unit (09 includes unit). Use after bind/corpus changes.
    run_step "09_bind_corpus" "09_bind_corpus_qa.sh"
    ;;
  standard)
    # Default next-session gate (docs/05-TDD.md §4.6)
    run_step "06_logic_qa" "06_logic_qa.sh"
    run_step "09_bind_corpus" "09_bind_corpus_qa.sh"
    run_step "08_capture_merge" "08_capture_merge_qa.sh"
    run_step "00_full_regression" "00_full_regression.sh"
    ;;
  full)
    run_step "06_logic_qa" "06_logic_qa.sh"
    run_step "09_bind_corpus" "09_bind_corpus_qa.sh"
    run_step "08_capture_merge" "08_capture_merge_qa.sh"
    run_step "00_full_regression" "00_full_regression.sh"
    run_step "07_corpus_datapump" "07_corpus_datapump_qa.sh"
    run_step "05_scale_regression" "05_scale_regression.sh"
    ;;
  *)
    echo "ERROR: unknown plan '${PLAN}' (use standard|bind|full)" >&2
    exit 2
    ;;
esac

section "Final"
echo "Plan log: ${PLAN_LOG}"
if [ "${FAIL}" -eq 0 ]; then
  echo "QA PLAN (${PLAN}): ALL STEPS PASSED"
  exit 0
else
  echo "QA PLAN (${PLAN}): FAILED STEPS: ${FAIL}"
  exit 1
fi
