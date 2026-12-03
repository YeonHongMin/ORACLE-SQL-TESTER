# SQL-TESTER Scale Corpus (LAB ONLY)

운영 규모 검증을 위한 코퍼스. 실행은 `examples/05_scale_regression.sh` (이 파일들은 그 하위 스크립트).

## 토폴로지 (운영과 동일 역할 분리)

| 유저 | 역할 |
|------|------|
| **STAPP** | 코퍼스 소유자 — 워크로드 테이블·데이터·**사용자 프로시저**·대용량 SQL |
| **SQLTESTER** | 튜닝 세트 저장소(DBA) — 캡처·저장·분석·리포트. 워크로드 데이터 미소유 |

> 기존 `APP` 스키마와 `SOE`는 다른 용도의 소유물이므로 **건드리지 않는다.**

## 코퍼스 구성

공개 GitHub/TPC 코퍼스는 **Oracle SQL+프로시저 수천 개를 한 스키마로 주지 않는다** (TPC-DS 99 템플릿, JOB 113, Spider 5.6k는 SQLite, PL/SQL 예제는 수십 개).  
그래서 STAPP에 **원본 생성 코퍼스**를 둔다. TPC 쿼리 원문은 복사하지 않는다.

- 소형 다양 쿼리 **20종** × N (리터럴 변형 → 개별 sql_id) — 기본 N=1000 → ≥2만 캡처
- **바인드 코퍼스** (`02c_stapp_bind_workload.sql`) — 5 shapes × N (`EXECUTE IMMEDIATE … USING`, NUMBER/DATE/VARCHAR2). 기본 N=200 → **1000 SQL / ~1400 bind 행**. 마커 `ST_BC_*`. QA: `examples/09_bind_corpus_qa.sh`
- **사용자 프로시저 객체 1002개** — `p_touch_orders`, `p_price_check` + 생성 `p_stapp_0001`…`p_stapp_1000`
- **프로시저 호출 4형태** × N — named BEGIN/CALL + generated BEGIN/CALL
- **대용량 SQL** — ≥512B, ~1KB×3, ~8KB×2, ~30KB(>20k 사이드카 라인), ~1MB
- 합성 스케일 세트 — 결정적 버킷 비율로 N행(기본 100,000) 직접 생성

## 합성 버킷 (운영 사례 매핑)

운영: 120만 캡처 → 10만 plan_hash_value 변경 → 그 중 2만 buffer get/exec 증가.

| 버킷 | 비율(기본) | 의미 |
|------|-----------|------|
| A | 2% (=plan 10% × per-exec 20%) | plan 변경 + 실행당 버퍼 증가 = **튜닝 검토 후보** |
| B | 8% | plan 변경만 |
| C | 5% | plan 동일, 실행당 버퍼 증가 (LIO 계열) |
| D | 10% | 개선 |
| P | 5% | 프로시저 호출 형태(중립) |
| E | 70% | 변화 없음 |

`05_scale_verify.sql`이 `ST_ANALYZE_PERFORMANCE` 실행 후
`vw_st_analysis_detail` 퍼널을 **건수 대 건수**로 검증한다.

## 실행

```bash
cd examples
./05_scale_regression.sh          # config_lab.env의 ST_SCALE_N 사용
ST_SCALE_N=1200000 ./05_scale_regression.sh   # 운영 최대 규모 재현 시도
```

환경 변수: `STAPP_USER`, `STAPP_PASS`, `ST_SCALE_N`, `ST_SCALE_WL_ITER`(기본 1000),
`ST_SCALE_MAX_ROWS`(기본 30000), `ST_SCALE_E2E_MIN`(기본 20000), `ST_SCALE_WL_CHUNK`(기본 100 — 청크마다 Capture해 V$SQL 축출을 피함),
`ST_SCALE_E2E_PROC_MIN`(기본 1000), `ST_SCALE_PROC_OBJ_MIN`(기본 1000).

## 규모 가이드

| N | 용도 | 비고 |
|---|------|------|
| 100,000 | 기본 회귀 | analyze row-loop 수 분 내 |
| 1,200,000 | 운영 최대치 재현 | ST_ANALYZE_PERFORMANCE row-loop — 장시간(수십 분) 소요 가능, 배치 시간 확보 |

청소: `01_cleanup_sqltester.sql`에서 `YES` 대신 세트명(`ST_SCALE_SYNTH` / `ST_SCALE_E2E`) 입력.
