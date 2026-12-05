-- ============================================================================
-- 02_reset_indexes.sql
-- Mengembalikan index & extended statistics ke kondisi baseline bersih
-- (hanya Primary Key dan UNIQUE bawaan prodi.kode_prodi yang dipertahankan)
-- Jalankan sebelum mengulang eksperimen Indexing/Optimasi dari awal.
-- ============================================================================

SET search_path TO kampus, public;

DO $$
DECLARE
    r record;
BEGIN
    -- Hapus semua non-primary, non-constraint index di schema kampus
    -- kecuali unique constraint bawaan prodi(kode_prodi)
    FOR r IN
        SELECT n.nspname AS schema_name, c.relname AS index_name
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_index i ON i.indexrelid = c.oid
        WHERE n.nspname = 'kampus'
          AND c.relkind = 'i'
          AND NOT i.indisprimary
          AND c.relname <> 'prodi_kode_prodi_key'
    LOOP
        EXECUTE format('DROP INDEX IF EXISTS %I.%I CASCADE;', r.schema_name, r.index_name);
        RAISE NOTICE 'Dropped index: %.%', r.schema_name, r.index_name;
    END LOOP;

    -- Hapus extended statistics jika ada
    FOR r IN
        SELECT stxnamespace::regnamespace AS schema_name, stxname
        FROM pg_statistic_ext
        WHERE stxnamespace = 'kampus'::regnamespace
    LOOP
        EXECUTE format('DROP STATISTICS IF EXISTS %s.%I;', r.schema_name, r.stxname);
        RAISE NOTICE 'Dropped statistics: %.%', r.schema_name, r.stxname;
    END LOOP;
END $$;

ALTER TABLE kampus.krs DROP CONSTRAINT IF EXISTS uq_krs_nrp_kelas;

ANALYZE;

DO $$
BEGIN
    RAISE NOTICE 'Reset index selesai. Skema kampus kembali ke baseline.';
END $$;
