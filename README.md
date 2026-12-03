# SQL-TESTER — 사용자 가이드 (단일 문서)

**제품 버전: v0.1.2** · 변경 이력: [`CHANGELOG.md`](CHANGELOG.md) · 릴리즈 zip: 저장소 루트 `release/sql-tester_v0.1.2_*.zip` (`examples/build_release.sh`로 생성)

Oracle **SPA / RAT 라이선스 없이** Source ↔ Target SQL 성능을 비교합니다.
Oracle SPA Task·`DBMS_SQLPA`·RAT를 쓰지 않으며, 수집·이관·재생·비교는 제품 자체 절차입니다.
**Data Pump와 `scp -rp`는 사용자 절차입니다** (제품은 `DBMS_DATAPUMP`를 호출하지 않습니다).

**라이선스:** MIT ([`LICENSE`](LICENSE)) — 사용·수정·포크·재배포 자유 (MIT 조건 준수 시).
Oracle 및 관련 마크는 Oracle Corporation의 상표입니다. 이 프로젝트는 Oracle Corporation과 제휴하지 않으며, Oracle의 승인·보증을 받지 않습니다.

대상 독자: **DBA / 성능 엔지니어**. **이 문서 하나만으로 1회 설치·실행·판독**이 목표입니다.
(구 `HOW_TO_USE_SQL-TESTER.md`는 2026-08-19에 이 파일로 통합·삭제되었습니다.)

### 한눈에 보는 운영 흐름

```text
1. Source에서 SQL 수집     Cursor(V$SQL) 및/또는 AWR
2. 세트 정리               MERGE / ACCUMULATE
3. 스테이징 Pack           ST_PACK_TUNING_SET  (제품)
4. Target으로 전달         **사용자 절차:** expdp → scp -rp → impdp
                           동일망이면 DB Link 단축 가능
5. Target Unpack           ST_UNPACK_TUNING_SET  (제품)
6. 재생·비교               EXECUTE → ANALYZE(BUFFER) → REPORT
```

주기 Capture는 **cron / OS job / DBMS_SCHEDULER**로 `Capture → Merge → Pack`까지 돌리면 됩니다.
파일 이동(Data Pump · `scp -rp`)은 DBA가 합니다. 제품은 Data Pump를 호출하지 않습니다.

실행은 항상 **저장소 상대 경로**:

```bash
cd src/source_db    # 또는 shared / target_db
sqlplus <user>/<pass>@<connect_string> @<script.sql>
```

모든 예시의 `<password>`, `<source_connect>` 등은 각자 환경 값으로 치환하세요.
호스트 IP·OS 경로를 코드·문서에 하드코딩하지 마세요.

---

## 목차

- [0. 전제·금지·권한](#0-전제금지권한)
- [1. 최초 1회 — SYSTEM (양쪽 DB)](#1-최초-1회--system-양쪽-db)
- [2. 최초 1회 — SQLTESTER 설치](#2-최초-1회--sqltester-설치)
- [3. Source — Capture → Merge → Pack](#3-source--capture--merge--pack)
- [4. 이관은 사용자 절차 (expdp → scp → impdp)](#4-이관은-사용자-절차-expdp--scp--impdp)
- [5. Target — Unpack → Execute → Analyze → Report](#5-target--unpack--execute--analyze--report)
- [6. 결과 확인 쿼리](#6-결과-확인-쿼리)
- [7. 자동화 워크플로우 (선택)](#7-자동화-워크플로우-선택)
- [8. 운영 체크리스트](#8-운영-체크리스트)
- [9. 교차 서버 비교 — 무엇이 "나쁜 SQL"인가](#9-교차-서버-비교--무엇이-나쁜-sql인가)
- [10. 알려진 한계](#10-알려진-한계)
- [11. 트러블슈팅](#11-트러블슈팅)
- [12. 랩 검증 (고객 필수 아님)](#12-랩-검증-고객-필수-아님)
- [13. 디렉터리 구조·문서 지도](#13-디렉터리-구조문서-지도)
- [라이선스](#라이선스)

---

## 0. 전제·금지·권한

| 항목 | 내용 |
|------|------|
| 제품 | SQL-TESTER **v0.1.2** |
| 금지 | `DBMS_SQLPA` / Oracle SPA Task / RAT 호출 |
| 계정 | `SQLTESTER` |
| Tablespace | `ST_DATA`, `ST_IDX` |
| Directory 객체 | `ST_EXPORT_DIR` / `ST_IMPORT_DIR` / `ST_REPORT_DIR` (Directory는 ST_*만) |
| 필수 권한 | `CREATE SESSION`, 자기 스키마 DDL, `UTL_FILE`, Directory READ/WRITE |
| 권장 권한 | `SELECT ANY DICTIONARY` (또는 `V$`/`DBA_HIST_*` 개별 GRANT), DBA 롤(랩) |
| Oracle 팩 라이선스 | Cursor 캡처·Execute·Analyze·Report — 팩 불필요. **AWR 캡처는 Diagnostics Pack 필요** (EE, §3.2) |

클라이언트에 Oracle Client가 있으면:

```bash
export PATH="${ORACLE_CLIENT_HOME}:$PATH"
export LD_LIBRARY_PATH="${ORACLE_CLIENT_HOME}:$LD_LIBRARY_PATH"
```

**교차 서버 전제**: Source≠Target 하드웨어가 일반적입니다.
→ 1차 판정은 **BUFFER(logical I/O)** + **plan 변경**. Elapsed/CPU만으로 "개선" 판정하지 마세요 (§9).

---

## 1. 최초 1회 — SYSTEM (양쪽 DB)

```bash
cd src/shared
sqlplus system/<password>@<source_connect> @00_create_sqltester_user.sql
sqlplus system/<password>@<target_connect> @00_create_sqltester_user.sql
```

프롬프트:

1. **SQLTESTER password** — 필수(기본값 없음)
2. **OS path for ST_* Directory** — **그 DB 서버**의 oracle OS 사용자가 쓸 경로 (클라이언트 PC 경로 아님). 예: `/u01/sqltester`

스크립트가 하는 일(요약): `ST_DATA`/`ST_IDX` 테이블스페이스 생성, `SQLTESTER` 유저, `ST_EXPORT_DIR`/`ST_IMPORT_DIR`/`ST_REPORT_DIR` Directory.

---

## 2. 최초 1회 — SQLTESTER 설치

```bash
cd src/source_db
sqlplus sqltester/<password>@<source_connect> @01_install_source.sql

cd ../target_db
sqlplus sqltester/<password>@<target_connect> @01_install_target.sql
```

설치 산출물:

| 위치 | 객체 |
|------|------|
| 공통 | `TBL_TUNING_SET`, `TBL_BIND_VARIABLES`, `TBL_ST_ANALYSIS`, `TBL_EXECUTION_ERROR`, sequences, **`PLAN_TABLE`** (EXPLAIN/Q 모드용), **`ST_BIND_UTIL`** (패키지), **`ST_PACK_TUNING_SET`**/**`ST_UNPACK_TUNING_SET`**, 스테이징 `TBL_ST_STG_SQL`/`TBL_ST_STG_BIND` |
| Source | `ST_CAPTURE_QUERY_STATS`, `ST_CAPTURE_AWR_STATS`, `ST_MERGE_TUNING_SET`, `ST_CLONE_TUNING_SET` |
| Target | `ST_CLONE_TUNING_SET`, `ST_EXECUTE_TUNING_SET`, `ST_ANALYZE_PERFORMANCE`, `ST_GENERATE_REPORT`, **`VW_ST_ANALYSIS_DETAIL`** (쿼리 추출 뷰, §5.5) |

검증:

```sql
SELECT object_name, status FROM user_objects
 WHERE object_type IN ('PROCEDURE','PACKAGE','VIEW') ORDER BY 1;
-- 모두 VALID

SELECT table_name FROM user_tables
 WHERE table_name IN ('TBL_TUNING_SET','PLAN_TABLE','TBL_ST_STG_SQL') ORDER BY 1;
```

기존 DB에 `COMPARE_VERDICT` 컬럼이 없으면 Analyze 첫 실행 시 자동 `ALTER` 됩니다.

---

## 3. Source — Capture → Merge → Pack

### 3.1 파라미터 요약 — Cursor (`ST_CAPTURE_QUERY_STATS`)

| 파라미터 | 기본 | 설명 |
|----------|------|------|
| `p_tuning_set_name` | DEFAULT_SET | 세트 이름 (`ST_*` 권장) |
| `p_days` | 1 | `last_active_time` 기간 |
| `p_min_elapsed_ms` | 100 | 최소 elapsed(ms) |
| `p_max_rows` | 1000 | 상한 |
| `p_include_schemas` | NULL | 콤마 스키마. NULL=제외 목록만 |
| `p_module_like` / `p_action_like` | NULL | `V$SQL.MODULE`/`ACTION` LIKE |
| `p_load_option` | MERGE | INSERT \| MERGE \| UPDATE |
| `p_update_option` | ACCUMULATE | REPLACE \| ACCUMULATE |

```sql
SET SERVEROUTPUT ON SIZE UNLIMITED
BEGIN
  ST_CAPTURE_QUERY_STATS(
    p_tuning_set_name => 'ST_SET_001',
    p_days            => 1,
    p_min_elapsed_ms  => 100,
    p_max_rows        => 1000,
    p_include_schemas => NULL,
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE',
    p_module_like     => NULL,
    p_action_like     => NULL
  );
END;
/
```

Cursor Capture는 DML·SELECT·MERGE 외에 **PL/SQL block(47)·CALL(170)** 도 캡처합니다
(프로시저 호출 재생은 `p_select_only`가 제어 — §5.2).

Capture 종료 시 **Bind health** 요약이 출력됩니다 (v0.1.1).

| 상태 | 의미 |
|------|------|
| `NONE` | SQL에 `:bind` 없음 |
| `COMPLETE` | distinct 바인드 이름 ≤ 저장된 값 |
| `PARTIAL` | 일부만 캡처 (WHERE/HAVING 샘플링 한계일 수 있음) |
| `MISSING` | 플레이스홀더는 있는데 값이 0건 — Execute 때 `MISSING_BIND` |

값은 `VALUE_ANYDATA`를 우선하고, DATE는 `YYYY-MM-DD HH24:MI:SS`로 저장합니다. Oracle `value_string`의 `MM/DD/YYYY HH24:MI:SS`도 Execute에서 파싱합니다.

수동 재계산:

```sql
BEGIN ST_BIND_UTIL.refresh_health('ST_SET_001'); END;
/
```

### 3.2 AWR (`ST_CAPTURE_AWR_STATS`)

Tuning Pack / `DBMS_SQLTUNE` **없이** `DBA_HIST_SQLSTAT`·`SQLTEXT`·`SQLBIND` 사용.

> **라이선스 고지:** `DBA_HIST_*`(AWR) 조회는 Oracle **Diagnostics Pack** 라이선스(Enterprise Edition)가 필요합니다.
> 팩 라이선스가 없는 환경은 §3.1 커서 캡처(V$ 기반 — 팩 불필요)만 사용하세요.

| 파라미터 | 설명 |
|----------|------|
| `p_begin_snap` / `p_end_snap` | 스냅 구간. NULL이면 `p_days`로 추정 |
| `p_module_like` / `p_action_like` | AWR module/action 필터 |
| load/update | Cursor와 동일 (MERGE+ACCUMULATE로 Cursor와 **같은 세트**에 합칠 수 있음) |

```sql
SELECT snap_id, begin_interval_time
  FROM dba_hist_snapshot
 WHERE dbid = (SELECT dbid FROM v$database)
 ORDER BY snap_id DESC FETCH FIRST 10 ROWS ONLY;

BEGIN
  ST_CAPTURE_AWR_STATS(
    p_tuning_set_name => 'ST_SET_001',  -- Cursor와 동일 이름 가능
    p_begin_snap      => NULL,
    p_end_snap        => NULL,
    p_days            => 1,
    p_min_elapsed_ms  => 100,
    p_max_rows        => 1000,
    p_load_option     => 'MERGE',
    p_update_option   => 'ACCUMULATE',
    p_module_like     => NULL,
    p_action_like     => NULL
  );
END;
/
```

### 3.3 MERGE

```sql
BEGIN
  ST_MERGE_TUNING_SET(p_tuning_set_name => 'ST_SET_001');
END;
/
```

### 3.4 PACK (스테이징 — 제품)

`ST_PACK_TUNING_SET`은 세트를 스테이징 테이블로 옮깁니다. **이관(Data Pump·`scp -rp`)은 사용자가 합니다.**

```sql
BEGIN
  ST_PACK_TUNING_SET(
    p_tuning_set_name => 'ST_SET_001',
    p_exclusive       => 'Y'   -- 스테이징을 이 세트만 담음 → expdp에 query= 불필요
  );
END;
/
```

스테이징 테이블: `TBL_ST_STG_SQL`, `TBL_ST_STG_BIND` (CLOB SQL + 바인드 동봉).

### 3.5 (선택) Clone

```sql
BEGIN
  ST_CLONE_TUNING_SET('ST_SET_001', 'ST_SET_001_COPY', 'N');  -- N=SOURCE만
END;
/
```

---

## 4. 이관은 사용자 절차 (expdp → scp → impdp)

§3.4의 스테이징 테이블을 Data Pump로 옮깁니다. **제품은 파일을 전송하지 않습니다.**

```bash
# Source DB 서버
expdp sqltester/<password>@<source> \
  directory=ST_EXPORT_DIR dumpfile=st_set_001.dmp logfile=st_set_001_exp.log \
  tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND

scp -rp <source_dir_os_path>/st_set_001.dmp <target_host>:<target_dir_os_path>/

# Target DB 서버
impdp sqltester/<password>@<target> \
  directory=ST_IMPORT_DIR dumpfile=st_set_001.dmp logfile=st_set_001_imp.log \
  tables=TBL_ST_STG_SQL,TBL_ST_STG_BIND table_exists_action=truncate
```

> ⚠️ `table_exists_action`은 **반드시 `truncate`**. `replace`는 스테이징 테이블을 DROP/재생성해서
> 이를 참조하는 `ST_PACK_TUNING_SET` / `ST_UNPACK_TUNING_SET`이 **INVALID**가 됩니다
> (랩 QA 실증, 2026-08-19). `replace`로 이미 넣었다면 `ALTER PROCEDURE ... COMPILE`로 복구하세요.

동일망이면 파일 대신 DB Link: `src/target_db/03_transfer_via_dblink.sql`.

---

## 5. Target — Unpack → Execute → Analyze → Report

### 5.1 Unpack (impdp 이후)

```sql
BEGIN
  ST_UNPACK_TUNING_SET(
    p_pack_name       => 'ST_SET_001',
    p_tuning_set_name => 'ST_SET_001',
    p_import_mode     => 'REPLACE'
  );
END;
/
```

### 5.2 Execute — `ST_EXECUTE_TUNING_SET`

| 파라미터 | 기본 | 설명 |
|----------|------|------|
| `p_timeout_sec` | 30 | wall-clock **per run** (EXECUTE 후·SELECT fetch) |
| `p_commit_interval` | 100 | 커밋 주기 |
| `p_select_only` | **Y** | Y=SELECT만 / N=DML·PL/SQL 포함 / Q=INSERT…SELECT는 SELECT 부분, 기타 DML→EXPLAIN |
| `p_exec_mode` | EXECUTE | EXECUTE \| EXPLAIN (plan만, `PLAN_TABLE` 필요) |
| `p_warm_runs` | **1** | 통계 **미반영** 선행 실행 (버퍼 워밍). `0`이면 바로 측정 |
| `p_measure_runs` | **1** | 측정 실행 횟수. 저장 메트릭은 **평균**. `executions` 컬럼 = 이 값 |

```sql
BEGIN
  ST_EXECUTE_TUNING_SET(
    p_tuning_set_name => 'ST_SET_001',
    p_timeout_sec     => 30,
    p_commit_interval => 100,
    p_select_only     => 'Y',
    p_exec_mode       => 'EXECUTE',
    p_warm_runs       => 1,
    p_measure_runs    => 1
  );
END;
/
```

각 SQL은 `warm + measure`회 실행됩니다. warm 구간 통계는 버리고, measure 구간만 평균해 TARGET 행에 넣습니다. `EXPLAIN` 모드에서는 warm/measure를 적용하지 않습니다.

**주의**: `p_select_only=N`이면 캡처된 INSERT/UPDATE/DELETE가 Target에서 실행됩니다. 프로덕션 직접 재생 금지.
실패는 전체 중단이 아니라 오류 분류 누적입니다 (`MISSING_BIND` / `HARNESS_SQL` / `UNSUPPORTED_DATATYPE` / `SKIPPED_DML` 등 — §6, §11).

### 5.3 Analyze — `ST_ANALYZE_PERFORMANCE`

| 파라미터 | 기본 | 설명 |
|----------|------|------|
| `p_compare_metric` | **BUFFER** | BUFFER\|ELAPSED\|CPU\|DISK — **교차 서버는 BUFFER** |
| `p_buffer_threshold` | 5 | buffer % 임계 |
| `p_metric_threshold` | NULL | primary 임계. NULL이면 buffer thr |
| `p_elapsed_threshold` | 0 | legacy ELAPSED 쌍용 |

```sql
BEGIN
  ST_ANALYZE_PERFORMANCE(
    p_tuning_set_name   => 'ST_SET_001',
    p_buffer_threshold  => 5,
    p_elapsed_threshold => 0,
    p_compare_metric    => 'BUFFER',
    p_metric_threshold  => 5
  );
END;
/
```

`compare_verdict` 값:

| Verdict | 의미 |
|---------|------|
| `PLAN_REGRESS` | plan 변경 + buffer↑ |
| `LIO_REGRESS` | buffer↑ (SQL 일량 증가) — **교차 서버 1차 신호** |
| `ENV_FASTER_WORSE_SQL` | elapsed/cpu↓ 이지만 buffer↑ — **빠른 서버에 가려진 나쁜 SQL** |
| `RUNTIME_REGRESS` | 선택 메트릭↑ |
| `IMPROVED` | 일량/메트릭 개선 |
| `PLAN_ONLY` | EXPLAIN trial — 런타임 판정 없음 |
| `UNCHANGED` / `PLAN_CHANGED` | 임계 내 |

### 5.4 Report

```sql
BEGIN
  ST_GENERATE_REPORT(
    p_tuning_set_name => 'ST_SET_001',
    p_report_format   => 'HTML',   -- 또는 TEXT
    p_directory       => 'ST_REPORT_DIR',
    p_filename        => 'st_report_001.html',
    p_top_n           => 20
  );
END;
/
```

리포트 파일은 **Target DB 서버**의 `ST_REPORT_DIR` OS 경로에 생성됩니다.
KPI 배지·Go/No-Go 기준: [`docs/06-REPORT-KPI.md`](docs/06-REPORT-KPI.md) — LIO/ENV/PLAN_REGRESS >0 → NO-GO.

### 5.5 쿼리 추출 — 리포트 없이 결과 조회 (운영 규모)

리포트는 Top-N 판독용입니다. 운영 규모(예: **120만 캡처 → 10만 plan 변경 →
그 중 2만 buffer get/exec 증가로 튜닝 검토**)에서는 쿼리로 대상을 추출합니다.

```bash
cd src/target_db
sqlplus sqltester/<password>@<target_connect> @04_st_result_queries.sql
# 프롬프트: 튜닝 세트명 / 실행당 버퍼 증가 임계%(기본 5) / Top N(기본 30)
```

추출 퍼널 (`vw_st_analysis_detail` — Target 설치 시 자동 생성):

```text
total_analyzed → plan_changed → tune_candidates (plan 변경 ∧ 실행당 버퍼↑)
```

핵심 쿼리(수동 실행 예):

```sql
-- 튜닝 검토 후보: plan_hash_value 변경 + 실행당 버퍼 증가
SELECT sql_id, source_plan_hash, target_plan_hash,
       source_buffer_per_exec, target_buffer_per_exec,
       buffer_per_exec_change_pct, compare_verdict
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = 'ST_SET_001'
   AND is_plan_changed = 'Y'
   AND buffer_per_exec_change_pct >= 5
 ORDER BY buffer_per_exec_change_pct DESC;
```

> **총량 vs 실행당**: `buffer_get_change_pct`는 총량, `buffer_per_exec_change_pct`는
> 실행당(buffer/exec) 기준입니다. 실행 횟수가 바뀌면 둘이 갈리므로
> 튜닝 검토는 **실행당** 지표로 합니다.

상세: [`docs/07-RESULT-QUERY-EXTRACTION.md`](docs/07-RESULT-QUERY-EXTRACTION.md) (Q1–Q13 카탈로그·`CONCLUSION|` Go/No-Go)

---

## 6. 결과 확인 쿼리

```sql
SELECT execution_context, NVL(execution_status,'NULL') status, COUNT(*) cnt
  FROM tbl_tuning_set
 WHERE tuning_set_name = 'ST_SET_001'
 GROUP BY execution_context, NVL(execution_status,'NULL');

SELECT compare_verdict, COUNT(*)
  FROM tbl_st_analysis
 WHERE tuning_set_name = 'ST_SET_001'
 GROUP BY compare_verdict
 ORDER BY 1;

SELECT error_type, COUNT(*) FROM tbl_execution_error
 WHERE tuning_set_name = 'ST_SET_001' GROUP BY error_type;
```

---

## 7. 자동화 워크플로우 (선택)

수동 호출 대신 워크플로우 스크립트로 한 번에 실행:

```bash
cd src/source_db
sqlplus sqltester/<password>@<source_connect> @02_run_source_workflow.sql

# 사용자: expdp TBL_ST_STG_* → scp -rp → impdp (§4)

cd ../target_db
sqlplus sqltester/<password>@<target_connect> @02_run_target_workflow.sql
```

프롬프트 기본 Directory = `ST_*`. Target workflow `select_only` 기본 **Y**.

---

## 8. 운영 체크리스트

```text
[ ] SYSTEM: 00_create_sqltester_user.sql (Source+Target)
[ ] SQLTESTER: install + PROCEDURE VALID + PLAN_TABLE + vw_st_analysis_detail
[ ] Capture (Cursor 및/또는 AWR) → Merge → ST_PACK_TUNING_SET
[ ] 사용자: expdp TBL_ST_STG_SQL,TBL_ST_STG_BIND → scp -rp → impdp (table_exists_action=truncate)
[ ] ST_UNPACK_TUNING_SET → Execute(Y) → Analyze(BUFFER) → Report
[ ] compare_verdict에 ENV_FASTER_WORSE_SQL / LIO_REGRESS 점검
[ ] 대규모면 쿼리 추출 (§5.5): plan 변경 ∧ 실행당 버퍼↑ 후보 건수 확인
```

---

## 9. 교차 서버 비교 — 무엇이 "나쁜 SQL"인가

다른 서버에서 **worse plan인데 Elapsed/CPU가 더 빠를 수 있습니다.**

| 신호 | 신뢰도 (교차 HW) | 용도 |
|------|------------------|------|
| **buffer_gets** | 높음 | SQL 일량 / plan 효율 **1차** |
| **plan_hash 변경** | 높음(구조) | 경로 변경 탐지 |
| **elapsed / cpu** | 낮음~중간 | 체감·CPU 예산 **보조**. 단독 합격 금지 |
| **disk_reads** | 낮음 | 캐시 상태에 민감 |

권장 Go/No-Go:

1. `LIO_REGRESS` / `PLAN_REGRESS` / `ENV_FASTER_WORSE_SQL` → 조사
2. Elapsed만 좋아지고 buffer도 좋아짐 → 개선으로 해석 가능
3. 동일 미러 장비에서는 `ELAPSED`/`CPU` primary 허용

(교차 서버 메트릭 근거 리서치는 `docs/research/`에 두지 않고 결론만 이 표에 반영합니다 — 2026-08-19 research 정리)

---

## 10. 알려진 한계

| 항목 | 상태 |
|------|------|
| `p_timeout_sec` | wall-clock 강제 (EXECUTE 후 + SELECT fetch). 단일 장시간 round-trip은 반환 후 판정 |
| DML 재생 | 기본 `p_select_only=Y`. `N`이면 INSERT/UPDATE/DELETE 실행 가능 |
| PL/SQL `BEGIN`/`CALL` | `Y`면 `SKIPPED_DML`, `N`이면 블록 자체 실행 (내부 SQL 개별 replay 아님) |
| LOB/LONG 바인드 | `UNSUPPORTED_DATATYPE` |
| 바인드 미수집 | `MISSING_BIND` |
| Elapsed/CPU 교차 HW | 하드웨어·캐시에 민감 — BUFFER+verdict 병행 |
| 긴 SQL 이관 | Pack 스테이징은 CLOB 전량 |
| 역할 | 선택: `src/shared/02_create_st_roles.sql` + `02b_grant_st_role_objects.sql` |

---

## 11. 트러블슈팅

| 증상 | 조치 |
|------|------|
| INVALID / V$ ORA-00942 | `GRANT SELECT ANY DICTIONARY` 후 재컴파일 |
| impdp 후 ST_PACK/UNPACK INVALID | `table_exists_action=replace`를 쓴 것 — `ALTER PROCEDURE ... COMPILE` 복구 후 다음부터 `truncate` (§4) |
| Pack/expdp 경로 | Directory = **DB 서버** OS 경로 (`ST_EXPORT_DIR` / `ST_IMPORT_DIR`). 제품은 Data Pump를 호출하지 않음 |
| AWR 0건 | 스냅·보존·`DBA_HIST_*` 권한 |
| EXPLAIN ORA-20948 | `PLAN_TABLE` (`01_create_tables`) |
| MISSING_BIND / UNSUPPORTED_DATATYPE / HARNESS_SQL | 분류 정상 — 세트 계속 |
| SKIPPED_DML | `p_select_only=Y` 정상 동작 |
| Analyze 0건 | SOURCE 유실 또는 TARGET SUCCESS/EXPLAIN 없음 |
| EXPLAIN 후 "전부 Improved" | EXPLAIN은 `PLAN_ONLY` — 런타임 개선 미산정 (EXPLAIN은 plan만) |
| Timeout | wall-clock; 단일 장시간 round-trip은 반환 후 판정 |
| ~1MB SQL | CLOB store/EXECUTE·Pack 스테이징 OK |
| Report Go/No-Go | `docs/06-REPORT-KPI.md` — LIO/ENV/PLAN_REGRESS >0 → NO-GO |
| Least-privilege roles | SYSTEM `@02_create_st_roles.sql` → SQLTESTER `@02b_grant_st_role_objects.sql` |
| PL/SQL·PROCEDURE | `BEGIN`/`CALL`은 `p_select_only=Y`면 `SKIPPED_DML`. `N`이면 호출 자체는 재생·계측 가능. **프로시저 내부 SQL**은 V$에 잡힌 개별 SQL을 Capture해야 세트 비교 가능 |
| `VW_ST_ANALYSIS_DETAIL` ORA-00942 | Target 재설치(`01_install_target`) 또는 `procedures/04_st_result_view.sql` 단독 실행 |
| 쿼리 추출 퍼널이 0건 | Analyze 미실행 또는 세트명 오타 — `tbl_st_analysis` 건수 먼저 확인 |
| 실행당/총량 버퍼 불일치 | 실행 횟수 변화 때문 — 튜닝 검토는 `buffer_per_exec_change_pct`(§5.5) 사용 |

---

## 12. 랩 검증 (고객 필수 아님)

> 고객/운영: charbench·SOE·`examples/` 불필요. 랩 전용 자산입니다.

```bash
cd examples
cp config_lab.env.example config_lab.env   # 최초 1회 편집
./06_logic_qa.sh          # 로직 QA: bind/verdict/select_only/타입/pack·datapump/AWR/리포트 의미 검증
./00_full_regression.sh   # 기능 회귀: cleanup→load→capture→execute→analyze + extras
./05_scale_regression.sh  # 스케일 코퍼스: STAPP 유저·대용량 SQL·프로시저·N=10만 퍼널 검증
# ./00_lab_e2e.sh         # charbench 워크로드 (장시간)
```

랩 상세: [`examples/README.md`](examples/README.md)

---

## 13. 디렉터리 구조·문서 지도

```text
(제품 루트 = 이 문서가 있는 디렉터리)
src/                 # shared/ · source_db/ · target_db/
examples/            # 랩 예제 (config_lab.env.*, 코퍼스, 회귀 스크립트) — 고객 필수 아님
docs/                # 01–08 SSOT (PRD·TRD·Flow·SDD·TDD·KPI·추출·Baseline)
LICENSE              # MIT

(저장소 루트 — 제품 디렉터리 밖)
release/             # 배포 zip (examples/build_release.sh 출력)
log/                 # 실행 로그 (gitignore, 릴리즈 제외)
../AGENTS.md         # 개발 SSOT
```

> 과거 `reference/` 트리는 삭제되었습니다. 과거 `lab/`·`transfer/`는 `examples/`·`log/`로 재구성되었습니다 (2026-08-19). 2026-12-03부터 제품 트리는 저장소 루트의 하위 `ORACLE-SQL-TESTER/`에 있다.

| 파일 | 용도 |
|------|------|
| **README.md (이 파일)** | **사용자 가이드 단일 문서 — 설치·실행·판독** |
| ../AGENTS.md | 단일 SSOT — 온보딩·세션 맥락·백로그 (개발·에이전트용, 저장소 루트) |
| CHANGELOG.md | 버전별 변경 이력 (v0.1.0–v0.1.2) |
| docs/03-User-Flow.md | 사용자 흐름도 |
| docs/06-REPORT-KPI.md | 리포트 KPI·배지·Go/No-Go·승인 훅 |
| docs/07-RESULT-QUERY-EXTRACTION.md | 쿼리 기반 결과 추출 (운영 규모) |
| docs/08-SQL-PLAN-BASELINE.md | Baseline 조회 범위 (생성/Evolve 비범위) |
| examples/README.md | 랩 설정 상세 |

---

## 버전

| 항목 | 값 |
|------|-----|
| **제품 버전** | **v0.1.2** |
| 라이선스 | MIT — [`LICENSE`](LICENSE) |
| 변경 이력 | [`CHANGELOG.md`](CHANGELOG.md) — 0.1.0 / 0.1.1 / 0.1.2 |
| 릴리즈 zip | `release/sql-tester_v0.1.2_yymmdd_hhmiss.zip` |
| 패키지 내 확인 | `VERSION`, `RELEASE_NOTES.md` |

문서·zip·`VERSION` 파일의 제품 버전은 모두 **v0.1.2**로 맞춥니다.
운영 비밀번호는 저장소에 커밋하지 마세요. `examples/config_lab.env`는 로컬 전용입니다.

---

## 라이선스

**MIT License** — 전문: [`LICENSE`](LICENSE). Copyright © 2026 Yeon Hong Min.

- 상업적·비상업적 사용, 수정, **포크**, 재배포가 자유입니다 (MIT 조건: 저작권·허가 고지 유지).
- 본 소프트웨어는 **보증 없이 "AS IS"**로 제공됩니다.
- Oracle 및 관련 마크는 Oracle Corporation의 상표입니다. 이 프로젝트는 Oracle Corporation과 제휴하지 않으며, Oracle의 승인·보증을 받지 않습니다.
- 실행 대상 Oracle Database의 라이선스는 사용자 책임입니다 — AWR 캡처(`ST_CAPTURE_AWR_STATS`)는 **Diagnostics Pack** 라이선스가 필요하고, 커서 캡처(`ST_CAPTURE_QUERY_STATS`, V$ 기반)는 팩이 필요 없습니다 (§3.2).
