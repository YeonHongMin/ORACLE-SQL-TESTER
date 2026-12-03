# SQL-TESTER Report KPI · Decision · Approval

**SSOT** for visual / Go-NoGo labels in `ST_GENERATE_REPORT` (HTML + TEXT),
and for site-side alert/approval hooks. MVP has no messenger integration.

## 1. Decision strip (first viewport)

| Decision | Condition |
|----------|-----------|
| **NO-GO** | `LIO_REGRESS` + `ENV_FASTER_WORSE_SQL` + `PLAN_REGRESS` count **> 0** |
| **REVIEW** | else if any `is_performance_regress='Y'` |
| **GO** | else |

Primary compare metric: **BUFFER** (logical I/O). Elapsed/CPU are auxiliary.

## 2. Badge classes (`compare_verdict`)

| Verdict | CSS class | Priority |
|---------|-----------|----------|
| `LIO_REGRESS` | `badge-danger` | P0 |
| `PLAN_REGRESS` | `badge-danger` | P0 |
| `RUNTIME_REGRESS` | `badge-danger` | P0 |
| `ENV_FASTER_WORSE_SQL` | `badge-danger` | P0 |
| `PLAN_CHANGED` | `badge-warning` | P1 |
| `PLAN_ONLY` | `badge-info` | P2 (EXPLAIN — not a runtime win) |
| `IMPROVED` | `badge-success` | OK |
| `UNCHANGED` / other | `badge-neutral` | — |

Colors (HTML): danger `#ffcdd2`/`#b71c1c`, warning `#fff9c4`/`#f57f17`, info `#bbdefb`/`#0d47a1`, success `#c8e6c9`/`#1b5e20`, neutral `#eceff1`/`#455a64`.

## 3. KPI cards (executive summary)

Required cards (in order): Source Queries · Executed Successfully · Execution Failed · **LIO_REGRESS** · **ENV_FASTER_WORSE_SQL** · **PLAN_REGRESS** · Plan Changed · PLAN_ONLY · IMPROVED.

## 4. TEXT report

Must print Decision line + verdict KPI counts before the detail table.

## 5. Analyze 후 트리거·승인 (사이트 훅)

자동화 훅이 필요하면 사이트 스케줄러가 아래 기준을 소비한다. 빌트인 Slack/Teams/email은 없다.

| 심각도 | 조건 | 권장 행동 |
|--------|------|-----------|
| P0 | `compare_verdict IN ('LIO_REGRESS','PLAN_REGRESS','ENV_FASTER_WORSE_SQL')` 건수 ≥ 1 | **NO-GO** · 배포 차단 · DBA_ADMIN 승인 필수 |
| P1 | `is_performance_regress='Y'` 기타 | **REVIEW** · 성능 엔지니어 코멘트 후 진행 |
| P2 | `PLAN_CHANGED` only / `PLAN_ONLY` | 기록 · 선택 검토 |
| Info | `IMPROVED` / `UNCHANGED` | 리포트 보관 |

승인 단계 (권장):

1. `ST_OPERATOR` — Execute + Analyze + Report 생성
2. `ST_REVIEWER` — 리포트 판독 · P1 코멘트
3. `ST_ADMIN` / `DBA_ADMIN` — P0 시 Go/No-Go 서명 (티켓/메일/변경관리)

역할 GRANT: `src/shared/02_create_st_roles.sql` + `02b_grant_st_role_objects.sql`.

외부 연동 페이로드 예시:

```text
tuning_set=ST_SET_001
decision=NO-GO
lio_regress=3
env_faster_worse_sql=1
plan_regress=0
report=ST_REPORT_DIR/st_set_001_report.html
```

머신 리드 라인은 `docs/07-RESULT-QUERY-EXTRACTION.md` Q1 `FUNNEL|` · Q13 `CONCLUSION|` 을 쓴다.

```sql
SELECT compare_verdict, COUNT(*) cnt
  FROM tbl_st_analysis
 WHERE tuning_set_name = :ts
 GROUP BY compare_verdict
 ORDER BY 2 DESC;
```

Non-goals: Slack/Teams/email 빌트인 전송, 워크플로 엔진·결재 UI.
사이트에서 cron + mailx/`DBMS_SCHEDULER`로 위 쿼리를 감싸면 충분하다.

## 6. Change control

Changing badge mapping or Go/No-Go rules requires updating this file + `03_st_generate_report.sql` + README §9 together.
