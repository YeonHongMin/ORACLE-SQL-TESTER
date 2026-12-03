# TDD (Test Design Document)

## 1. 문서 목적
본 문서는 SQL-TESTER의 검증 전략과 테스트 시나리오를 정의한다.
핵심 목표는 "재현 가능성"과 "운영 신뢰성" 검증이다.

## 2. 테스트 범위
- 설치 검증: Source/Target 설치 스크립트 (`ST_*` VALID)
- 기능 검증: 수집, Pack/Unpack, 실행, 비교, 리포트
- 운영 검증: 권한/디렉터리/파일 전달 실패 처리
- 랩 회귀: type corpus, security smoke, full regression extras, 로직 QA

## 3. 테스트 전략
- 단계별 검증 + 종단간 검증 병행
- 실패를 숨기지 않고 분류/기록하는지 확인
- 동일 입력 재실행 시 결과 일관성 확인
- **재현 스크립트 SSOT:** `examples/00_full_regression.sh` (고객 필수 아님, 제품 회귀용)

## 4. 테스트 레벨

### 4.1 설치 테스트
- 목적: 필수 오브젝트/프로시저 생성 확인
- 합격 기준:
  - 설치 스크립트 에러 없이 종료
  - Source ST_* ≥6 VALID, Target ST_* ≥6 VALID (랩 설치: Source 6 · Target 6)
  - `SP_*` 프로시저 0, `TBL_ST_ANALYSIS` 존재, `TBL_SPA_ANALYSIS` 없음

### 4.2 기능 테스트 (Source)
- 시나리오:
  - Cursor/AWR SQL·Bind 수집
  - MERGE/`ACCUMULATE`
  - Pack 스테이징 (`TBL_ST_STG_SQL` / `TBL_ST_STG_BIND`)
  - (선택) Clone
- 합격 기준:
  - 튜닝셋 SOURCE 행 존재
  - 스테이징 건수/행수 최소 조건 충족

### 4.3 기능 테스트 (Target)
- 시나리오:
  - Unpack (사용자 impdp `TRUNCATE` 후) 또는 랩 DB Link 이관
  - Execute: `p_select_only=Y`, `p_warm_runs`/`p_measure_runs` (기본 1/1), (선택) EXPLAIN / `select_only=N`
  - Analyze: 기본 BUFFER, `compare_verdict` 생성
  - HTML + TEXT 리포트
- 합격 기준:
  - `tbl_st_analysis` 결과 누적
  - 리포트 파일 생성 및 verdict/요약 섹션 존재
  - EXPLAIN 경로에서 false CPU `IMPROVED` 없음 (`PLAN_ONLY`)

### 4.4 종단간(E2E) 테스트
- **권장 명령:** `bash examples/00_full_regression.sh` (`examples/config_lab.env` 필요)
- 시나리오: cleanup → type corpus 적재 → capture → transfer → execute → analyze → report
  + clone / EXPLAIN / large SQL / PL/SQL select_only / security smoke
- 합격 기준:
  - 스크립트 `ALL CHECKS PASSED`
  - 저하/개선/`ENV_FASTER_WORSE_SQL`/`LIO_REGRESS` 등 요약 확인 가능
- 대안: `examples/00_lab_e2e.sh` (charbench — 장시간)

### 4.4b 로직 QA (의미론 검증)
- **권장 명령:** `bash examples/06_logic_qa.sh`
- 제품 기능이 “실행만 되는지”가 아니라 **올바르게 동작하는지**를 코퍼스 기반으로 판정:
  - S1 bind replay E2E (07a→캡처→07b assert→이관(bind 포함)→재생 SUCCESS=3/MISSING_BIND=0)
  - S2 bind negative (08: MISSING_BIND·health PARTIAL·UNSUPPORTED_DATATYPE)
  - S3 verdict 로직 (09: ENV_FASTER_WORSE_SQL·LIO_REGRESS·PLAN_ONLY·거짓 IMPROVED 없음)
  - S4 select_only Y/N/Q 상태 행렬 (10)
  - S5 타입 코퍼스 의미 (11: SUCCESS/SKIPPED_DML/분석 행)
  - S6 pack→이관→unpack→재생 라운드트립 (12)
  - S7 AWR 캡처 티어 (스냅샷 부족 시 명시적 SKIP)
  - S8 리포트 내용 (13: UTL_FILE 읽기·마커 검증)
  - S9 사용자 datapump expdp/impdp 라운드트립 (FILE 모드는 OS 호스트 설정 시, 아니면 network_link)
- 모든 판정은 DB 낸 `[PASS]/[FAIL]` + `fail=0` + RAISE — 사람 눈 확인 금지

### 4.5 보안·타입
- `examples/tests/01_security_bind_smoke.sql` — bind literal
- `examples/type_corpus/` — 타입 다양성

### 4.6 QA Plan (랩 권장 순서 — 다음 세션 실행용)

**한 줄 실행:** `bash examples/10_run_qa_plan.sh` (`standard` 기본).

| Plan | 명령 | 포함 |
|------|------|------|
| **standard** (기본) | `./10_run_qa_plan.sh` 또는 `./10_run_qa_plan.sh standard` | `06_logic_qa` → **`09_bind_corpus_qa`** → `08_capture_merge` → `00_full_regression` |
| **bind** | `./10_run_qa_plan.sh bind` | **`09_bind_corpus_qa`만** (바인드 코퍼스 규모 + unit) |
| **full** | `./10_run_qa_plan.sh full` | standard + `07_corpus_datapump` + `05_scale_regression` (장시간) |

개별 스크립트 (Plan에 포함된 항목):

| # | 스크립트 | 검증 초점 | 합격 기준 (요약) |
|---|----------|-----------|------------------|
| 06 | `06_logic_qa.sh` | 의미론 S0–S9 (+ S4b warm/measure) | ALL CHECKS PASSED |
| **09** | **`09_bind_corpus_qa.sh`** | **바인드 코퍼스 규모** (5×N, NUMBER/DATE/VARCHAR2) | SRC≥500, binds≥800, COMPLETE, **MISSING_BIND=0**, SUCCESS=SRC |
| 08 | `08_capture_merge_qa.sh` | Capture×2 + AWR → Merge → Target | SRC=XFER=SUCCESS=ANL, sql_id 유일 |
| 00 | `00_full_regression.sh` | 기능 E2E + extras | ALL CHECKS PASSED |
| 07 | `07_corpus_datapump_qa.sh` | wipe both + FILE pack/scp/unpack + warm Execute + **sql_id SRC=TGT** | ALL CHECKS PASSED (fail-fast) |
| 05 | `05_scale_regression.sh` | 스케일(+04c 바인드 청크) | ALL CHECKS PASSED |

로그: 각 스크립트 → `log/<name>_*/`. Plan 러너 요약 → `log/qa_plan_<stamp>/`.
`ST_QA_STOP_ON_FAIL=N` 이면 실패 후에도 다음 스텝 계속.

### 4.7 바인드 코퍼스 (상세)
- 워크로드: `examples/scale_corpus/02c_stapp_bind_workload.sql` (마커 `ST_BC_*`, module `ST_BIND_CORPUS`)
- QA: `examples/09_bind_corpus_qa.sh` — Plan **standard/bind/full**에 포함
- 스케일 회귀: `05_scale_regression.sh` §04c (기본 `ST_BIND_WL_ITER=100`)
- 스모크(소수): `tests/07a`/`07b` — logic QA S1

## 5. 네거티브 테스트
- 권한 부족 (V$ 조회, Directory 권한)
- 디렉터리 객체 누락
- Pack/Unpack 스테이징 누락·impdp `REPLACE` 함정 (`ST_PACK`/`ST_UNPACK` INVALID)
- 대량 SQL 처리 시 timeout 및 commit 정책 검증
- `p_select_only=Y`에서 DML/PLSQL → `SKIPPED_DML`

## 6. 성능 테스트
- 목표: 운영 허용 시간 내 분석 완료
- 측정 항목:
  - 전체 처리 시간
  - SQL당 평균 처리 시간
  - 실패율

## 7. 보안 테스트
- 민감 정보 노출 여부
- 오류 메시지 과다 노출 여부
- 최소 권한 원칙 위반 여부
- bind injection smoke PASS

## 8. 회귀 테스트 정책
- 변경 시 필수 재검증:
  - 설치 테스트 (ST_* / SP_*=0)
  - Source/Target 기능 테스트
  - **`examples/10_run_qa_plan.sh standard`** (로직 + **바인드 코퍼스** + merge + full_reg)
- 바인드/`ST_BIND_UTIL` 변경 시: `./10_run_qa_plan.sh bind` 또는 `./09_bind_corpus_qa.sh`
- 임계값/파라미터 변경 시 `compare_verdict` 일관성 점검

## 9. 테스트 인수 기준 (Release Gate)
- P0 결함 0건
- P1 결함은 우회 경로가 문서화되어야 함
- E2E 성공 + HTML/TEXT 리포트 생성
- `src/`에 `DBMS_SQLPA` 0건
- full_reg (랩): ALL CHECKS PASSED + Analyze 행 > 0
- **바인드 코퍼스 QA:** `09` ALL CHECKS PASSED (`MISSING_BIND=0`) — Plan standard에 포함

## 10. 문서 연결
- 목표/성공 지표: `docs/01-PRD.md`
- 기술/비기능 요구사항: `docs/02-TRD.md`
- 사용자 여정: `docs/03-User-Flow.md`
- 모듈 설계: `docs/04-SDD.md`
- 리포트 Decision: `docs/06-REPORT-KPI.md`
- 세션 맥락·작업 규칙: `AGENTS.md`
- 랩 실행: `examples/README.md` · `examples/10_run_qa_plan.sh`
