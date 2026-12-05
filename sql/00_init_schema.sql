-- ============================================================================
-- 00_init_schema.sql
-- Skema Terpadu Laboratorium Basis Data Lanjut (PostgreSQL 15+)
-- Database: bdl_uas_lab | Schema utama: kampus
-- Menyatukan seluruh materi: PL/pgSQL (1-5), Indexing, dan Optimasi Query
-- ============================================================================
-- Cara pakai (dari terminal/PowerShell):
--   psql -U postgres -c "CREATE DATABASE bdl_uas_lab;"
--   psql -U postgres -d bdl_uas_lab -f sql/00_init_schema.sql
-- ============================================================================

-- Ekstensi untuk pencarian substring/trigram (Bab Indexing: GIN pg_trgm)
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- Skema utama praktikum
CREATE SCHEMA IF NOT EXISTS kampus;
SET search_path TO kampus, public;

-- Opsional: buat role dummy untuk demo SECURITY DEFINER
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'admin_role') THEN
        CREATE ROLE admin_role NOLOGIN;
    END IF;
    GRANT USAGE ON SCHEMA kampus TO admin_role;
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'Lewati pembuatan role admin_role (butuh hak superuser/createrole).';
END $$;

-- Bersihkan tabel jika ingin reset total skema
DROP TABLE IF EXISTS kampus.history_stok CASCADE;
DROP TABLE IF EXISTS kampus.transaksi CASCADE;
DROP TABLE IF EXISTS kampus.barang CASCADE;
DROP TABLE IF EXISTS kampus.presensi_raw CASCADE;
DROP TABLE IF EXISTS kampus.nilai_audit_row CASCADE;
DROP TABLE IF EXISTS kampus.nilai_stmt_log CASCADE;
DROP TABLE IF EXISTS kampus.audit_log CASCADE;
DROP TABLE IF EXISTS kampus.import_log CASCADE;
DROP TABLE IF EXISTS kampus.error_log CASCADE;
DROP TABLE IF EXISTS kampus.rekap_nilai_arsip CASCADE;
DROP TABLE IF EXISTS kampus.deadline_krs CASCADE;
DROP TABLE IF EXISTS kampus.nilai CASCADE;
DROP TABLE IF EXISTS kampus.krs CASCADE;
DROP TABLE IF EXISTS kampus.kelas_kuliah CASCADE;
DROP TABLE IF EXISTS kampus.mata_kuliah CASCADE;
DROP TABLE IF EXISTS kampus.mahasiswa CASCADE;
DROP TABLE IF EXISTS kampus.prodi CASCADE;
DROP TYPE IF EXISTS kampus.rekap_studi CASCADE;

-- ----------------------------------------------------------------------------
-- 1. CORE AKADEMIK (Unified MiniSIAKAD)
-- Catatan: Sengaja hanya menyertakan PRIMARY KEY di awal agar eksperimen
--          Baseline Indexing & EXPLAIN memperlihatkan perbedaan sebelum/sesudah.
-- ----------------------------------------------------------------------------

CREATE TABLE kampus.prodi (
    id_prodi    int PRIMARY KEY,
    kode_prodi  text NOT NULL UNIQUE,
    nama_prodi  text NOT NULL,
    jenjang     text NOT NULL CHECK (jenjang IN ('D3', 'D4', 'S2'))
);

CREATE TABLE kampus.mahasiswa (
    nrp         text PRIMARY KEY,
    nama        text NOT NULL,
    id_prodi    int NOT NULL REFERENCES kampus.prodi(id_prodi),
    angkatan    int NOT NULL,
    status      text NOT NULL DEFAULT 'AKTIF'
                CHECK (status IN ('AKTIF', 'CUTI', 'LULUS', 'DO')),
    ipk         numeric(4,2)
);

CREATE TABLE kampus.mata_kuliah (
    kode_mk     text PRIMARY KEY,
    nama_mk     text NOT NULL,
    sks         int NOT NULL CHECK (sks > 0)
);

CREATE TABLE kampus.kelas_kuliah (
    id_kelas    bigserial PRIMARY KEY,
    kode_mk     text NOT NULL REFERENCES kampus.mata_kuliah(kode_mk),
    tahun       int NOT NULL,
    semester    int NOT NULL CHECK (semester IN (1, 2)),
    id_dosen    int NOT NULL
);

CREATE TABLE kampus.krs (
    id_krs      bigserial PRIMARY KEY,
    nrp         text NOT NULL REFERENCES kampus.mahasiswa(nrp),
    id_kelas    bigint NOT NULL REFERENCES kampus.kelas_kuliah(id_kelas),
    tanggal_krs date NOT NULL DEFAULT CURRENT_DATE,
    status      text NOT NULL DEFAULT 'AKTIF'
                CHECK (status IN ('AKTIF', 'BATAL'))
);

CREATE TABLE kampus.nilai (
    id_nilai    bigserial PRIMARY KEY,
    id_krs      bigint NOT NULL REFERENCES kampus.krs(id_krs) ON DELETE CASCADE,
    nilai_angka numeric(5,2),
    status      boolean
);

-- ----------------------------------------------------------------------------
-- 2. TIPE KOMPOSIT & TABEL PENDUKUNG PL/pgSQL (Procedure, Exception, Trigger)
-- ----------------------------------------------------------------------------

CREATE TYPE kampus.rekap_studi AS (
    nrp         text,
    total_sks   int,
    ipk         numeric(4,2)
);

CREATE TABLE kampus.deadline_krs (
    id_kelas    bigint PRIMARY KEY REFERENCES kampus.kelas_kuliah(id_kelas),
    due_at      timestamptz NOT NULL,
    creator     text NOT NULL DEFAULT current_user
);

CREATE TABLE kampus.rekap_nilai_arsip (
    id          bigserial PRIMARY KEY,
    tahun       int NOT NULL,
    semester    int NOT NULL,
    nrp         text NOT NULL,
    total_sks   int NOT NULL,
    ipk         numeric(4,2)
);

CREATE TABLE kampus.error_log (
    id          bigserial PRIMARY KEY,
    err_state   text,
    err_msg     text,
    detail      text,
    at_time     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE kampus.import_log (
    id          bigserial PRIMARY KEY,
    nrp         text,
    id_kelas    bigint,
    err_state   text,
    err_msg     text,
    at_time     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE kampus.audit_log (
    id          bigserial PRIMARY KEY,
    msg         text NOT NULL,
    at_time     timestamptz NOT NULL DEFAULT now()
);

GRANT USAGE ON SCHEMA kampus TO admin_role;
GRANT INSERT, SELECT ON kampus.audit_log TO admin_role;
GRANT USAGE, SELECT ON SEQUENCE kampus.audit_log_id_seq TO admin_role;

CREATE TABLE kampus.nilai_stmt_log (
    id          bigserial PRIMARY KEY,
    op          text NOT NULL,
    row_count   int NOT NULL,
    changed_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE kampus.nilai_audit_row (
    id          bigserial PRIMARY KEY,
    op          text NOT NULL,
    id_nilai    bigint,
    old_angka   numeric(5,2),
    new_angka   numeric(5,2),
    who         text,
    at_time     timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 3. TABEL RAW TIME-SERIES, JSONB & SPASIAL (Specialized Indexing: BRIN/GIN/GiST)
-- ----------------------------------------------------------------------------

CREATE TABLE kampus.presensi_raw (
    id          bigserial PRIMARY KEY,
    ts          timestamptz NOT NULL,
    nrp         text NOT NULL,
    id_kelas    bigint NOT NULL,
    device_id   text,
    status      text,           -- 'IN', 'OUT', 'ERR'
    extra       jsonb,
    lokasi      point
);

-- ----------------------------------------------------------------------------
-- 4. TABEL INVENTARIS (Latihan Trigger PL/pgSQL Bagian 5 - Native PostgreSQL)
-- ----------------------------------------------------------------------------

CREATE TABLE kampus.barang (
    id_barang   bigint PRIMARY KEY,
    nama        varchar(50) NOT NULL,
    spesifikasi varchar(200),
    jumlah      int NOT NULL CHECK (jumlah >= 0),
    harga       numeric(20,2) NOT NULL,
    satuan      varchar(20)
);

CREATE TABLE kampus.transaksi (
    nomor_transaksi bigserial PRIMARY KEY,
    id_barang       bigint NOT NULL REFERENCES kampus.barang(id_barang),
    tanggal         date NOT NULL DEFAULT CURRENT_DATE,
    jumlah          int NOT NULL CHECK (jumlah > 0)
);

CREATE TABLE kampus.history_stok (
    id_history      bigserial PRIMARY KEY,
    id_barang       bigint NOT NULL REFERENCES kampus.barang(id_barang),
    tanggal         date NOT NULL,
    stock           int NOT NULL,
    tipe_transaksi  varchar(20) NOT NULL
);

DO $$
BEGIN
    RAISE NOTICE 'Skema kampus pada database % berhasil dibuat.', current_database();
END $$;
