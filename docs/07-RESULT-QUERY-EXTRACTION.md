# SQL-TESTER 결과 쿼리 추출 (Query-based Result Extraction)

**SSOT** — 리포트(HTML/TEXT)와 별도로 SQL-TESTER 결과를 **쿼리**로 추출하는 절차.
관련 객체: `vw_st_analysis_detail`(Target 설치 시 생성), `src/target_db/04_st_result_queries.sql`.

---

## 1. 왜 쿼리 추출이 필요한가

HTML 리포트는 Top-N 중심의 **판독용**이다. 운영 규모에서는 리포트만으로
튜닝 검토 대상을 추리기 어렵다.

**운영 사례**: 120만 건 캡처 → **10만 건** `plan_hash_value` 변경 →
그 중 **2만 건**은 buffer get/exec(실행당 버퍼) 증가 → **튜닝 여부 검토 필요**.

리포트의 Go/No-Go·알림 정책(`docs/06-REPORT-KPI.md`)과
**동일 기준**을 쿼리로 직접 뽑아 사이트 스케줄러/티켓 시스템이 소비한다.

---

## 2. 추출 퍼널

```text
total_analyzed ──► plan_changed ──► tune_candidates
                       │              (plan 변경 ∧ 실행당 버퍼 증가 ≥ 임계)
                       ▼
                 perexec_up 전체 (plan 무관, 실행당 버퍼 증가 ≥ 임계)
```

| 단계 | 정의 | 운영 사례 |
|------|------|-----------|
| total_analyzed | SOURCE↔TARGET 비교 완료 건수 | 1,200,000 |
| plan_changed | `is_plan_changed='Y'` | ~100,000 |
| tune_candidates | plan 변경 ∧ `buffer_per_exec_change_pct ≥ 임계` | ~20,000 |

**중요**: 총량 버퍼(`buffer_get_change_pct`)와 **실행당** 버퍼
(`buffer_per_exec_change_pct`)는 다르다. 실행 횟수가 달라지면 총량은 줄어도
실행당 일량이 늘 수 있다 — 튜닝 검토는 **실행당** 지표로 한다.

---

## 3. 객체

| 객체 | 역할 |
|------|------|
| `vw_st_analysis_detail` | `tbl_st_analysis` + SOURCE/TARGET `tbl_tuning_set` 조인. 실행 횟수·실행당 버퍼·변화율 노출. **조회 전용** |
| `src/target_db/04_st_result_queries.sql` | 퍼널 요약·verdict 분포·튜닝 후보·plan 변경 목록·오류 분포 쿼리 모음 |

뷰 주요 컬럼:

| 컬럼 | 의미 |
|------|------|
| `source_executions` / `target_executions` | 실행 횟수 |
| `source_buffer_per_exec` / `target_buffer_per_exec` | 실행당 버퍼 |
| `buffer_per_exec_change_pct` | 실행당 버퍼 변화율(%) — 양수=회귀 |
| `buffer_get_change_pct` | 총량 버퍼 변화율(%) — `ST_ANALYZE_PERFORMANCE` 산출 |

---

## 4. 실행 절차

```bash
cd src/target_db
sqlplus sqltester/<password>@<target_connect> @04_st_result_queries.sql
# 프롬프트: 튜닝 세트명 / 임계 %(기본 5) / Top N(기본 30)
```

출력 구성:

1. **Q1 퍼널 요약** — 머신 리드 라인 `FUNNEL|<set>|total|plan_changed|perexec_up|both|regress` + 판독 테이블
2. **Q2 verdict 분포** — 리포트 KPI와 동일 기준
3. **Q3 튜닝 검토 후보** — plan 변경 ∧ 실행당 버퍼 증가 (운영 사례의 "2만 건" 버킷)
4. **Q4 plan 동일 + 실행당 버퍼 증가** — 일량/인덱스/데이터 변화 신호
5. **Q5 plan 변경 워치리스트**
6. **Q6 실행 오류 분포**
7. **Q7 튜닝 우선순위 TOP** — 비율이 아닌 **절대 버퍼 증가량**(영향량) 순
8. **Q8 이중 회귀** — 경과 시간·버퍼 동시 증가 (체감+일량 모두 악화)
9. **Q9 개선 TOP** — 개선 확인(역회귀 검토)
10. **Q10 실행 횟수 변동** — 워크로드 형태 변화 신호
11. **Q11 후보 SQL 원문** — 튜닝 후보의 SOURCE SQL 본문(선두 100자)
12. **Q12 세트 개요 대시보드** — 전 세트 분석 건수·회귀 수
13. **Q13 결론** — 머신 리드 `CONCLUSION|GO|REVIEW|NO-GO|regress=..|tune_candidates=..` (`docs/06-REPORT-KPI.md` Decision 기준과 동일)

SQL 원문이 필요하면:

```sql
SELECT sql_text FROM tbl_tuning_set
 WHERE tuning_set_name = '<set>' AND sql_id = '<sql_id>'
   AND execution_context = 'SOURCE';
```

---

## 5. 자동화 소비 예시 (알림/티켓 연동)

```sql
-- 튜닝 검토 후보 건수 (사이트 스케줄러가 이 값을 소비)
SELECT COUNT(*)
  FROM vw_st_analysis_detail
 WHERE tuning_set_name = :ts
   AND is_plan_changed = 'Y'
   AND buffer_per_exec_change_pct >= 5;   -- 임계는 사이트 합의 값
```

페이로드 조립은 Q1 `FUNNEL|` · Q13 `CONCLUSION|` 라인과 `docs/06-REPORT-KPI.md` §5 키=값 예시를 사용한다.

---

## 6. 운영 규모 매핑·검증

| 항목 | 값 |
|------|-----|
| 검증 자산 | `examples/scale_corpus/` + `examples/05_scale_regression.sh` |
| 합성 코퍼스 | 결정적 버킷 비율 — plan 변경 10%, 그 중 실행당 버퍼 증가 20% (운영 사례 비율) |
| 검증 방식 | `ST_ANALYZE_PERFORMANCE` 실행 후 `vw_st_analysis_detail` 퍼널을 **건수 대 건수** 검증 |
| 기본 N | 100,000 (회귀). `ST_SCALE_N=1200000`으로 운영 최대치 재현 시도 |

성능 참고: `ST_ANALYZE_PERFORMANCE`은 row-loop다. N=10만은 랩 기준 수 분,
N=120만은 배치 시간(수십 분)을 확보하고 실행한다. 추출 쿼리 자체는
인덱스(`tuning_set_name`) 기반이라 규모에 둔감하다.

> **TEMP 주의**: `vw_st_analysis_detail`은 최신 TARGET 행 선택에 분석 함수
> (1회 스캔+정렬)를 쓴다. 세트가 크면 TEMP를 사용하므로, 대규모 검증 전
> TEMP 여유 공간을 확인한다. `ORA-01652` 발생 = TEMP 부족/경합 —
> 여유 확보 후 재실행 (랩 사례: 32GB TEMP에서 동시 워크로드 경합 시 일시 실패).

---

## 7. 변경 통제

뷰 컬럼·추출 쿼리 변경 시 이 문서 + `04_st_result_queries.sql` +
`procedures/04_st_result_view.sql`을 함께 갱신한다.
role 사용 시 뷰 GRANT는 `src/shared/02b_grant_st_role_objects.sql`(자동).
