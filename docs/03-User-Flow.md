# User Flow (사용자 흐름도)

**제품 버전: v0.1.2**

운영 표준: Pack → **사용자** expdp / `scp -rp` / impdp → Unpack.  
랩 전용 DB Link·전체회귀는 `examples/README.md` / `examples/00_full_regression.sh` / `examples/06_logic_qa.sh`.

한 줄: **주기 Capture → Merge → PACK → (사용자 Data Pump·scp) → UNPACK → Execute → Analyze → Report**  
Oracle SPA/`DBMS_SQLPA`/RAT **미사용**. 제품은 `DBMS_DATAPUMP`를 호출하지 않는다. 세트는 제품 `tbl_tuning_set`(Oracle SQLSET 아님).

```mermaid
graph TD
  A[DBA 작업 시작] --> B{사전 점검 완료?}
  B -- 아니오 --> B1[권한/Directory ST_*/연결 점검 후 재시도]
  B1 --> B
  B -- 예 --> C[Source DB 설치/검증]
  C --> D[SQL/Bind 수집 Cursor/AWR]
  D --> E[튜닝셋 정리 MERGE]
  E --> F[ST_PACK_TUNING_SET]
  F --> G[사용자 expdp + scp -rp + impdp]
  G --> H[Target DB 설치/검증]
  H --> I[ST_UNPACK_TUNING_SET]
  I --> J[Execute warm+measure / p_select_only=Y]
  J --> K[Analyze BUFFER + compare_verdict]
  K --> L[HTML 또는 TEXT 리포트]
  L --> M{LIO_REGRESS / ENV_FASTER_WORSE_SQL 등 임계 초과?}
  M -- 예 --> N[원인 분석/튜닝/재실행]
  N --> J
  M -- 아니오 --> O[배포 승인 또는 변경 완료]
```

## 실행·판정 기본값 (필독)

| 항목 | 기본 | 설명 |
|------|------|------|
| `p_select_only` | **Y** | SELECT만 재생. DML/PLSQL은 `SKIPPED_DML` |
| `p_exec_mode` | EXECUTE | `EXPLAIN`이면 plan만 → Analyze `PLAN_ONLY` |
| `p_compare_metric` | **BUFFER** | 교차 서버 1차 판정. Elapsed/CPU만으로 합격 금지 |
| Report | HTML 또는 TEXT | `ST_GENERATE_REPORT` |

`p_select_only=N`은 Target 데이터를 바꿀 수 있다. 프로덕션 직접 재생 금지 · 가능하면 복제본.

## 실패·예외 경로 (요약)

| 단계 | 실패 예 | 기대 동작 |
|------|---------|-----------|
| Capture | 권한/V$ | 컴파일·GRANT 후 재시도 |
| Pack / expdp | Directory 경로 | DB **서버** OS 경로·`ST_EXPORT_DIR` 확인. 제품은 Data Pump 미호출 |
| Execute | `MISSING_OBJECT` | 오류 테이블 기록, 세트 계속 |
| Execute | `MISSING_BIND` / `UNSUPPORTED_DATATYPE` | 해당 SQL만 스킵·분류 |
| Execute | `HARNESS_SQL` | SQL-TESTER 메타 SQL 재생 거부 |
| Execute | `SKIPPED_DML` | `p_select_only=Y`에서 DML/PLSQL |
| Execute | `DATA_ERROR` | PK/FK 등 — 시드·데이터 드리프트 |
| Analyze | 0건 | SOURCE 유실 또는 TARGET SUCCESS/EXPLAIN 없음 |
| Report | 파일 없음 | `ST_REPORT_DIR` 권한·경로 |
