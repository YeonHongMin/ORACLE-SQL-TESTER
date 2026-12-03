# Type corpus (SQL-TESTER lab)

Portable tables under **SQLTESTER** for common Oracle column types used in
customer workloads (VARCHAR2/NVARCHAR2/CHAR/NUMBER/DATE/TIMESTAMP/CLOB/BLOB/RAW/LONG).

| Type | Table/column |
|------|----------------|
| VARCHAR2 / NVARCHAR2 / CHAR | `st_doc_archive` |
| NUMBER / DATE / TIMESTAMP | `st_doc_archive` |
| CLOB / BLOB / RAW | `st_doc_archive` |
| LONG | `st_legacy_notes.note_text` |
| LONG RAW | `st_image_store.img_data` |

This corpus is **self-contained** under `examples/type_corpus/`.

## Run (relative)

```bash
cd examples/type_corpus
# both DBs
sqlplus sqltester/<pass>@<source> @01_create_type_tables.sql
sqlplus sqltester/<pass>@<target> @01_create_type_tables.sql

sqlplus sqltester/<pass>@<source> @02_warmup_and_merge_test.sql
# ensure ST_SRC_LINK then:
sqlplus sqltester/<pass>@<target> @03_target_type_run.sql
```

## Expected results

- Capture excludes `OPT_DYN_SAMP` and SQL-TESTER meta SQL (`TBL_*` / `SP_*`) — case-insensitive.
- DB Link transfer uses `INSERT…SELECT` for CLOB + local sequences only (avoids ORA-02069).
- Execute refuses harness SQL (`HARNESS_SQL`) and classifies unbound placeholders as `MISSING_BIND`.
- Seed `INSERT` replay may show `DATA_ERROR` (PK) — normal when tables already seeded.
- LOB **column** access (GETLENGTH, SELECT) should `SUCCESS`. LOB/LONG **bind** replay → `UNSUPPORTED_DATATYPE`.
- After execute, **SOURCE rows must remain**; Analyze pairs SOURCE+TARGET SUCCESS.
