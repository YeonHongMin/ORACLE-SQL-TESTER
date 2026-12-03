# SQL Plan Baseline — SQL-TESTER 범위

## 제품 결정

| 범위 | 내용 |
|------|------|
| **In** | 조회 헬퍼 `ST_LIST_PLAN_BASELINES` — 튜닝셋 `sql_id` ↔ `DBA_SQL_PLAN_BASELINES` |
| **Out** | Baseline **생성·Evolve·Enable·Fix·Drop** (`DBMS_SPM`) — 사이트/Tuning Pack 정책 |

Plan control 전체를 대체하지 않는다. SQL-TESTER 핵심은 Capture→Execute→Analyze(BUFFER)→Report.

## 사용

```bash
cd src/shared
sqlplus sqltester/<pass>@<db> @03_st_list_plan_baselines.sql
```

```sql
BEGIN
  ST_LIST_PLAN_BASELINES(p_tuning_set_name => 'ST_SET_001');
END;
/
```

권한: `GRANT SELECT ON DBA_SQL_PLAN_BASELINES TO SQLTESTER;` (+ `V$SQL` 조회).  
조인: `V$SQL.exact_matching_signature` ↔ `DBA_SQL_PLAN_BASELINES.signature`  
(구버전 뷰에 `SQL_ID` 컬럼이 없어도 동작. SQL이 V$에서 aged-out이면 0건일 수 있음.)

## 운영 권장

1. SQL-TESTER로 회귀 SQL(`LIO_REGRESS` / `PLAN_REGRESS`) 식별  
2. 필요 시 DBA가 **별도**로 `DBMS_SPM` / EM으로 baseline 관리  
3. 본 제품 워크플로에 SPM API를 넣지 말 것 (라이선스·권한 경계)

install에 강제 포함하지 않음 — 선택 `@03_st_list_plan_baselines.sql`.
