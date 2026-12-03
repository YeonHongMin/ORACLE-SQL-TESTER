#!/usr/bin/env bash
# Resolve project paths relative to this script (portable across servers).
# Usage: source "$(dirname "$0")/lab_common.sh"   OR from sibling: source lab_common.sh

_LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC2034
ST_LAB_DIR="${_LAB_DIR}"
ST_PROJECT_ROOT="$(cd "${_LAB_DIR}/.." && pwd)"

if [ -f "${_LAB_DIR}/config_lab.env" ]; then
  # shellcheck disable=SC1091
  source "${_LAB_DIR}/config_lab.env"
elif [ -f "${_LAB_DIR}/config_lab.env.example" ]; then
  echo "ERROR: copy config_lab.env.example → config_lab.env and edit connect strings." >&2
  return 1 2>/dev/null || exit 1
else
  echo "ERROR: missing examples/config_lab.env" >&2
  return 1 2>/dev/null || exit 1
fi

if [ -n "${ORACLE_CLIENT_HOME:-}" ]; then
  export PATH="${ORACLE_CLIENT_HOME}:${PATH:-}"
  export LD_LIBRARY_PATH="${ORACLE_CLIENT_HOME}:${LD_LIBRARY_PATH:-}"
fi

require_var() {
  local n="$1"
  if [ -z "${!n:-}" ] || [[ "${!n}" == *"|"* ]] || [[ "${!n}" == *"<"* ]]; then
    echo "ERROR: set ${n} in examples/config_lab.env (no placeholders)." >&2
    return 1
  fi
}

st_sqlplus() {
  # usage: st_sqlplus CONNECT_STRING relative/or/abs.sql [args...]
  local conn="$1"; shift
  local script="$1"; shift
  if [[ "$script" != /* ]]; then
    script="${ST_PROJECT_ROOT}/${script}"
  fi
  sqlplus -s "${conn}" @"${script}" "$@"
}

# Copy a dump from Source ST_EXPORT_DIR OS path to Target ST_IMPORT_DIR OS path.
# Prefer: BatchMode ssh → Source, then Source→Target scp (passwordless between DB hosts).
# Fallback: password to Source via ST_OS_SSH_PASS (config_lab.env only; never commit).
# Does NOT print the password.
st_scp_dump_src_to_tgt() {
  local dump="$1"
  local user="${ST_OS_USER:-oracle}"
  local src_path="${ST_DIR_OS_PATH}/${dump}"
  local tgt_path="${ST_TGT_DIR_OS_PATH}/${dump}"
  local remote_scp
  remote_scp="scp -p -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new ${src_path} ${user}@${ST_TGT_OS_HOST}:${tgt_path}"

  if ssh -o BatchMode=yes -o ConnectTimeout=15 "${user}@${ST_SRC_OS_HOST}" "${remote_scp}"; then
    return 0
  fi

  if [ -z "${ST_OS_SSH_PASS:-}" ]; then
    echo "st_scp_dump: BatchMode to ${ST_SRC_OS_HOST} failed; set ST_OS_SSH_PASS for Source hop" >&2
    return 1
  fi

  ST_OS_USER="${user}" ST_SRC_OS_HOST="${ST_SRC_OS_HOST}" ST_OS_SSH_PASS="${ST_OS_SSH_PASS}" \
  ST_REMOTE_SCP="${remote_scp}" python3 - <<'PY'
import os, sys
try:
    import pexpect
except ImportError:
    print("st_scp_dump: pexpect missing and BatchMode SSH failed", file=sys.stderr)
    sys.exit(2)
user = os.environ["ST_OS_USER"]
host = os.environ["ST_SRC_OS_HOST"]
pw = os.environ["ST_OS_SSH_PASS"]
remote = os.environ["ST_REMOTE_SCP"]
cmd = (
    f"ssh -o StrictHostKeyChecking=accept-new "
    f"-o PreferredAuthentications=password -o PubkeyAuthentication=no "
    f"{user}@{host} {remote!r}"
)
child = pexpect.spawn(cmd, encoding="utf-8", timeout=120)
i = child.expect(["password:", "Password:", pexpect.EOF, pexpect.TIMEOUT], timeout=20)
if i in (0, 1):
    child.sendline(pw)
    child.expect(pexpect.EOF, timeout=120)
child.close()
sys.exit(0 if child.exitstatus == 0 else (child.exitstatus or 1))
PY
}
