#!/usr/bin/env bash
# LAB ONLY: generate SOE workload on Source (charbench)
# Paths: relative to CHARBENCH_HOME from config_lab.env
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lab_common.sh"
require_var CHARBENCH_HOME
require_var CHARBENCH_CS

if [ ! -d "${CHARBENCH_HOME}" ]; then
  echo "ERROR: CHARBENCH_HOME does not exist: ${CHARBENCH_HOME}" >&2
  echo "Export CHARBENCH_HOME or set it in examples/config_lab.env" >&2
  exit 1
fi

CFG="${CHARBENCH_CFG}"
if [[ "$CFG" != /* ]]; then
  CFG="${CHARBENCH_HOME}/${CFG}"
fi

if [ ! -x "${CHARBENCH_HOME}/bin/charbench" ]; then
  echo "ERROR: charbench not found at ${CHARBENCH_HOME}/bin/charbench" >&2
  echo "Set CHARBENCH_HOME in examples/config_lab.env to your Swingbench install." >&2
  exit 1
fi

cd "${CHARBENCH_HOME}/bin"
echo "=== charbench ==="
echo "HOME=${CHARBENCH_HOME} CS=${CHARBENCH_CS} UC=${CHARBENCH_UC} RT=${CHARBENCH_RT}"
./charbench -c "${CFG}" \
  -u "${CHARBENCH_USER}" -p "${CHARBENCH_PASS}" \
  -dbau "${CHARBENCH_DBAU}" -dbap "${CHARBENCH_DBAP}" \
  -cs "${CHARBENCH_CS}" -uc "${CHARBENCH_UC}" -rt "${CHARBENCH_RT}"
echo "=== charbench done ==="
