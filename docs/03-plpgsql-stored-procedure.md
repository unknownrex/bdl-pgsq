# Bab 3 — Stored Procedure: Parameter, Transaksi, dan Keamanan

Setelah memahami blok anonim (`DO $$`), sekarang kita membungkus logika ke dalam objek tersimpan permanen di database: **`PROCEDURE`**.

Di PostgreSQL (sejak versi 11+), `PROCEDURE` berbeda dari `FUNCTION`:
- **`PROCEDURE`** cocok untuk **aksi / orkestrasi DML** (mengubah data, memproses batch, menulis log), tidak mengembalikan nilai langsung dengan `RETURN nilai`, dan dipanggil memakai **`CALL nama_procedure(...)`**.
- **`FUNCTION`** cocok untuk **komputasi / mengembalikan nilai atau tabel** (`SELECT nama_function(...)`), dan tidak boleh melakukan `COMMIT`/`ROLLBACK` di dalamnya.

---

## 1. Membuat & Memanggil `PROCEDURE`

**Konteks:** BAAK ingin menandai status kelulusan (`status = true/false`) pada satu entri nilai berdasarkan `id_krs` (lulus jika `nilai_angka >= 60`).

```sql
SET search_path TO kampus, public;

CREATE OR REPLACE PROCEDURE set_lulus(IN p_id_krs bigint)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE nilai
    SET status = (nilai_angka >= 60)
    WHERE id_krs = p_id_krs;
END;
$$;

-- Memanggil procedure WAJIB pakai CALL (bukan SELECT)
CALL set_lulus(1);
```

---

## 2. Parameter `DEFAULT`, Named Argument (`=>`), dan `INOUT`

### A. `DEFAULT` & Named Argument (`=>`)

```sql
CREATE OR REPLACE PROCEDURE set_deadline(
    IN p_id_kelas bigint,
    IN p_hari     int DEFAULT 7
)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO deadline_krs(id_kelas, due_at, creator)
    VALUES (p_id_kelas, now() + make_interval(days => p_hari), current_user)
    ON CONFLICT (id_kelas) DO UPDATE
    SET due_at  = EXCLUDED.due_at,
        creator = EXCLUDED.creator;
END;
$$;

-- Pemanggilan memakai nilai default (7 hari)
CALL set_deadline(101);

-- Pemanggilan memakai named argument (urutan boleh dibalik, lebih mudah dibaca)
CALL set_deadline(p_hari => 14, p_id_kelas => 101);

SELECT * FROM deadline_krs WHERE id_kelas = 101;
```

> **Perhatikan `ON CONFLICT ... DO UPDATE` (Upsert):** Ini jauh lebih aman dan cepat daripada pola manual `SELECT ... IF FOUND THEN UPDATE ELSE INSERT` yang rentan *race condition* jika dua user memanggilnya bersamaan.

### B. Parameter `OUT` / `INOUT` untuk Mengembalikan Ringkasan

Meskipun `PROCEDURE` tidak punya `RETURNS`, kamu tetap bisa mengembalikan nilai melalui parameter **`OUT`** atau **`INOUT`**. Saat dipanggil dengan `CALL`, PostgreSQL mengembalikan 1 baris hasil berisi parameter `OUT`/`INOUT`.

```sql
CREATE OR REPLACE PROCEDURE recalc_ipk(
    IN    p_nrp       text,
    INOUT p_total_sks int DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_wsum numeric := 0;
BEGIN
    SELECT
        COALESCE(SUM(mk.sks), 0),
        COALESCE(SUM(mk.sks * n.nilai_angka), 0)
    INTO p_total_sks, v_wsum
    FROM krs k
    JOIN nilai n         ON n.id_krs = k.id_krs
    JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    WHERE k.nrp = p_nrp
      AND n.nilai_angka IS NOT NULL;

    UPDATE mahasiswa
    SET ipk = CASE
                  WHEN p_total_sks > 0 THEN ROUND((4 * v_wsum) / (100 * p_total_sks), 2)
                  ELSE NULL
              END
    WHERE nrp = p_nrp;
END;
$$;

-- Saat memanggil INOUT, sediakan nilai awal (atau NULL)
CALL recalc_ipk('23003', NULL);

SELECT nrp, nama, ipk FROM mahasiswa WHERE nrp = '23003';
```

---

## 3. Orkestrasi DML Batch + Penanganan Gagal

**Konteks:** Admin menginputkan KRS secara massal untuk satu kelas berdasarkan daftar NRP (`text[]`). Jika ada NRP yang sudah terdaftar di kelas tersebut (`unique_violation`) atau NRP-nya tidak ada di tabel `mahasiswa` (`foreign_key_violation`), proses tidak boleh berhenti total—cukup catat error ke `import_log` lalu lanjutkan ke NRP berikutnya.

Pertama, pastikan aturan unik `(nrp, id_kelas)` aktif di tabel `krs`:

```sql
ALTER TABLE kampus.krs
    DROP CONSTRAINT IF EXISTS uq_krs_nrp_kelas;
ALTER TABLE kampus.krs
    ADD CONSTRAINT uq_krs_nrp_kelas UNIQUE (nrp, id_kelas);
```

*(Catatan: `UNIQUE` constraint otomatis membuat B-Tree index unik di `(nrp, id_kelas)`. Jika nanti kamu ingin mengulang eksperimen indexing dari awal, jalankan `sql/02_reset_indexes.sql`.)*

```sql
CREATE OR REPLACE PROCEDURE daftar_krs_batch(
    IN p_id_kelas   bigint,
    IN p_daftar_nrp text[]
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_nrp text;
BEGIN
    FOREACH v_nrp IN ARRAY p_daftar_nrp LOOP
        BEGIN
            INSERT INTO krs(nrp, id_kelas, tanggal_krs, status)
            VALUES (v_nrp, p_id_kelas, CURRENT_DATE, 'AKTIF');
        EXCEPTION
            WHEN unique_violation OR foreign_key_violation THEN
                INSERT INTO import_log(nrp, id_kelas, err_state, err_msg)
                VALUES (v_nrp, p_id_kelas, SQLSTATE, SQLERRM);
        END;
    END LOOP;
END;
$$;

-- Uji: '23001' sudah ada di kelas 101 (unique_violation),
--      '99999' tidak ada di mahasiswa (foreign_key_violation),
--      '2300010' kemungkinan valid (atau sesuai data).
CALL daftar_krs_batch(101, ARRAY['23001', '99999', '2300010']);

SELECT * FROM import_log ORDER BY id DESC LIMIT 5;
```

> **WARNING (Biaya Performa Subtransaksi):** Setiap blok `BEGIN ... EXCEPTION ... END;` di dalam `LOOP` membuat **subtransaksi (*savepoint*)** internal! Untuk puluhan atau ratusan item masih aman, tetapi jika kamu meloop **100.000 baris** dengan blok `EXCEPTION` di dalamnya, transaksi ID (*XID*) bisa boros dan performanya anjlok. Untuk batch raksasa, jauh lebih cepat melakukan validasi dengan `INSERT INTO krs ... SELECT ... WHERE EXISTS (...) ON CONFLICT DO NOTHING`.

---

## 4. Kontrol Transaksi pada `PROCEDURE`

Salah satu keunggulan `PROCEDURE` dibanding `FUNCTION` adalah kemampuannya mengeksekusi `COMMIT` dan `ROLLBACK` di tengah proses (sangat berguna untuk *batch processing* besar agar log/progress per 1.000 baris bisa di-commit bertahap).

**Aturan Emas Transaksi di `PROCEDURE`:**
1. `PROCEDURE` hanya boleh menjalankan `COMMIT;` / `ROLLBACK;` jika **TIDAK** dipanggil di dalam blok transaksi eksplisit pemanggil (`BEGIN; CALL ...; COMMIT;`) dan **TIDAK** berada di dalam blok yang memiliki klausa `EXCEPTION`.
2. **Praktik paling aman:** Jika prosesmu bukan batch raksasa, **biarkan klien/aplikasi yang mengatur `BEGIN / COMMIT / ROLLBACK`**, jangan melakukan `COMMIT` diam-diam di dalam procedure.

Contoh procedure pengarsipan semester yang bersih dan *set-based* (tanpa loop):

```sql
CREATE OR REPLACE PROCEDURE close_semester(
    IN p_tahun    int,
    IN p_semester int
)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO rekap_nilai_arsip(tahun, semester, nrp, total_sks, ipk)
    SELECT
        kk.tahun,
        kk.semester,
        k.nrp,
        COALESCE(SUM(mk.sks), 0) AS total_sks,
        MAX(m.ipk)               AS ipk
    FROM kelas_kuliah kk
    JOIN krs k           ON k.id_kelas = kk.id_kelas
    JOIN nilai n         ON n.id_krs = k.id_krs
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    JOIN mahasiswa m     ON m.nrp = k.nrp
    WHERE kk.tahun = p_tahun
      AND kk.semester = p_semester
      AND n.nilai_angka IS NOT NULL
    GROUP BY kk.tahun, kk.semester, k.nrp;
END;
$$;

CALL close_semester(2025, 1);
SELECT * FROM rekap_nilai_arsip LIMIT 5;
```

---

## 5. Keamanan (`SECURITY DEFINER` vs `SECURITY INVOKER`)

Secara default, procedure/function berjalan sebagai **`SECURITY INVOKER`** (menggunakan hak akses si pemanggil). Kadang user biasa tidak boleh mengakses langsung tabel `audit_log`, tetapi aplikasi tetap harus bisa mencatat log melalui procedure khusus.

Solusinya adalah **`SECURITY DEFINER`** (berjalan menggunakan hak akses **pembuat/pemilik** procedure):

```sql
CREATE OR REPLACE PROCEDURE tulis_log(p_text text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kampus, pg_temp -- WAJIB kunci search_path agar aman dari hijacking!
AS $$
BEGIN
    INSERT INTO kampus.audit_log(msg) VALUES (p_text);
END;
$$;

-- Atur kepemilikan, beri izin ke role pemilik, & batasi akses publik ke tabel audit_log
GRANT USAGE ON SCHEMA kampus TO admin_role;
GRANT INSERT, SELECT ON kampus.audit_log TO admin_role;
GRANT USAGE, SELECT ON SEQUENCE kampus.audit_log_id_seq TO admin_role;
ALTER PROCEDURE tulis_log(text) OWNER TO admin_role;
REVOKE ALL ON kampus.audit_log FROM PUBLIC;

CALL tulis_log('Pengujian audit keamanan');
SELECT * FROM audit_log ORDER BY id DESC LIMIT 3;
```

> **Peringatan Keamanan:** Saat memakai `SECURITY DEFINER`, **wajib** mengunci `SET search_path = kampus, pg_temp` di header procedure (atau lewat `set_config`). Tanpa itu, user jahat bisa membuat tabel palsu di skema `public`/`pg_temp` untuk membajak eksekusi procedure berhak akses tinggi.

---

## 6. Hands-On Latihan

Kerjakan tiga latihan berikut pada database `bdl_uas_lab`:

1. **`drop_krs_safely(p_id_kelas bigint, p_nrp text)`**:
   Hapus KRS milik `p_nrp` pada `p_id_kelas` (catatan: karena `nilai.id_krs` memiliki `ON DELETE CASCADE`, nilai terkait otomatis terhapus, atau kamu bisa menghapus `nilai` secara eksplisit lebih dulu sebelum `krs`). Jika tidak ada baris yang terhapus (`ROW_COUNT = 0`), tampilkan `RAISE NOTICE`.
2. **`recalc_ipk_all()` (Wajib Set-Based!)**:
   Hitung ulang dan perbarui kolom `ipk` untuk **seluruh mahasiswa** yang memiliki nilai.
   - *Tantangan:* Jangan pakai `FOR r IN SELECT nrp FROM mahasiswa LOOP CALL recalc_ipk(...); END LOOP;` karena akan memicu **50.000+ query terpisah**! Gunakan **1 query `UPDATE ... FROM (...)`** (*set-based SQL*).

### Solusi Referensi

```sql
-- Latihan 1: drop_krs_safely
CREATE OR REPLACE PROCEDURE drop_krs_safely(
    IN p_id_kelas bigint,
    IN p_nrp      text
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_deleted int;
BEGIN
    DELETE FROM nilai n
    USING krs k
    WHERE n.id_krs = k.id_krs
      AND k.id_kelas = p_id_kelas
      AND k.nrp = p_nrp;

    DELETE FROM krs
    WHERE id_kelas = p_id_kelas
      AND nrp = p_nrp;

    GET DIAGNOSTICS v_deleted := ROW_COUNT;

    IF v_deleted = 0 THEN
        RAISE NOTICE 'Tidak ada KRS ditemukan untuk NRP % di kelas %.', p_nrp, p_id_kelas;
    ELSE
        RAISE NOTICE 'Berhasil menghapus % entri KRS untuk NRP % di kelas %.',
            v_deleted, p_nrp, p_id_kelas;
    END IF;
END;
$$;

-- Uji (misal pada NRP yang tidak mengambil kelas 101)
CALL drop_krs_safely(101, '99999');

-- Latihan 2: recalc_ipk_all() versi Set-Based (jauh lebih cepat dari loop!)
CREATE OR REPLACE PROCEDURE recalc_ipk_all()
LANGUAGE plpgsql
AS $$
DECLARE
    v_updated int;
BEGIN
    UPDATE mahasiswa m
    SET ipk = sub.ipk_baru
    FROM (
        SELECT
            k.nrp,
            ROUND((4 * SUM(mk.sks * n.nilai_angka)) / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk_baru
        FROM krs k
        JOIN nilai n         ON n.id_krs = k.id_krs
        JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
        JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
        WHERE n.nilai_angka IS NOT NULL
        GROUP BY k.nrp
    ) sub
    WHERE m.nrp = sub.nrp;

    GET DIAGNOSTICS v_updated := ROW_COUNT;
    RAISE NOTICE 'IPK berhasil diperbarui untuk % mahasiswa (set-based).', v_updated;
END;
$$;

CALL recalc_ipk_all();
```
