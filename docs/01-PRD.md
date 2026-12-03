# PRD (제품 요구사항 정의서)

## 1. 문제 정의
Oracle SQL 성능 점검은 보통 사람 손으로 여러 화면과 스크립트를 오가며 수행한다. 이 방식은 느리고, 결과가 담당자마다 달라진다. 특히 Source DB와 Target DB를 비교할 때 "무엇이 정말 나빠졌는지"를 빠르게 합의하기 어렵다.

**SQL-TESTER**는 Oracle **RAT/SPA 라이선스가 없는** 환경에서도, 이를 "체크리스트 기반 건강검진"처럼 표준화한다.
- 같은 기준으로 수집
- 같은 흐름으로 실행
- 같은 형식으로 비교/리포트

제품명 **SQL-TESTER**만 사용한다. **Oracle SQL Performance Analyzer / `DBMS_SQLPA` / RAT를 호출하지 않는다.**

## 2. 목표
- SQL 성능 비교 과정을 표준화해 재현 가능하게 만든다.
- 성능 저하 SQL을 빠르게 식별한다.
- 리포트로 의사결정 시간을 단축한다.

## 3. 대상 사용자
- DBA: 운영/변경 전후 성능 검증 책임
- 성능 엔지니어: 병목 분석 및 개선안 제시
- 개발 리드: 배포 리스크 판단

## 4. 사용자 페르소나
- 페르소나 A (DBA): "배포 전날 밤에 리스크를 빨리 확인하고 싶다."
- 페르소나 B (성능 엔지니어): "근거 있는 비교 수치를 팀에 공유하고 싶다."
- 페르소나 C (개발 리드): "이 변경이 안전한지 한 장 보고서로 판단하고 싶다."

## 5. 사용자 스토리
- DBA로서, Source에서 SQL/Bind를 수집해 Target에서 재실행하고 싶다. 그래야 변경 영향도를 객관적으로 볼 수 있다.
- 성능 엔지니어로서, 저하 SQL 상위를 보고 싶다. 그래야 우선순위를 정할 수 있다.
- 개발 리드로서, Plan 변경 여부와 성능 변화율을 한 번에 보고 싶다. 그래야 배포 Go/No-Go를 결정할 수 있다.

## 6. 성공 지표 (측정 가능 DoD)

| 지표 | 측정 방법 | MVP 목표 |
|------|-----------|----------|
| E2E 완료 | Capture→(이관)→Execute→Analyze→HTML/TEXT 1회 | 랩: `examples/00_full_regression.sh` PASS 또는 고객 1환경 통과 |
| 판정 재현성 | 동일 tuning set 재Analyze | `tbl_st_analysis` 행·`compare_verdict` 일치 |
| 교차호스트 공정성 | Analyze 기본 메트릭 | **BUFFER** + plan; Elapsed/CPU만으로 합격 금지 |
| SPA 비의존 | `src/` 정적 검색 | `DBMS_SQLPA` 0건 · 제품 접두 `ST_*` |
| 오류 가시성 | Execute 실패 SQL | `tbl_execution_error`에 유형 분류 누락 0 |
| 운영 문서 | 신규 DBA 체크리스트 | `README.md`만으로 1회 설치·실행·판독 |

(참고) “분석 시간 50% 단축”은 고객 베이스라인 측정 후 KPI로 승격한다 — MVP DoD에는 넣지 않는다.

## 7. 범위 (MVP)
- Source: SQL/Bind 수집 (**Cursor cache** 및/또는 **AWR**), 튜닝셋 정리, **Pack 스테이징** (`MERGE`/`ACCUMULATE`), 세트 clone
- Target: **Unpack**, SQL 실행(`EXECUTE`/`EXPLAIN`, `p_select_only` Y\|N\|Q), 성능 비교, HTML/**TEXT** 리포트
- 이관: 제품은 `ST_PACK_TUNING_SET` / `ST_UNPACK_TUNING_SET`만. **expdp / `scp -rp` / impdp는 사용자 절차**. `DBMS_DATAPUMP` 미호출.
- 비교 기본: **교차 서버는 BUFFER(logical I/O) + plan 변경**; Elapsed/CPU는 보조 (`ENV_FASTER_WORSE_SQL` 구분)
- 운영 기준: 튜닝셋 단위 실행/분석
- 랩 전용: DB Link 이관, type corpus (`examples/`) — 고객 필수 아님

## 8. 범위 외 (Non-goals)
- Oracle SPA / RAT / `DBMS_SQLPA` 사용
- 제품에서 `DBMS_DATAPUMP` 호출 또는 scp 래퍼 제공
- 실시간 대시보드·웹 UI
- 멀티 벤더 DB 동시 지원
- 자동 튜닝 SQL 생성·애플리케이션 코드 자동 수정
- 과거 초안 트리(`reference/`) 유지·실행 — **삭제됨**

## 9. 가정
- Oracle 환경에서 필요한 권한(V$ 조회, Directory, UTL_FILE)이 제공된다.
- Source/Target 간 파일 전송 경로가 확보된다 (운영 표준 = 사용자 expdp / `scp -rp` / impdp).
- 성능 비교 임계값(버퍼/경과시간)은 팀 정책으로 합의된다.
- Directory 객체명은 **`ST_EXPORT_DIR` / `ST_IMPORT_DIR` / `ST_REPORT_DIR`** 를 표준으로 한다 (Directory는 `ST_*`만).

## 10. 리스크
- 권한 부족으로 수집/실행 실패
- SQL 재실행 시 데이터 상태 차이로 편차 발생
- **DML(INSERT/UPDATE/DELETE) 재생으로 Target 데이터 변경** — 가능하면 비프로덕션·스냅샷에서 실행
- 과도한 워크로드로 Target 부하 급증 — `p_timeout_sec` wall-clock 강제(EXECUTE 후·SELECT fetch); 단일 장시간 round-trip은 반환 후 판정
- 바인드 미수집 SQL → `MISSING_BIND`; LOB/LONG 바인드 → `UNSUPPORTED_DATATYPE`
- DML 재생 방지: `p_select_only=Y` (**프로시저 기본값 Y**)
- 교차 서버에서 Elapsed/CPU만으로 합격 판정 금지 — BUFFER/`compare_verdict` 확인

## 11. 해결 가설
- 수집→이관→실행→비교를 고정된 절차로 만들면 결과 해석의 논쟁이 줄어든다.
- SQL/Bind를 함께 보존하면 재현성이 높아진다.
- 상위 저하 SQL 중심 보고서를 제공하면 의사결정 속도가 빨라진다.
