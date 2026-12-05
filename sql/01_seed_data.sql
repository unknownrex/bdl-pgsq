-- ============================================================================
-- 01_seed_data.sql
-- Seeding Data Terpadu untuk PL/pgSQL, Indexing, dan Optimasi Query
-- ============================================================================
-- Cara pakai:
--   psql -U postgres -d bdl_uas_lab -f sql/01_seed_data.sql
-- Estimasi waktu: ~5-15 detik di laptop standar.
-- ============================================================================

SET search_path TO kampus, public;

-- Agar seeding idempotent jika dijalankan ulang
TRUNCATE TABLE
    kampus.history_stok,
    kampus.transaksi,
    kampus.barang,
    kampus.presensi_raw,
    kampus.nilai_audit_row,
    kampus.nilai_stmt_log,
    kampus.audit_log,
    kampus.import_log,
    kampus.error_log,
    kampus.rekap_nilai_arsip,
    kampus.deadline_krs,
    kampus.nilai,
    kampus.krs,
    kampus.kelas_kuliah,
    kampus.mata_kuliah,
    kampus.mahasiswa,
    kampus.prodi
RESTART IDENTITY CASCADE;

-- 1. Prodi (10 prodi)
INSERT INTO kampus.prodi (id_prodi, kode_prodi, nama_prodi, jenjang) VALUES
    (1,  'D4-TI', 'Teknik Informatika', 'D4'),
    (2,  'D3-TI', 'Teknik Informatika', 'D3'),
    (3,  'D4-SD', 'Sains Data Terapan', 'D4'),
    (4,  'D4-TE', 'Teknik Elektronika', 'D4'),
    (5,  'D4-TK', 'Teknik Telekomunikasi', 'D4'),
    (6,  'D4-EL', 'Teknik Elektro Industri', 'D4'),
    (7,  'D4-MK', 'Teknik Mekatronika', 'D4'),
    (8,  'D4-MM', 'Teknologi Multimedia Broadcasting', 'D4'),
    (9,  'D4-GT', 'Teknologi Game', 'D4'),
    (10, 'S2-TI', 'Magister Terapan Teknik Informatika', 'S2');

-- 2. Mahasiswa (50.000 baris sintetis + data uji deterministik)
INSERT INTO kampus.mahasiswa (nrp, nama, id_prodi, angkatan, status, ipk)
SELECT
    '23' || lpad(g::text, 5, '0'),
    CASE
        WHEN g % 2500 = 0 THEN 'Wiratmoko Uji ' || g
        WHEN g % 1700 = 0 THEN 'Rizky Pratama ' || g
        ELSE 'Mahasiswa ' || g
    END,
    ((g - 1) % 10) + 1,
    2021 + (g % 5),
    CASE WHEN g % 20 = 0 THEN 'CUTI' ELSE 'AKTIF' END,
    NULL
FROM generate_series(1, 50000) AS g;

-- Data uji tetap agar seluruh contoh kode PL/pgSQL & Index mudah diprediksi
INSERT INTO kampus.mahasiswa (nrp, nama, id_prodi, angkatan, status, ipk) VALUES
    ('23001',   'Budi Santoso',        1, 2023, 'AKTIF', NULL),
    ('23002',   'Siti Aminah',         1, 2023, 'AKTIF', NULL),
    ('23003',   'Andi Wijaya',         2, 2024, 'AKTIF', NULL),
    ('2304321', 'Armoko Nugroho',      1, 2023, 'AKTIF', NULL),
    ('12345',   'Mahasiswa 12345',     1, 2023, 'AKTIF', NULL)
ON CONFLICT (nrp) DO NOTHING;

-- 3. Mata Kuliah (200 mata kuliah, termasuk kode MK1xx untuk uji prefix)
INSERT INTO kampus.mata_kuliah (kode_mk, nama_mk, sks)
SELECT
    'MK' || lpad(g::text, 4, '0'),
    CASE g
        WHEN 1   THEN 'Basis Data Dasar'
        WHEN 2   THEN 'Basis Data Lanjut'
        WHEN 3   THEN 'Algoritma & Pemrograman'
        WHEN 101 THEN 'Optimasi Query PostgreSQL'
        WHEN 102 THEN 'Pemrograman PL/pgSQL'
        ELSE 'Mata Kuliah ' || g
    END,
    2 + (g % 3) -- 2, 3, atau 4 SKS
FROM generate_series(1, 200) AS g;

-- Tambahan MK awalan MK1xx (sesuai contoh Dynamic SQL ILIKE 'MK1%')
INSERT INTO kampus.mata_kuliah (kode_mk, nama_mk, sks) VALUES
    ('MK101', 'Pemrograman Basis Data', 3),
    ('MK102', 'Administrasi Basis Data', 3),
    ('MK103', 'Data Warehouse & OLAP', 3)
ON CONFLICT (kode_mk) DO NOTHING;

-- 4. Kelas Kuliah (3.000 kelas lintas tahun 2024-2026 & semester 1-2)
INSERT INTO kampus.kelas_kuliah (kode_mk, tahun, semester, id_dosen)
SELECT
    'MK' || lpad((((g - 1) % 200) + 1)::text, 4, '0'),
    CASE
        WHEN g <= 1000 THEN 2024
        WHEN g <= 2000 THEN 2025
        ELSE 2026
    END,
    CASE WHEN g % 2 = 1 THEN 1 ELSE 2 END,
    1 + (g % 120)
FROM generate_series(1, 3000) AS g;

-- Pastikan kelas 101 berada pada periode 2025 semester 1 dengan MK101
UPDATE kampus.kelas_kuliah
SET kode_mk = 'MK101', tahun = 2025, semester = 1
WHERE id_kelas = 101;

-- 5. KRS (~250.000 baris massal + baris deterministik untuk pengujian)
-- Setiap dari 50.000 mahasiswa mengambil 5 kelas berbeda (5 * 50.000 = 250.000 baris)
-- Distribusi tanggal tersebar antara 2024-01-01 s.d. 2026-06-30; ~90% AKTIF, ~10% BATAL.
INSERT INTO kampus.krs (nrp, id_kelas, tanggal_krs, status)
SELECT
    '23' || lpad(m::text, 5, '0'),
    1 + (((m * 7 + slot * 313) % 3000)),
    DATE '2024-01-10' + (((m + slot * 97) % 900))::int,
    CASE WHEN (m + slot) % 10 = 0 THEN 'BATAL' ELSE 'AKTIF' END
FROM generate_series(1, 50000) AS m
CROSS JOIN generate_series(1, 5) AS slot;

-- Data KRS deterministik untuk NRP uji (23001, 23002, 23003, 2304321, 12345)
INSERT INTO kampus.krs (nrp, id_kelas, tanggal_krs, status) VALUES
    ('23001',   101, DATE '2025-02-10', 'AKTIF'),
    ('23001',   102, DATE '2025-02-11', 'AKTIF'),
    ('23001',   103, DATE '2026-02-05', 'AKTIF'),
    ('23001',   104, DATE '2026-02-18', 'BATAL'),
    ('23002',   101, DATE '2025-02-10', 'AKTIF'),
    ('23002',   102, DATE '2026-02-12', 'AKTIF'),
    ('23003',   101, DATE '2025-02-12', 'AKTIF'),
    ('2304321', 101, DATE '2025-02-14', 'AKTIF'),
    ('2304321', 202, DATE '2026-02-15', 'AKTIF'),
    ('12345',   101, DATE '2025-02-10', 'AKTIF'),
    ('12345',   105, DATE '2025-08-20', 'AKTIF'),
    ('12345',   210, DATE '2026-02-03', 'AKTIF'),
    ('12345',   211, DATE '2026-02-14', 'AKTIF'),
    ('12345',   212, DATE '2026-02-22', 'AKTIF'),
    ('12345',   213, DATE '2026-02-25', 'BATAL');

-- Tambahan mahasiswa tanpa nilai di kelas 101 (tahun 2025 sem 1) untuk latihan audit nilai
INSERT INTO kampus.krs (nrp, id_kelas, tanggal_krs, status)
SELECT
    '23' || lpad(g::text, 5, '0'),
    101,
    DATE '2025-02-15',
    'AKTIF'
FROM generate_series(1, 8) AS g;

-- 6. Nilai (~95% dari KRS sudah memiliki nilai; ~5% sengaja belum dinilai untuk latihan audit)
INSERT INTO kampus.nilai (id_krs, nilai_angka, status)
SELECT
    k.id_krs,
    angka,
    (angka >= 60)
FROM (
    SELECT
        id_krs,
        nrp,
        id_kelas,
        round((40 + ((id_krs * 37) % 61))::numeric, 2) AS angka
    FROM kampus.krs
) k
WHERE
    -- Biarkan 8 mahasiswa uji di kelas 101 & sekitar 5% KRS lain belum punya nilai
    NOT (k.id_kelas = 101 AND k.nrp BETWEEN '2300001' AND '2300008')
    AND (k.id_krs % 20 <> 0 OR k.nrp IN ('23001', '23002', '12345'));

-- Sinkronkan IPK awal beberapa mahasiswa uji (sisanya tetap NULL agar bisa diuji prosedur recalc_ipk)
UPDATE kampus.mahasiswa m
SET ipk = sub.calc_ipk
FROM (
    SELECT
        k.nrp,
        ROUND(4 * SUM(mk.sks * n.nilai_angka) / NULLIF(100 * SUM(mk.sks), 0), 2) AS calc_ipk
    FROM kampus.krs k
    JOIN kampus.nilai n ON n.id_krs = k.id_krs
    JOIN kampus.kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    JOIN kampus.mata_kuliah mk ON mk.kode_mk = kk.kode_mk
    WHERE k.nrp IN ('23001', '23002', '12345')
    GROUP BY k.nrp
) sub
WHERE m.nrp = sub.nrp;

-- 7. Presensi Raw (300.000 baris time-series terurut waktu + JSONB + point)
INSERT INTO kampus.presensi_raw (ts, nrp, id_kelas, device_id, status, extra, lokasi)
SELECT
    now() - ((300000 - g) * interval '1 minute'),
    '23' || lpad((1 + (g % 50000))::text, 5, '0'),
    1 + (g % 3000),
    'dev-' || (1 + (g % 50)),
    (ARRAY['IN', 'OUT', 'ERR'])[1 + (g % 3)],
    jsonb_build_object(
        'ip',
        CASE
            WHEN g % 10000 = 0 THEN '10.0.1.10'
            ELSE '10.0.' || ((g / 255) % 255) || '.' || (g % 255)
        END,
        'rfid', 'CARD-' || (100000 + (g % 50000))
    ),
    point((-7.27 + (g % 100) * 0.0001)::float8, (112.79 + (g % 100) * 0.0001)::float8)
FROM generate_series(1, 300000) AS g;

-- Pastikan ada data presensi_raw di rentang 7 hari terakhir untuk id_kelas = 100
UPDATE kampus.presensi_raw
SET id_kelas = 100
WHERE id >= 295000 AND id % 50 = 0;

-- 8. Inventaris awal (untuk latihan Trigger PL/pgSQL Bagian 5)
INSERT INTO kampus.barang (id_barang, nama, spesifikasi, jumlah, harga, satuan) VALUES
    (1, 'Router MikroTik RB750Gr3', '5x Gigabit Ethernet, RouterOS L4', 25, 950000.00, 'unit'),
    (2, 'Switch Managed 24-Port',   '24x Gigabit + 4x SFP+',             12, 3250000.00, 'unit'),
    (3, 'Kabel UTP Cat6 305m',      'Belden Original Roll 305m',         40, 1850000.00, 'roll'),
    (4, 'SSD NVMe 1TB Server',      'PCIe Gen4 Enterprise Read-Intensive', 18, 2100000.00, 'pcs'),
    (5, 'UPS 1200VA',               'Pure Sinewave Rackmount',           10, 2400000.00, 'unit');

-- Perbarui statistik & visibility map agar siap dipakai planner
VACUUM ANALYZE;

DO $$
DECLARE
    v_mhs  bigint;
    v_krs  bigint;
    v_nil  bigint;
    v_pres bigint;
BEGIN
    SELECT COUNT(*) INTO v_mhs  FROM kampus.mahasiswa;
    SELECT COUNT(*) INTO v_krs  FROM kampus.krs;
    SELECT COUNT(*) INTO v_nil  FROM kampus.nilai;
    SELECT COUNT(*) INTO v_pres FROM kampus.presensi_raw;
    RAISE NOTICE 'Seeding selesai -> mahasiswa: %, krs: %, nilai: %, presensi_raw: %',
        v_mhs, v_krs, v_nil, v_pres;
END $$;
