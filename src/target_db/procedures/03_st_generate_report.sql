--------------------------------------------------------------------------------
-- SQL-TESTER v1.2
-- 03_st_generate_report.sql
-- 분석 결과 HTML 리포트 생성
--------------------------------------------------------------------------------
-- 실행 위치: TARGET DB
-- 실행: sqlplus ... @src/target_db/procedures/03_st_generate_report.sql
--
-- 사전 요구사항:
--   - Directory Object가 생성되어 있어야 함 (00_create_directory_objects.sql)
--   - 해당 디렉터리에 대한 WRITE 권한 필요
--   - ST_ANALYZE_PERFORMANCE가 먼저 실행되어야 함
--
-- v1.2 변경사항:
--   - FETCH FIRST 대신 서브쿼리+ROWNUM 사용 (Oracle 11g 호환)
--   - Directory Object 필수 사용
--------------------------------------------------------------------------------

SET SERVEROUTPUT ON;
SET ECHO ON;
SET DEFINE OFF;

PROMPT ============================================
PROMPT Creating ST_GENERATE_REPORT (v1.2)
PROMPT ============================================

CREATE OR REPLACE PROCEDURE ST_GENERATE_REPORT (
    p_tuning_set_name IN VARCHAR2,
    p_report_format   IN VARCHAR2 DEFAULT 'HTML',
    p_directory       IN VARCHAR2,              -- Directory Object 이름
    p_filename        IN VARCHAR2,
    p_top_n           IN NUMBER DEFAULT 20
)
AS
    --------------------------------------------------------------------------------
    -- 변수 선언
    --------------------------------------------------------------------------------
    v_file_handle     UTL_FILE.FILE_TYPE;
    v_start_time      TIMESTAMP := SYSTIMESTAMP;

    v_total_source    NUMBER;
    v_total_target    NUMBER;
    v_success_count   NUMBER;
    v_failure_count   NUMBER;
    v_plan_changed    NUMBER;
    v_regress_count   NUMBER;
    v_improved_count  NUMBER;
    v_lio_regress     NUMBER;
    v_env_worse       NUMBER;
    v_plan_only       NUMBER;
    v_plan_regress    NUMBER;
    v_go_nogo         VARCHAR2(20);
    v_line_count      NUMBER := 0;

    --------------------------------------------------------------------------------
    -- v1.2: 서브쿼리+ROWNUM 사용 (Oracle 11g 호환)
    -- FETCH FIRST는 Oracle 12c 이상에서만 지원
    --------------------------------------------------------------------------------
    CURSOR c_plan_changed IS
        SELECT * FROM (
            SELECT sql_id, source_plan_hash, target_plan_hash,
                   buffer_get_change_pct, elapsed_change_pct,
                   source_buffer_gets, target_buffer_gets
            FROM tbl_st_analysis
            WHERE tuning_set_name = p_tuning_set_name
              AND is_plan_changed = 'Y'
            ORDER BY ABS(buffer_get_change_pct) DESC
        )
        WHERE ROWNUM <= p_top_n;

    CURSOR c_regression IS
        SELECT * FROM (
            SELECT sql_id, compare_verdict, source_buffer_gets, target_buffer_gets,
                   buffer_get_change_pct, source_elapsed_time, target_elapsed_time,
                   elapsed_change_pct, source_plan_hash, target_plan_hash
            FROM tbl_st_analysis
            WHERE tuning_set_name = p_tuning_set_name
              AND is_performance_regress = 'Y'
            ORDER BY buffer_get_change_pct DESC
        )
        WHERE ROWNUM <= p_top_n;

    CURSOR c_improved IS
        SELECT * FROM (
            SELECT sql_id, source_buffer_gets, target_buffer_gets,
                   buffer_get_change_pct, source_elapsed_time, target_elapsed_time,
                   elapsed_change_pct
            FROM tbl_st_analysis
            WHERE tuning_set_name = p_tuning_set_name
              AND buffer_get_change_pct < -5
              AND elapsed_change_pct < 0
            ORDER BY buffer_get_change_pct ASC
        )
        WHERE ROWNUM <= p_top_n;

    CURSOR c_errors IS
        SELECT error_type, COUNT(*) AS error_count
        FROM tbl_execution_error
        WHERE tuning_set_name = p_tuning_set_name
        GROUP BY error_type
        ORDER BY error_count DESC;

    CURSOR c_error_details IS
        SELECT * FROM (
            SELECT sql_id, error_type, error_code, error_message
            FROM tbl_execution_error
            WHERE tuning_set_name = p_tuning_set_name
            ORDER BY error_date DESC
        )
        WHERE ROWNUM <= 50;

    --------------------------------------------------------------------------------
    -- HTML 이스케이프 함수
    --------------------------------------------------------------------------------
    FUNCTION escape_html(p_str IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        IF p_str IS NULL THEN
            RETURN '';
        END IF;
        RETURN REPLACE(REPLACE(REPLACE(REPLACE(p_str,
            CHR(38), CHR(38)||'amp;'),
            '<', '&lt;'),
            '>', '&gt;'),
            '"', '&quot;');
    END escape_html;

    --------------------------------------------------------------------------------
    -- 숫자 포맷 함수
    --------------------------------------------------------------------------------
    FUNCTION format_number(p_num IN NUMBER) RETURN VARCHAR2 IS
    BEGIN
        IF p_num IS NULL THEN
            RETURN 'N/A';
        END IF;
        RETURN TO_CHAR(p_num, '999,999,999,999');
    END format_number;

    --------------------------------------------------------------------------------
    -- 퍼센트 포맷 함수 (색상 클래스 포함)
    --------------------------------------------------------------------------------
    FUNCTION format_pct_with_class(p_pct IN NUMBER) RETURN VARCHAR2 IS
        v_class VARCHAR2(20);
    BEGIN
        IF p_pct IS NULL THEN
            RETURN '<td>N/A</td>';
        END IF;
        IF p_pct > 10 THEN
            v_class := 'regressed';
        ELSIF p_pct < -10 THEN
            v_class := 'improved';
        ELSE
            v_class := '';
        END IF;
        IF v_class IS NOT NULL THEN
            RETURN '<td class="' || v_class || '">' || TO_CHAR(p_pct, '990.00') || '%</td>';
        ELSE
            RETURN '<td>' || TO_CHAR(p_pct, '990.00') || '%</td>';
        END IF;
    END format_pct_with_class;

    -- KPI badge by compare_verdict (docs/06-REPORT-KPI.md)
    FUNCTION verdict_badge(p_verdict IN VARCHAR2) RETURN VARCHAR2 IS
        v VARCHAR2(40) := UPPER(TRIM(NVL(p_verdict, 'UNCHANGED')));
        v_class VARCHAR2(40);
    BEGIN
        v_class := CASE v
            WHEN 'LIO_REGRESS' THEN 'badge-danger'
            WHEN 'PLAN_REGRESS' THEN 'badge-danger'
            WHEN 'RUNTIME_REGRESS' THEN 'badge-danger'
            WHEN 'ENV_FASTER_WORSE_SQL' THEN 'badge-danger'
            WHEN 'PLAN_CHANGED' THEN 'badge-warning'
            WHEN 'PLAN_ONLY' THEN 'badge-info'
            WHEN 'IMPROVED' THEN 'badge-success'
            WHEN 'UNCHANGED' THEN 'badge-neutral'
            ELSE 'badge-neutral'
        END;
        RETURN '<span class="badge ' || v_class || '">' || escape_html(v) || '</span>';
    END verdict_badge;

    --------------------------------------------------------------------------------
    -- 파일에 라인 쓰기 (긴 라인 처리)
    --------------------------------------------------------------------------------
    PROCEDURE write_line(p_line IN VARCHAR2) IS
    BEGIN
        IF LENGTH(p_line) > 32767 THEN
            UTL_FILE.PUT_LINE(v_file_handle, SUBSTR(p_line, 1, 32767));
        ELSE
            UTL_FILE.PUT_LINE(v_file_handle, p_line);
        END IF;
        v_line_count := v_line_count + 1;
    END write_line;

BEGIN
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Report Generation Start (v1.2)');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Tuning Set: ' || p_tuning_set_name);
    DBMS_OUTPUT.PUT_LINE('Format: ' || p_report_format);
    DBMS_OUTPUT.PUT_LINE('Directory: ' || p_directory);
    DBMS_OUTPUT.PUT_LINE('Filename: ' || p_filename);
    DBMS_OUTPUT.PUT_LINE('Top N: ' || p_top_n);
    DBMS_OUTPUT.PUT_LINE('============================================');

    --------------------------------------------------------------------------------
    -- 통계 수집
    --------------------------------------------------------------------------------
    SELECT COUNT(*) INTO v_total_source
    FROM tbl_tuning_set
    WHERE tuning_set_name = p_tuning_set_name AND execution_context = 'SOURCE';

    SELECT COUNT(*) INTO v_total_target
    FROM tbl_tuning_set
    WHERE tuning_set_name = p_tuning_set_name AND execution_context = 'TARGET';

    SELECT COUNT(*) INTO v_success_count
    FROM tbl_tuning_set
    WHERE tuning_set_name = p_tuning_set_name
      AND execution_context = 'TARGET' AND execution_status = 'SUCCESS';

    v_failure_count := v_total_target - v_success_count;

    SELECT NVL(SUM(CASE WHEN is_plan_changed = 'Y' THEN 1 ELSE 0 END), 0),
           NVL(SUM(CASE WHEN is_performance_regress = 'Y' THEN 1 ELSE 0 END), 0),
           NVL(SUM(CASE WHEN compare_verdict = 'IMPROVED' THEN 1 ELSE 0 END), 0),
           NVL(SUM(CASE WHEN compare_verdict = 'LIO_REGRESS' THEN 1 ELSE 0 END), 0),
           NVL(SUM(CASE WHEN compare_verdict = 'ENV_FASTER_WORSE_SQL' THEN 1 ELSE 0 END), 0),
           NVL(SUM(CASE WHEN compare_verdict = 'PLAN_ONLY' THEN 1 ELSE 0 END), 0),
           NVL(SUM(CASE WHEN compare_verdict = 'PLAN_REGRESS' THEN 1 ELSE 0 END), 0)
    INTO v_plan_changed, v_regress_count, v_improved_count,
         v_lio_regress, v_env_worse, v_plan_only, v_plan_regress
    FROM tbl_st_analysis
    WHERE tuning_set_name = p_tuning_set_name;

    -- Go/No-Go: Danger verdicts block GO
    IF v_lio_regress + v_env_worse + v_plan_regress > 0 THEN
        v_go_nogo := 'NO-GO';
    ELSIF v_regress_count > 0 THEN
        v_go_nogo := 'REVIEW';
    ELSE
        v_go_nogo := 'GO';
    END IF;

    --------------------------------------------------------------------------------
    -- v1.2: Directory Object 사용 (경로 직접 사용 금지!)
    --------------------------------------------------------------------------------
    v_file_handle := UTL_FILE.FOPEN(
        location     => p_directory,
        filename     => p_filename,
        open_mode    => 'W',
        max_linesize => 32767
    );

    --------------------------------------------------------------------------------
    -- TEXT format
    --------------------------------------------------------------------------------
    IF UPPER(TRIM(NVL(p_report_format, 'HTML'))) = 'TEXT' THEN
        write_line('SQL-TESTER Report: ' || p_tuning_set_name);
        write_line('Generated: ' || TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS'));
        write_line('------------------------------------------------------------');
        write_line('SOURCE rows: ' || v_total_source || '  TARGET rows: ' || v_total_target);
        write_line('TARGET success: ' || v_success_count || '  failure: ' || v_failure_count);
        write_line('Plan changed: ' || v_plan_changed ||
                   '  Regressed: ' || v_regress_count ||
                   '  Improved: ' || v_improved_count);
        write_line('LIO_REGRESS: ' || v_lio_regress ||
                   '  ENV_FASTER_WORSE_SQL: ' || v_env_worse ||
                   '  PLAN_REGRESS: ' || v_plan_regress ||
                   '  PLAN_ONLY: ' || v_plan_only);
        write_line('Decision: ' || v_go_nogo ||
                   ' (NO-GO if LIO/ENV/PLAN_REGRESS > 0)');
        write_line('------------------------------------------------------------');
        write_line(RPAD('SQL_ID',14)||RPAD('VERDICT',24)||RPAD('PLAN',5)||
                   RPAD('REG',4)||RPAD('ELAP%',10)||RPAD('BUF%',10));
        FOR r IN (
            SELECT * FROM (
                SELECT sql_id, compare_verdict, is_plan_changed, is_performance_regress,
                       elapsed_change_pct, buffer_get_change_pct
                  FROM tbl_st_analysis
                 WHERE tuning_set_name = p_tuning_set_name
                 ORDER BY CASE WHEN is_performance_regress='Y' THEN 0 ELSE 1 END,
                          ABS(NVL(buffer_get_change_pct,0)) DESC
            ) WHERE ROWNUM <= p_top_n
        ) LOOP
            write_line(RPAD(NVL(r.sql_id,' '),14)||
                       RPAD(NVL(r.compare_verdict,'UNCHANGED'),24)||
                       RPAD(NVL(r.is_plan_changed,'N'),5)||
                       RPAD(NVL(r.is_performance_regress,'N'),4)||
                       RPAD(TO_CHAR(NVL(r.elapsed_change_pct,0)),10)||
                       RPAD(TO_CHAR(NVL(r.buffer_get_change_pct,0)),10));
        END LOOP;
        UTL_FILE.FCLOSE(v_file_handle);
        DBMS_OUTPUT.PUT_LINE('TEXT report written: '||p_directory||'/'||p_filename||
                             ' lines='||v_line_count);
        RETURN;
    END IF;

    --------------------------------------------------------------------------------
    -- HTML 헤더
    --------------------------------------------------------------------------------
    write_line('<!DOCTYPE html>');
    write_line('<html lang="en">');
    write_line('<head>');
    write_line('<meta charset="UTF-8">');
    write_line('<meta name="viewport" content="width=device-width, initial-scale=1.0">');
    write_line('<title>SQL-TESTER Report - ' || escape_html(p_tuning_set_name) || '</title>');
    write_line('<style>');
    write_line('* { box-sizing: border-box; }');
    write_line('body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; margin: 0; padding: 20px; background: #f5f5f5; }');
    write_line('.container { max-width: 1400px; margin: 0 auto; }');
    write_line('h1 { color: #1a1a1a; border-bottom: 3px solid #2196F3; padding-bottom: 10px; }');
    write_line('h2 { color: #333; margin-top: 30px; border-left: 4px solid #2196F3; padding-left: 15px; }');
    write_line('.summary-cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 15px; margin: 20px 0; }');
    write_line('.card { background: white; padding: 20px; border-radius: 8px; box-shadow: 0 2px 4px rgba(0,0,0,0.1); }');
    write_line('.card-title { color: #666; font-size: 14px; margin-bottom: 5px; }');
    write_line('.card-value { color: #1a1a1a; font-size: 28px; font-weight: bold; }');
    write_line('.card.warning { border-left: 4px solid #ff9800; }');
    write_line('.card.danger { border-left: 4px solid #f44336; }');
    write_line('.card.success { border-left: 4px solid #4caf50; }');
    write_line('table { border-collapse: collapse; width: 100%; margin: 20px 0; background: white; box-shadow: 0 2px 4px rgba(0,0,0,0.1); }');
    write_line('th, td { border: 1px solid #e0e0e0; padding: 12px; text-align: left; }');
    write_line('th { background: #2196F3; color: white; font-weight: 600; }');
    write_line('tr:nth-child(even) { background: #fafafa; }');
    write_line('tr:hover { background: #f0f7ff; }');
    write_line('.improved { background-color: #c8e6c9 !important; color: #2e7d32; }');
    write_line('.regressed { background-color: #ffcdd2 !important; color: #c62828; }');
    write_line('.plan-changed { background-color: #fff9c4 !important; color: #f57f17; }');
    write_line('.sql-id { font-family: monospace; font-size: 12px; }');
    write_line('.footer { margin-top: 40px; padding: 20px; background: white; border-radius: 8px; text-align: center; color: #666; }');
    write_line('.badge { display: inline-block; padding: 4px 10px; border-radius: 4px; font-size: 12px; font-weight: bold; }');
    write_line('.badge-success { background: #c8e6c9; color: #1b5e20; }');
    write_line('.badge-warning { background: #fff9c4; color: #f57f17; }');
    write_line('.badge-danger { background: #ffcdd2; color: #b71c1c; }');
    write_line('.badge-info { background: #bbdefb; color: #0d47a1; }');
    write_line('.badge-neutral { background: #eceff1; color: #455a64; }');
    write_line('.decision { padding: 16px 20px; border-radius: 8px; margin: 16px 0; font-size: 22px; font-weight: bold; }');
    write_line('.decision.go { background: #e8f5e9; color: #1b5e20; border: 2px solid #4caf50; }');
    write_line('.decision.nogo { background: #ffebee; color: #b71c1c; border: 2px solid #f44336; }');
    write_line('.decision.review { background: #fff8e1; color: #e65100; border: 2px solid #ff9800; }');
    write_line('.legend { font-size: 13px; color: #555; margin: 8px 0 20px; }');
    write_line('</style>');
    write_line('</head>');
    write_line('<body>');
    write_line('<div class="container">');

    write_line('<h1>SQL-TESTER Report</h1>');
    write_line('<p><strong>Tuning Set:</strong> ' || escape_html(p_tuning_set_name) || '</p>');
    write_line('<p><strong>Generated:</strong> ' || TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS') || '</p>');
    write_line('<p><strong>Primary metric:</strong> BUFFER (logical I/O) · Elapsed/CPU auxiliary</p>');

    write_line('<div class="decision ' ||
               CASE v_go_nogo WHEN 'GO' THEN 'go' WHEN 'NO-GO' THEN 'nogo' ELSE 'review' END ||
               '">Decision: ' || v_go_nogo || '</div>');
    write_line('<p class="legend">Priority: <span class="badge badge-danger">Danger</span> LIO_REGRESS / PLAN_REGRESS / ENV_FASTER_WORSE_SQL → NO-GO · ');
    write_line('<span class="badge badge-warning">Warning</span> PLAN_CHANGED · ');
    write_line('<span class="badge badge-info">Info</span> PLAN_ONLY · ');
    write_line('<span class="badge badge-success">OK</span> IMPROVED · ');
    write_line('<span class="badge badge-neutral">Neutral</span> UNCHANGED</p>');

    write_line('<h2>1. Executive Summary (KPI)</h2>');
    write_line('<div class="summary-cards">');

    write_line('<div class="card">');
    write_line('<div class="card-title">Source Queries</div>');
    write_line('<div class="card-value">' || v_total_source || '</div>');
    write_line('</div>');

    write_line('<div class="card success">');
    write_line('<div class="card-title">Executed Successfully</div>');
    write_line('<div class="card-value">' || v_success_count || '</div>');
    write_line('</div>');

    write_line('<div class="card' || CASE WHEN v_failure_count > 0 THEN ' danger' ELSE '' END || '">');
    write_line('<div class="card-title">Execution Failed</div>');
    write_line('<div class="card-value">' || v_failure_count || '</div>');
    write_line('</div>');

    write_line('<div class="card' || CASE WHEN v_lio_regress > 0 THEN ' danger' ELSE '' END || '">');
    write_line('<div class="card-title">LIO_REGRESS</div>');
    write_line('<div class="card-value">' || v_lio_regress || '</div>');
    write_line('</div>');

    write_line('<div class="card' || CASE WHEN v_env_worse > 0 THEN ' danger' ELSE '' END || '">');
    write_line('<div class="card-title">ENV_FASTER_WORSE_SQL</div>');
    write_line('<div class="card-value">' || v_env_worse || '</div>');
    write_line('</div>');

    write_line('<div class="card' || CASE WHEN v_plan_regress > 0 THEN ' danger' ELSE '' END || '">');
    write_line('<div class="card-title">PLAN_REGRESS</div>');
    write_line('<div class="card-value">' || v_plan_regress || '</div>');
    write_line('</div>');

    write_line('<div class="card' || CASE WHEN v_plan_changed > 0 THEN ' warning' ELSE '' END || '">');
    write_line('<div class="card-title">Plan Changed</div>');
    write_line('<div class="card-value">' || v_plan_changed || '</div>');
    write_line('</div>');

    write_line('<div class="card">');
    write_line('<div class="card-title">PLAN_ONLY (EXPLAIN)</div>');
    write_line('<div class="card-value">' || v_plan_only || '</div>');
    write_line('</div>');

    write_line('<div class="card success">');
    write_line('<div class="card-title">IMPROVED</div>');
    write_line('<div class="card-value">' || v_improved_count || '</div>');
    write_line('</div>');

    write_line('</div>');

    --------------------------------------------------------------------------------
    -- 2. Plan Changed Queries
    --------------------------------------------------------------------------------
    write_line('<h2>2. Plan Changed Queries (Top ' || p_top_n || ')</h2>');
    write_line('<table>');
    write_line('<tr><th>SQL ID</th><th>Source Plan Hash</th><th>Target Plan Hash</th>');
    write_line('<th>Source Buffer</th><th>Target Buffer</th><th>Buffer Change %</th></tr>');

    FOR r IN c_plan_changed LOOP
        write_line('<tr class="plan-changed">');
        write_line('<td class="sql-id">' || r.sql_id || '</td>');
        write_line('<td>' || NVL(TO_CHAR(r.source_plan_hash), 'N/A') || '</td>');
        write_line('<td>' || NVL(TO_CHAR(r.target_plan_hash), 'N/A') || '</td>');
        write_line('<td>' || format_number(r.source_buffer_gets) || '</td>');
        write_line('<td>' || format_number(r.target_buffer_gets) || '</td>');
        write_line(format_pct_with_class(r.buffer_get_change_pct));
        write_line('</tr>');
    END LOOP;
    write_line('</table>');

    --------------------------------------------------------------------------------
    -- 3. Performance Regression
    --------------------------------------------------------------------------------
    write_line('<h2>3. Performance Regression (Top ' || p_top_n || ')</h2>');
    write_line('<table>');
    write_line('<tr><th>SQL ID</th><th>Verdict</th><th>Source Buffer</th><th>Target Buffer</th><th>Buffer %</th>');
    write_line('<th>Source Elapsed (us)</th><th>Target Elapsed (us)</th><th>Elapsed %</th></tr>');

    FOR r IN c_regression LOOP
        write_line('<tr class="regressed">');
        write_line('<td class="sql-id">' || r.sql_id || '</td>');
        write_line('<td>' || verdict_badge(r.compare_verdict) || '</td>');
        write_line('<td>' || format_number(r.source_buffer_gets) || '</td>');
        write_line('<td>' || format_number(r.target_buffer_gets) || '</td>');
        write_line(format_pct_with_class(r.buffer_get_change_pct));
        write_line('<td>' || format_number(r.source_elapsed_time) || '</td>');
        write_line('<td>' || format_number(r.target_elapsed_time) || '</td>');
        write_line(format_pct_with_class(r.elapsed_change_pct));
        write_line('</tr>');
    END LOOP;
    write_line('</table>');

    --------------------------------------------------------------------------------
    -- 4. Performance Improved
    --------------------------------------------------------------------------------
    write_line('<h2>4. Performance Improved (Top ' || p_top_n || ')</h2>');
    write_line('<table>');
    write_line('<tr><th>SQL ID</th><th>Source Buffer</th><th>Target Buffer</th><th>Buffer %</th>');
    write_line('<th>Source Elapsed (us)</th><th>Target Elapsed (us)</th><th>Elapsed %</th></tr>');

    FOR r IN c_improved LOOP
        write_line('<tr class="improved">');
        write_line('<td class="sql-id">' || r.sql_id || '</td>');
        write_line('<td>' || format_number(r.source_buffer_gets) || '</td>');
        write_line('<td>' || format_number(r.target_buffer_gets) || '</td>');
        write_line(format_pct_with_class(r.buffer_get_change_pct));
        write_line('<td>' || format_number(r.source_elapsed_time) || '</td>');
        write_line('<td>' || format_number(r.target_elapsed_time) || '</td>');
        write_line(format_pct_with_class(r.elapsed_change_pct));
        write_line('</tr>');
    END LOOP;
    write_line('</table>');

    --------------------------------------------------------------------------------
    -- 5. Execution Errors Summary
    --------------------------------------------------------------------------------
    write_line('<h2>5. Execution Errors Summary</h2>');
    write_line('<table>');
    write_line('<tr><th>Error Type</th><th>Count</th></tr>');

    FOR r IN c_errors LOOP
        write_line('<tr>');
        write_line('<td><span class="badge badge-danger">' || r.error_type || '</span></td>');
        write_line('<td>' || r.error_count || '</td>');
        write_line('</tr>');
    END LOOP;
    write_line('</table>');

    --------------------------------------------------------------------------------
    -- 6. Error Details
    --------------------------------------------------------------------------------
    write_line('<h2>6. Error Details (Recent 50)</h2>');
    write_line('<table>');
    write_line('<tr><th>SQL ID</th><th>Error Type</th><th>Error Code</th><th>Error Message</th></tr>');

    FOR r IN c_error_details LOOP
        write_line('<tr>');
        write_line('<td class="sql-id">' || r.sql_id || '</td>');
        write_line('<td>' || r.error_type || '</td>');
        write_line('<td>' || r.error_code || '</td>');
        write_line('<td>' || escape_html(SUBSTR(r.error_message, 1, 200)) || '</td>');
        write_line('</tr>');
    END LOOP;
    write_line('</table>');

    --------------------------------------------------------------------------------
    -- Footer
    --------------------------------------------------------------------------------
    write_line('<div class="footer">');
    write_line('<p>Report generated by SQL-TESTER</p>');
    write_line('<p>Generated at: ' || TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS TZR') || '</p>');
    write_line('</div>');

    write_line('</div>');
    write_line('</body>');
    write_line('</html>');

    UTL_FILE.FCLOSE(v_file_handle);

    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Report Generation Complete');
    DBMS_OUTPUT.PUT_LINE('============================================');
    DBMS_OUTPUT.PUT_LINE('Lines Written: ' || v_line_count);
    DBMS_OUTPUT.PUT_LINE('Output: ' || p_directory || '/' || p_filename);
    DBMS_OUTPUT.PUT_LINE('Elapsed: ' ||
        ROUND(EXTRACT(SECOND FROM (SYSTIMESTAMP - v_start_time)), 2) || ' sec');
    DBMS_OUTPUT.PUT_LINE('============================================');

EXCEPTION
    WHEN UTL_FILE.INVALID_PATH THEN
        IF UTL_FILE.IS_OPEN(v_file_handle) THEN UTL_FILE.FCLOSE(v_file_handle); END IF;
        DBMS_OUTPUT.PUT_LINE('ERROR: Invalid Path/Directory - ' || p_directory);
        RAISE_APPLICATION_ERROR(-20001, 'Invalid Directory: ' || p_directory);

    WHEN UTL_FILE.INVALID_OPERATION THEN
        IF UTL_FILE.IS_OPEN(v_file_handle) THEN UTL_FILE.FCLOSE(v_file_handle); END IF;
        DBMS_OUTPUT.PUT_LINE('ERROR: Invalid Operation - ' || p_directory);
        RAISE_APPLICATION_ERROR(-20001, 'Invalid Operation: ' || p_directory);

    WHEN UTL_FILE.WRITE_ERROR THEN
        IF UTL_FILE.IS_OPEN(v_file_handle) THEN UTL_FILE.FCLOSE(v_file_handle); END IF;
        DBMS_OUTPUT.PUT_LINE('ERROR: Write Error');
        RAISE_APPLICATION_ERROR(-20002, 'Write Error - Check disk space');

    WHEN OTHERS THEN
        IF UTL_FILE.IS_OPEN(v_file_handle) THEN UTL_FILE.FCLOSE(v_file_handle); END IF;
        DBMS_OUTPUT.PUT_LINE('ERROR: ' || SQLERRM);
        RAISE;
END ST_GENERATE_REPORT;
/

SHOW ERRORS;

PROMPT ST_GENERATE_REPORT created successfully.
