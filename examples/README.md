# Lab 테스트 환경 (참고용)

> **이 폴더는 사내/로컬 랩 검증 전용입니다.**  
> 고객·운영에서는 `examples/`·charbench·SOE가 **필수가 아닙니다.**  
> 실사용: [`README.md`](../README.md) (구 HOW_TO 통합)

| 구분 | Lab (`examples/`) | 고객/운영 |
|------|--------------|-----------|
| 설정 | `config_lab.env` (예: `config_lab.env.example`) | 자체 접속 문자열 |
| 경로 | 스크립트는 **repo 상대경로**로 `@` 실행 | 동일 (`cd src/...`) |
| 워크로드 | charbench + SOE (선택) / **스케일 코퍼스 = STAPP** | 실제 앱 스키마 |
| Directory OS path | DB 서버상의 경로를 `config`/`ACCEPT`로 입력 | 사이트별 지정 |

**유저 역할 분리(스케일 코퍼스)**: 코퍼스 소유·워크로드 실행은 **`STAPP`**,
튜닝 세트 저장·분석은 **`SQLTESTER`**(DBA 저장소 역할). 기존 `APP` 스키마와
`SOE`는 다른 테스트 소유물이라 **건드리지 않는다.**

공식 SPA 랩 절차는 별도 프로젝트 README를 **참조만** 하세요 (이 repo에 절대경로로 박지 않음).

---

## 설정 (필수)

```bash
cd examples
cp config_lab.env.example config_lab.env
# 편집: ST_SRC, ST_TGT, CHARBENCH_HOME, ST_SRC_DBLINK_*, ST_DIR_OS_PATH ...
```

`CHARBENCH_HOME`은 Swingbench 설치 루트(그 아래 `bin/charbench` 존재).
절대/상대/`$HOME/...` 모두 가능 — **스크립트 코드에 호스트 경로를 하드코딩하지 마세요.**

스케일 코퍼스는 `config_lab.env`의 `STAPP_USER`·`STAPP_PASS`·`ST_SCALE_N`·`ST_SCALE_WL_ITER`(기본 1000→E2E ≥1만 SQL)·`ST_SCALE_MAX_ROWS`·`ST_SCALE_E2E_MIN` 사용.

---

## 회귀 / QA Plan (권장)

다음 세션·릴리즈 전 **한 줄:**

```bash
cd examples
./10_run_qa_plan.sh              # standard: 06 → 09(바인드 코퍼스) → 08 → 00
./10_run_qa_plan.sh bind         # 바인드만
./10_run_qa_plan.sh full         # + 07 FILE datapump + 05 scale (장시간)
```

상세 표: `docs/05-TDD.md` §4.6. 로그는 모두 `../log/`.

### 개별 스크립트

```bash
cd examples
./00_full_regression.sh      # 기능 회귀: cleanup→load→capture→execute→analyze→report + extras
./06_logic_qa.sh             # 로직 QA: bind/verdict/select_only/pack·datapump/AWR/리포트 (S0–S9)
./05_scale_regression.sh     # 스케일 코퍼스 회귀 (아래, §04c 바인드 청크 포함)
./07_corpus_datapump_qa.sh   # wipe both + Pack→scp→Unpack→warm Execute→sql_id gate (fail-fast)
./08_capture_merge_qa.sh     # Capture×2 + AWR → Merge → Target (건수 일치 + bind smoke)
./09_bind_corpus_qa.sh       # 바인드 코퍼스 규모 (기본 1000 SQL / 1400 binds, MISSING_BIND=0)
./10_run_qa_plan.sh          # ★ QA Plan 러너 (위 조합)
# 모든 로그는 ../log/ 만 (examples/ 아래 로그 금지)
```

### Bind corpus QA (`09_bind_corpus_qa.sh`)

| 단계 | 내용 |
|------|------|
| 01–02 | 세트 wipe · STAPP 테이블 확인 |
| 03 | `02c` 청크 워크로드 (5 shapes × `ST_BIND_WL_ITER`, 기본 200) + Capture `module=ST_BIND_CORPUS` |
| 04 | dblink 이관(SQL+bind) → EXECUTE — **SRC=SUCCESS**, **MISSING_BIND=0** |
| 05 | `05_bind_storage` unit |

환경: `ST_BIND_WL_ITER`(기본 200), `ST_BIND_MIN_SQL`(500), `ST_BIND_MIN_ROWS`(800). 로그: `log/bind_corpus_<stamp>/`.

### Capture×2 + AWR Merge QA (`08_capture_merge_qa.sh`)

| 단계 | 내용 |
|------|------|
| 00–02 | 재설치·CSV=0 · 세트/스테이징 wipe · STAPP 코퍼스 재로드 |
| 03–04 | SELECT 전용 워크로드 A + Cursor Capture#1 → 중복 포함 B + Capture#2 |
| 05–06 | AWR Capture(동일 세트 MERGE) → `ST_MERGE_TUNING_SET` (sql_id 1행) |
| 07 | dblink 이관(SQL+bind) → EXECUTE → ANALYZE — **SRC=XFER=SUCCESS=ANL** |
| 08–09 | bind unit 양쪽 + peek E2E (`MISSING_BIND=0`) |

로그: `log/merge_qa_<stamp>/`.

### 스케일 코퍼스 회귀 (`05_scale_regression.sh`)

운영 규모(120만 캡처 → 10만 plan 변경 → 2만 실행당 버퍼 증가)를 검증한다.
`examples/scale_corpus/` 하위 스크립트 + `vw_st_analysis_detail` 쿼리 추출을 사용.

| 단계 | 내용 |
|------|------|
| 01–03 | `STAPP` 유저·코퍼스 스키마(테이블·**사용자 프로시저**)·권한/시노님 (양쪽 DB) |
| 04 | 워크로드 — 소형 다양 쿼리 + 프로시저 호출(`BEGIN`/`CALL`) + **대용량 SQL**(≥512B·~1KB·~8KB·~30KB·~1MB) |
| 05 | `SQLTESTER`가 V$SQL 캡처 (`include STAPP`) |
| 06 | dblink 이관 → EXECUTE → ANALYZE → REPORT |
| 07 | 쿼리 기반 추출 퍼널 (E2E 세트) |
| 08–10 | 합성 스케일 세트(기본 N=10만, 결정적 버킷) → ANALYZE → **건수 대 건수** 검증 → 추출 |

```bash
ST_SCALE_N=1200000 ./05_scale_regression.sh   # 운영 최대치 재현 시도(장시간)
```

---

## 랩 E2E

```bash
cd examples
./00_lab_e2e.sh
```

개별:

```bash
./02_run_charbench.sh
sqlplus ... @01_cleanup_sqltester.sql
sqlplus ... @03_lab_capture_source.sql
# Target: 00_lab_e2e.sh 가 04 템플릿을 config로 치환해 실행
```

모든 `@` 파일은 `lab_common.sh`가 계산한 **프로젝트 루트 기준 상대 위치**를 사용합니다.
