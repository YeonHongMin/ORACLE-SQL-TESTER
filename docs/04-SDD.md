# SDD (Software Design Document)

## 1. 문서 목적
본 문서는 SQL-TESTER의 실행 구조를 설계 관점에서 정의한다.
구현 코드를 설명하는 문서가 아니라, 운영 가능한 구조와 모듈 경계를 명확히 하는 문서다.

## 2. 설계 범위
- Source DB 수집/내보내기 설계 (Cursor + AWR)
- Target DB 가져오기/실행/분석/리포트 설계
- `src` 내부 독립 구조(외부 경로 의존 없음)
- 네이밍: **ST_***

## 3. 상위 설계
```mermaid
graph TD
  A[src/source_db/01_install_source.sql] --> B[Source Procedures ST_*]
  B --> C[Capture Cursor/AWR + Merge + Clone? + Pack]
  C --> D[사용자 expdp + scp -rp + impdp]
  D --> E[src/target_db/01_install_target.sql]
  E --> F[Target Procedures ST_*]
  F --> G[Unpack + Execute + Analyze + Report HTML/TEXT]
```

랩 대안: Target에서 DB Link로 SOURCE 행 이관 후 동일 Execute→Analyze→Report.

## 4. 모듈 설계

### 4.1 Shared
- 경로: `src/shared/01_create_tables.sql`, `00_create_sqltester_user.sql`
- 책임: 공통 테이블/시퀀스/`PLAN_TABLE`, Directory(`ST_*_DIR`), SQLTESTER 유저
- 원칙: Source/Target에서 같은 데이터 모델 사용
- 분석 테이블: **`tbl_st_analysis`**

### 4.2 Source Module
- 경로:
  - `src/source_db/01_install_source.sql`
  - `src/source_db/02_run_source_workflow.sql`
  - `src/source_db/procedures/*`
- 책임:
  - Cursor cache 수집 (`ST_CAPTURE_QUERY_STATS`)
  - AWR 수집 (`ST_CAPTURE_AWR_STATS`) — schema / `p_module_like` / `p_action_like`
  - 튜닝셋 MERGE/`ACCUMULATE` (`ST_MERGE_TUNING_SET`)
  - 세트 clone (`ST_CLONE_TUNING_SET`)
  - Pack 스테이징 (`ST_PACK_TUNING_SET`) — CLOB SQL + 바인드. 제품은 Data Pump 미호출
- 인터페이스:
  - 입력: 튜닝셋 이름, 수집 기간, 임계값, load/update option
  - 출력: `TBL_ST_STG_SQL` / `TBL_ST_STG_BIND` (사용자 expdp)

### 4.3 Target Module
- 경로:
  - `src/target_db/01_install_target.sql`
  - `src/target_db/02_run_target_workflow.sql`
  - `src/target_db/procedures/*`
- 책임:
  - Unpack (`ST_UNPACK_TUNING_SET`) — 사용자 impdp 이후
  - SQL 재실행 (`ST_EXECUTE_TUNING_SET`)
    - `p_timeout_sec`, `p_select_only` Y\|N\|Q (**기본 Y**), `p_exec_mode` EXECUTE\|EXPLAIN
    - `p_warm_runs` (기본 1, 0..5) / `p_measure_runs` (기본 1, 1..9) — warm은 통계 미반영, measure는 평균 저장
  - 성능 비교 (`ST_ANALYZE_PERFORMANCE`)
    - `p_compare_metric` 기본 **BUFFER**, `compare_verdict`
  - 리포트 (`ST_GENERATE_REPORT`) HTML\|TEXT
  - clone (`ST_CLONE_TUNING_SET`)
- 인터페이스:
  - 입력: pack_name / import mode, timeout/commit, select_only, exec_mode, 임계값, compare_metric
  - 출력: `tbl_st_analysis`, `tbl_execution_error`, 리포트 파일

### 4.4 파일 번호 (procedures/)

폴더 안에서 **파이프라인 순·연속 번호**. `b` 접미는 쓰지 않는다. 객체명 `ST_*`와 파일 번호는 별개다.
상위 `01_install_*.sql` / `02_run_*_workflow.sql` 은 설치·워크플로 스크립트이며 procedures 번호와 겹치지 않는다.

| Source `procedures/` | 단계 |
|----------------------|------|
| `01_st_capture_query_stats.sql` | Cursor 수집 |
| `02_st_capture_awr_stats.sql` | AWR 수집 |
| `03_st_merge_tuning_set.sql` | MERGE |
| `04_st_clone_tuning_set.sql` | Clone (선택) |

Pack/Unpack은 `src/shared/05_st_pack_unpack.sql` (양쪽에 설치).

| Target `procedures/` | 단계 |
|----------------------|------|
| `01_st_execute_tuning_set.sql` | Execute |
| `02_st_analyze_performance.sql` | Analyze |
| `03_st_generate_report.sql` | Report |
| `04_st_result_view.sql` | `vw_st_analysis_detail` |
| `05_st_clone_tuning_set.sql` | Clone (선택) |

쿼리 추출 스크립트는 procedures가 아니라 `src/target_db/04_st_result_queries.sql`.

## 5. 데이터 흐름 설계
1. Source에서 튜닝셋 생성 (Cursor 및/또는 AWR)
2. (선택) Clone으로 실험 세트 분리
3. Source에서 `ST_PACK_TUNING_SET` 후 **사용자가** expdp/`scp -rp`/impdp **또는** 랩 DB Link 이관
4. Target에서 `ST_UNPACK_TUNING_SET`
5. Target에서 Execute (`select_only`/`exec_mode` 정책)
6. Analyze (BUFFER + verdict) → HTML/TEXT Report

## 6. 오류 처리 설계
- 실행 단위 오류는 전체 중단 대신 `tbl_execution_error`에 누적
- 유형 예: `MISSING_BIND`, `UNSUPPORTED_DATATYPE`, `HARNESS_SQL`, `SKIPPED_DML`, `DATA_ERROR`, …
- 튜닝셋 단위 재실행 가능
- 디렉터리/권한 오류는 즉시 실패 처리 후 원인 메시지 반환

## 7. 운영 설계 원칙
- 모듈 경계: 수집/실행/분석/리포트 분리
- 변경 안정성: install script는 내부 상대경로(`@@`)만 참조
- 추적성: 실패 SQL 및 오류 코드 별도 보존
- 교차 호스트: Elapsed/CPU만으로 합격 금지

## 8. 문서 연결
- 요구사항 기준: `docs/01-PRD.md`, `docs/02-TRD.md`
- 흐름 기준: `docs/03-User-Flow.md`
- 검증 전략: `docs/05-TDD.md`
- 작업 규칙·백로그: `AGENTS.md`
- 버전 이력: `CHANGELOG.md`
- 런북: `README.md`
