#!/usr/bin/env bash
# Build customer release zip (no secrets, no log/, slim research).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER="${1:-0.1.2}"
STAMP="$(date +%y%m%d_%H%M%S)"
NAME="sql-tester_v${VER}_${STAMP}"
# release/ lives at the repository root, one level above the product dir.
# Fall back to a product-local release/ when running from an unzipped package.
if [ -d "${ROOT}/../release" ]; then
  REL_DIR="$(cd "${ROOT}/.." && pwd)/release"
else
  REL_DIR="${ROOT}/release"
fi
OUT_DIR="${REL_DIR}/${NAME}"
ZIP="${REL_DIR}/${NAME}.zip"

rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"

rsync -a \
  --exclude '.git/' \
  --exclude 'log/' \
  --exclude 'release/' \
  --exclude 'examples/config_lab.env' \
  --exclude '.claude/' \
  --exclude '.cursor/' \
  --exclude '.codex/' \
  --exclude 'docs/_html/' \
  --exclude '*.zip' \
  "${ROOT}/" "${OUT_DIR}/"

# Keep packaging manifest
printf '%s\n' "SQL-TESTER v${VER}" "Built: $(date -Iseconds)" "Stamp: ${STAMP}" > "${OUT_DIR}/VERSION"
cat > "${OUT_DIR}/RELEASE_NOTES.md" <<EOF
# SQL-TESTER v${VER}

Oracle SPA/RAT 라이선스 없이 Source→Target SQL 성능 비교.

## 이 패키지 (${STAMP})

- 프로시저 접두 **ST_*** / 분석 테이블 \`tbl_st_analysis\`
- Execute: \`p_select_only\` Y|N|Q, \`p_exec_mode\` EXECUTE|EXPLAIN, \`p_warm_runs\`/\`p_measure_runs\`, timeout
- Analyze: 기본 메트릭 **BUFFER**, \`compare_verdict\`, Go/No-Go 리포트 KPI
- **이관:** \`ST_PACK_TUNING_SET\` / \`ST_UNPACK_TUNING_SET\` 스테이징. Data Pump·\`scp -rp\`는 **사용자 절차** (제품은 \`DBMS_DATAPUMP\` 미호출)
- Bind: \`ST_BIND_UTIL\` — VALUE_ANYDATA 우선, DATE 캐노니컬, Capture health (NONE/COMPLETE/PARTIAL/MISSING)
- **쿼리 기반 결과 추출**: \`vw_st_analysis_detail\` + \`src/target_db/04_st_result_queries.sql\`
  (plan 변경 ∧ 실행당 버퍼 증가 퍼널 — docs/07)
- Cursor Capture: DML·SELECT·MERGE + **PL/SQL block(47)·CALL(170)** 프로시저 호출 캡처
- Roles: \`src/shared/02_create_st_roles.sql\` + \`02b_grant_st_role_objects.sql\`
- Lab: \`00_full_regression\` · \`06_logic_qa\` · \`05_scale\` · \`07\`–\`09\` · **\`10_run_qa_plan\`** (standard includes bind corpus)

## 포함

\`src/\`, README(사용자 가이드), LICENSE(MIT), CHANGELOG.md, docs(01–08), examples(tests·type_corpus·scale_corpus·회귀 스크립트)

## 제외

\`examples/config_lab.env\`(실환경 설정 — 절대 포함 금지), \`docs/_html/\`(생성물), 이전 zip 스냅샷

시작: \`README.md\` (사용자 가이드, 제품 버전 **v${VER}**). 버전 이력: \`CHANGELOG.md\`.
EOF

(
  cd "${REL_DIR}"
  rm -f "${NAME}.zip"
  zip -qr "${NAME}.zip" "${NAME}"
)

echo "Created ${OUT_DIR}"
echo "Zip     ${ZIP}"
ls -lh "${ZIP}"
