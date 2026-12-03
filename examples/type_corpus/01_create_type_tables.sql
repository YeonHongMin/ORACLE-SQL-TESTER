--------------------------------------------------------------------------------
-- Portable type corpus (migtest customer profile subset)
-- Run as SQLTESTER on BOTH Source and Target (relative: @examples/type_corpus/...)
-- Types: VARCHAR2, NVARCHAR2, CHAR, NUMBER, DATE, TIMESTAMP, CLOB, BLOB, RAW, LONG
--------------------------------------------------------------------------------
SET SERVEROUTPUT ON

BEGIN
  EXECUTE IMMEDIATE 'DROP TABLE st_legacy_notes PURGE';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -942 THEN RAISE; END IF;
END;
/
BEGIN
  EXECUTE IMMEDIATE 'DROP TABLE st_image_store PURGE';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -942 THEN RAISE; END IF;
END;
/
BEGIN
  EXECUTE IMMEDIATE 'DROP TABLE st_doc_archive PURGE';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -942 THEN RAISE; END IF;
END;
/
BEGIN
  EXECUTE IMMEDIATE 'DROP SEQUENCE st_doc_seq';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -2289 THEN RAISE; END IF;
END;
/

CREATE SEQUENCE st_doc_seq START WITH 1 INCREMENT BY 1 NOCACHE;

CREATE TABLE st_doc_archive (
  doc_id    NUMBER PRIMARY KEY,
  doc_code  CHAR(8),
  title     NVARCHAR2(200) NOT NULL,
  author    VARCHAR2(100),
  body      CLOB,
  thumbnail BLOB,
  doc_hash  RAW(32),
  created_at TIMESTAMP DEFAULT SYSTIMESTAMP
) TABLESPACE ST_DATA
LOB (body) STORE AS SECUREFILE (TABLESPACE ST_DATA ENABLE STORAGE IN ROW)
LOB (thumbnail) STORE AS SECUREFILE (TABLESPACE ST_DATA ENABLE STORAGE IN ROW);

CREATE TABLE st_legacy_notes (
  note_id   NUMBER PRIMARY KEY,
  ref_name  VARCHAR2(64),
  note_text LONG,
  created_at DATE DEFAULT SYSDATE
) TABLESPACE ST_DATA;

CREATE TABLE st_image_store (
  img_id    NUMBER PRIMARY KEY,
  file_name VARCHAR2(200),
  mime_type VARCHAR2(64),
  img_data  LONG RAW
) TABLESPACE ST_DATA;

-- Seed (same shape Source & Target)
DECLARE
  v_clob CLOB;
  v_blob BLOB;
  v_id   NUMBER;
  v_txt  VARCHAR2(100);
  v_png  RAW(8) := HEXTORAW('89504E47');
BEGIN
  FOR i IN 1..5 LOOP
    v_id := st_doc_seq.NEXTVAL;
    v_txt := 'CLOB body paragraph '||i||' migtest-like.';
    INSERT INTO st_doc_archive (doc_id, doc_code, title, author, body, thumbnail, doc_hash)
    VALUES (v_id, RPAD('D'||i,8,'0'), N'Title '||i, 'author'||i,
            EMPTY_CLOB(), EMPTY_BLOB(), UTL_RAW.CAST_TO_RAW('hash'||i))
    RETURNING body, thumbnail INTO v_clob, v_blob;
    DBMS_LOB.WRITEAPPEND(v_clob, LENGTH(v_txt), v_txt);
    DBMS_LOB.WRITEAPPEND(v_blob, UTL_RAW.LENGTH(v_png), v_png);
  END LOOP;

  INSERT INTO st_legacy_notes (note_id, ref_name, note_text)
  VALUES (1, 'DOC', 'LONG legacy note text for type coverage.');
  INSERT INTO st_legacy_notes (note_id, ref_name, note_text)
  VALUES (2, 'DOC', 'Second LONG note.');

  INSERT INTO st_image_store (img_id, file_name, mime_type, img_data)
  VALUES (1, 'dot.png', 'image/png', HEXTORAW('89504E470D0A'));
  INSERT INTO st_image_store (img_id, file_name, mime_type, img_data)
  VALUES (2, 'x.png', 'image/png', HEXTORAW('89504E47'));

  COMMIT;
  DBMS_OUTPUT.PUT_LINE('Type corpus seeded.');
END;
/

PROMPT Verify:
SELECT 'st_doc_archive' t, COUNT(*) c FROM st_doc_archive
UNION ALL SELECT 'st_legacy_notes', COUNT(*) FROM st_legacy_notes
UNION ALL SELECT 'st_image_store', COUNT(*) FROM st_image_store;

EXIT
