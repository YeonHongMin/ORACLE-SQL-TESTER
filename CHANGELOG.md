# Changelog

SQL-TESTER 버전별 변경 이력. **현재 제품 버전: v0.1.2** (미릴리즈 포함).

형식: [Keep a Changelog](https://keepachangelog.com/). 0.x는 시맨틱 버전의 사전 1.0 구간이다.

---

## [0.1.2] — 2026-08-19

Pack/Unpack 이관 + 로직 QA + 문서·절차 정리. **현재 제품 버전 (미릴리즈).**

### Added
- `ST_PACK_TUNING_SET` / `ST_UNPACK_TUNING_SET` — 스테이징 `TBL_ST_STG_SQL` / `TBL_ST_STG_BIND`. Data Pump·`scp -rp`는 사용자 절차 (`DBMS_DATAPUMP` 미호출)
- 로직 QA `examples/06_logic_qa.sh` S0–S9 (bind / verdict / select_only / 타입 / pack 라운드트립 / AWR / 리포트 / datapump)
- `ST_EXECUTE_TUNING_SET` `p_warm_runs` / `p_measure_runs` — 버퍼 워밍(통계 미반영) 후 측정 평균; QA `tests/14` (logic S4b)
- 본 파일 `CHANGELOG.md`
- MIT License (`LICENSE`) — 사용·수정·포크·재배포 MIT 조건 하 자유. README 라이선스 섹션 + Oracle 비제휴 고지 + AWR Diagnostics Pack 고지

### Changed
- 이관 경로를 Pack + 사용자 expdp/`scp -rp`/impdp로 고정
- `lab/` → `examples/`, `transfer/` → `log/`
- 사용자 가이드를 `README.md` 하나로 통합 (구 HOW_TO 삭제). 개발 SSOT는 `AGENTS.md` (구 CLAUDE.md 삭제)
- `docs/`를 **01–08**로 재번호
- Source/Target `procedures/` 파일 번호를 파이프라인 순으로 재부여 (`02b`/`03b` 제거). **프로시저 객체명 `ST_*`는 불변**
- 디렉터리 재구성 (2026-12-03): 제품 트리를 저장소 루트 하위 `ORACLE-SQL-TESTER/`로 이동. `.git/`·`release/`·`log/`는 루트 유지, `build_release.sh`는 `../release/`로 zip 출력

### Removed
- `ST_EXPORT_TUNING_SET` / `ST_IMPORT_TUNING_SET` (CSV 이관) 및 `st_pack_export.sh`
- 제품·문서에서 CSV 이관 경로 전부 (이력은 이 CHANGELOG만)

### Fixed
- 사용자 impdp는 `table_exists_action=TRUNCATE` 필수 — `REPLACE`는 스테이징 drop/recreate로 `ST_PACK`/`ST_UNPACK` INVALID

### Evidence
- logic QA `log/qa_20260819_092043` + full_reg `log/full_reg_20260819_092320` — ALL CHECKS PASSED
- datapump S9: network_link + impdp 후 Pack/Unpack VALID

---

## [0.1.1] — 2026-08-18

Bind 저장 품질.

### Added
- 패키지 `ST_BIND_UTIL` — `VALUE_ANYDATA` 우선, DATE 캐노니컬 `YYYY-MM-DD HH24:MI:SS`
- Capture bind health `NONE|MISSING|PARTIAL|COMPLETE`
- Clone이 `bind_capture_*` 컬럼 복사

### Evidence
- bind unit 양쪽 11/11 · E2E `log/bind_e2e_20260819_011749`
- full_reg `log/full_reg_20260818_223752`

---

## [0.1.0] — 2026-08-17

MVP. Source 수집 → Target 재생·비교·리포트.

### Added
- `ST_*` 프로시저 체인: Capture(Cursor/AWR) → Merge → Clone → Execute → Analyze(BUFFER) → Report(HTML/TEXT)
- 역할 `ST_ADMIN` / `ST_OPERATOR` / `ST_REVIEWER`
- 쿼리 추출 `vw_st_analysis_detail` + Q1–Q13, Go/No-Go Decision
- 스케일 코퍼스 `examples/scale_corpus/` (STAPP, N=10만)
- 전체 회귀 `examples/00_full_regression.sh`
- Plan Baseline **조회만** (`ST_LIST_PLAN_BASELINES`)

### Notes
- Oracle SPA / `DBMS_SQLPA` / RAT 미사용
- 교차 호스트 1차 메트릭은 BUFFER. EXPLAIN은 `PLAN_ONLY` (거짓 CPU IMPROVED 방지)

### Evidence
- scale `log/scale_20260817_230859` + full_reg `log/full_reg_20260817_231731`
