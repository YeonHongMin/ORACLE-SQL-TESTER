# TRD (기술 요구사항 정의서)

## 1. 시스템 아키텍처
```mermaid
graph TD
  A[Source DB\nSQL/BIND Capture\nCursor + AWR] --> B[ST_PACK_TUNING_SET\nTBL_ST_STG_*]
  B --> C[사용자 expdp + scp -rp + impdp]
  C --> D[Target DB\nUNPACK + Execute]
  D --> E[Analyze\nBUFFER + compare_verdict]
  E --> F[HTML / TEXT Report\nST_REPORT_DIR]
  F --> G[DBA/성능엔지니어 의사결정]
```

랩 전용 대안 이관: DB Link (`ST_SRC_LINK`) INSERT…SELECT (CLOB 안전).  
운영 표준: Pack 스테이징 + **사용자** Data Pump / `scp -rp`. 제품은 `DBMS_DATAPUMP`를 호출하지 않는다.

## 2. 권장 기술 스택

### 2.1 프론트엔드
- 선택: 없음 (MVP는 SQL*Plus/리포트 기반)
- 이유: 초기 목표는 실행 표준화와 비교 자동화
- 대안: 경량 웹 콘솔(사내 포털)
- 벤더 락인 리스크: 낮음

### 2.2 백엔드
- 선택: Oracle PL/SQL 프로시저 (**`ST_*` 접두**)
- 이유: DB 내부 통계/실행 정보 접근에 가장 직접적
- 대안: 외부 오케스트레이터(Python/Go)
- 벤더 락인 리스크: 높음 (Oracle 의존)

### 2.3 데이터베이스
- 선택: Oracle Database (Source/Target)
- 이유: V$ 기반 수집 및 DBMS_SQL 실행 제어
- 대안: 없음 (현재 범위)
- 벤더 락인 리스크: 높음

### 2.4 배포/호스팅
- 선택: 온프레미스 또는 사내 Oracle 서버
- 예상 비용: 추가 앱 서버 비용 낮음, DB 운영비 중심
- 확장 전략: 튜닝셋 분할 실행, 배치 윈도우 운영

### 2.5 외부 API/서비스
- 필수 연동 없음
- 대체 옵션: 파일 전송은 사용자가 `expdp` + SCP/SFTP/`scp -rp` / 사내 공유 스토리지
- **금지:** Oracle SPA / `DBMS_SQLPA` / RAT API 호출
- **금지:** 제품 코드에서 `DBMS_DATAPUMP` 호출·scp 래퍼

## 3. 비기능 요구사항
- 성능: 대량 SQL 처리 시 배치/커밋 간격·`p_timeout_sec` 조절
- 보안: 실행 권한 최소화, 민감 SQL 마스킹 정책, bind는 literal 바인딩
- 확장성: 튜닝셋 단위 병렬/분할 실행 가능 구조
- 가용성: 실패 SQL 분리 기록, 재실행 가능
- 비교 공정성: **교차 호스트 1차 메트릭 = BUFFER(logical I/O)**; Elapsed/CPU는 보조 (`ENV_FASTER_WORSE_SQL`)

## 4. 데이터베이스 요구사항
- 스키마 원칙:
  - 수집 원본(Source)과 실행 결과(Target) 분리 저장 (`execution_context`)
  - 튜닝셋 기준으로 이력 관리
  - 분석 결과: **`tbl_st_analysis`** (`compare_verdict` 포함)
- 인덱싱 전략:
  - `tuning_set_name`, `sql_id`, `execution_context` 중심 인덱스
  - 분석 테이블은 상태/변화율 조회 최적화 인덱스 적용
- Directory: **`ST_EXPORT_DIR` / `ST_IMPORT_DIR` / `ST_REPORT_DIR`만** (신규 `SPA_*` Directory 금지)

## 5. 접근제어·권한 모델
- 역할
  - `DBA_ADMIN`: 디렉터리/권한 설정, 배포 승인
  - `ST_OPERATOR`: 워크플로우 실행
  - `ST_REVIEWER`: 리포트 조회
- 권한 정책
  - 최소 권한 원칙
  - 운영 스키마와 시스템 권한 분리
  - 디렉터리 객체는 필요한 경로만 허용
- 비고: DB 롤 객체 CREATE는 사이트 정책 — 명칭은 `ST_*`로 문서화

## 6. 데이터 생명주기
- 수집 원칙: 분석 목적 최소 데이터만 저장
- 보존 기간: 기본 90일, 정책에 따라 조정
- 삭제 경로: 튜닝셋 단위 정리 + 리포트 보존 정책 (`examples/01_cleanup_sqltester.sql` 참고)
- 익명화: 민감 SQL 텍스트/바인드 값 마스킹 옵션 적용

## 7. 기술 결정 메모
- **실행 기준선:** 본 repo `src/**/procedures/0*_st_*.sql` (SQL-TESTER **ST_*** 프로시저 체인)
- Source: `ST_CAPTURE_QUERY_STATS`, `ST_CAPTURE_AWR_STATS`, `ST_MERGE_TUNING_SET`, `ST_CLONE_TUNING_SET`, `ST_PACK_TUNING_SET`
- Target: `ST_UNPACK_TUNING_SET`, `ST_EXECUTE_TUNING_SET`, `ST_ANALYZE_PERFORMANCE`, `ST_GENERATE_REPORT`, `ST_CLONE_TUNING_SET`
- Pack/Unpack은 Source·Target 양쪽에 설치 (`src/shared/05_st_pack_unpack.sql`)
- 네이밍: `AGENTS.md` §3 (ST_* 접두 규칙)
- 과거 초안(`reference/`, MSPA1/Cursor-MSPA5 경로)은 **제품 기준선 아님** — 삭제·비의존
