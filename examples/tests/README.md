# examples/tests

Assertive tests (`[PASS]/[FAIL]` + `fail=0` + RAISE) are gated by
`examples/06_logic_qa.sh`; `01/05/06` are also gated by `examples/00_full_regression.sh`.
`02/02b/03/04` are human-eye references (superseded by `09/10`).

| Script | Purpose | Gate |
|--------|---------|------|
| `01_security_bind_smoke.sql` | DBMS_SQL bind treats injection strings as literals | full_reg 05e |
| `02_verify_p1_p3.sql` | (human-eye) Target: clone, EXPLAIN, CPU/DISK analyze, TEXT report, Q-mode | — |
| `02b_verify_source_p1.sql` | (human-eye) Source: module filter capture, clone | — |
| `03_verify_compare_metrics.sql` | (human-eye) BUFFER/ENV_FASTER/PLAN_ONLY verdicts → superseded by 09 | — |
| `04_verify_large_and_plsql.sql` | (human-eye) ~1MB SQL; PL/SQL BEGIN/CALL → superseded by 10 | — |
| `05_bind_storage.sql` | ST_BIND_UTIL: DATE parse, canonical value, health, replay | full_reg 05f |
| `06_pack_unpack.sql` | In-DB pack → unpack unit | full_reg 05g |
| `07a_stapp_bound_sql.sql` | STAPP peek run with literal markers (module ST_BIND_E2E) | logic_qa S1 |
| `07b_bind_capture_check.sql` | Bind capture asserts: 3 SQL, COMPLETE×3, canonical DATE/VC/NUM | logic_qa S1 |
| `08_bind_negative.sql` | MISSING_BIND / health PARTIAL / UNSUPPORTED_DATATYPE / control | logic_qa S2 |
| `09_verdict_logic.sql` | ENV_FASTER_WORSE_SQL / LIO_REGRESS / PLAN_ONLY / no false IMPROVED | logic_qa S3 |
| `10_select_only_modes.sql` | select_only Y/N/Q status matrix (SELECT/DML/PLSQL/INSERT..SELECT) | logic_qa S4 |
| `11_type_status_check.sql` | Type corpus flow semantics (ST_TYPE_001) | logic_qa S5 |
| `12_pack_roundtrip.sql` | Pack → staging (COPY via dblink or NOCOPY after impdp) → unpack → replay | logic_qa S6/S9 |
| `13_report_content_check.sql` | UTL_FILE read-back of generated report; content markers | logic_qa S8 |
| `14_execute_warm_measure.sql` | `p_warm_runs`/`p_measure_runs`: discard warm, `executions`=measure | logic_qa S4b |

```bash
# full logic QA (runs all gated tests):
bash examples/06_logic_qa.sh
```

**Prerequisite:** `PLAN_TABLE` in SQLTESTER (created by `shared/01_create_tables.sql`).
