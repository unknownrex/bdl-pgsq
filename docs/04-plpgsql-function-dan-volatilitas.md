# Bab 4 — Function & Volatilitas (`IMMUTABLE`, `STABLE`, `VOLATILE`)

Jika `PROCEDURE` dipakai untuk melakukan aksi lewat `CALL`, maka **`FUNCTION`** dirancang untuk **menghitung dan mengembalikan nilai** (baik 1 nilai tunggal, 1 baris, maupun banyak baris seperti tabel) sehingga bisa dipanggil langsung di dalam `SELECT`, `WHERE`, `JOIN`, bahkan di dalam definisi **Expression Index**!

---

## 1. Jenis-Jenis `FUNCTION`

### A. Scalar Function (Mengembalikan 1 Nilai)

```sql
SET search_path TO kampus, public;

-- Contoh 1: Scalar sederhana
CREATE OR REPLACE FUNCTION is_lulus(p_nilai numeric)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
    RETURN p_nilai >= 60;
END;
$$;

SELECT is_lulus(58) AS lulus1, is_lulus(75) AS lulus2;
```

```sql
-- Contoh 2: Default Parameter & Named Argument
CREATE OR REPLACE FUNCTION nilai_mutu(
    p_nilai       numeric,
    p_batas_lulus numeric DEFAULT 60
)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
    IF p_nilai IS NULL THEN
        RETURN NULL;
    ELSIF p_nilai >= 85 THEN RETURN 'A';
    ELSIF p_nilai >= 75 THEN RETURN 'B';
    ELSIF p_nilai >= p_batas_lulus THEN RETURN 'C';
    ELSIF p_nilai >= 45 THEN RETURN 'D';
    ELSE RETURN 'E';
    END IF;
END;
$$;

SELECT nilai_mutu(74) AS mutu_default,
       nilai_mutu(p_nilai => 74, p_batas_lulus => 70) AS mutu_ketat;
```

### B. `RETURNS TABLE` & Set-Returning Function (SRF)

Ingin fungsi yang kembaliannya bisa di-`SELECT * FROM fungsi(...)` atau di-`JOIN` seperti tabel? Gunakan **`RETURNS TABLE(...)`** (atau `RETURNS SETOF tipe_tabel`).

```sql
-- Ringkasan 1 mahasiswa
CREATE OR REPLACE FUNCTION ringkas_mahasiswa(p_nrp text)
RETURNS TABLE(
    nrp       text,
    nama      text,
    total_sks int,
    ipk       numeric(4,2)
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT
        m.nrp,
        m.nama,
        COALESCE(SUM(mk.sks), 0)::int AS total_sks,
        CASE
            WHEN COALESCE(SUM(mk.sks), 0) > 0
                THEN ROUND((4 * SUM(mk.sks * n.nilai_angka)) / (100 * SUM(mk.sks))::numeric, 2)
            ELSE NULL
        END AS ipk
    FROM mahasiswa m
    LEFT JOIN krs k           ON k.nrp = m.nrp
    LEFT JOIN nilai n         ON n.id_krs = k.id_krs AND n.nilai_angka IS NOT NULL
    LEFT JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    LEFT JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    WHERE m.nrp = p_nrp
    GROUP BY m.nrp, m.nama;
END;
$$;

SELECT * FROM ringkas_mahasiswa('23001');
```

```sql
-- Set-Returning Function (SRF): daftar nilai satu kelas
CREATE OR REPLACE FUNCTION rekap_kelas(p_id_kelas bigint)
RETURNS TABLE(
    nrp         text,
    nama        text,
    kode_mk     text,
    nilai_angka numeric,
    lulus       boolean
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT
        k.nrp,
        m.nama,
        kk.kode_mk,
        n.nilai_angka,
        (n.nilai_angka >= 60) AS lulus
    FROM krs k
    JOIN mahasiswa m     ON m.nrp = k.nrp
    JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    LEFT JOIN nilai n    ON n.id_krs = k.id_krs
    WHERE k.id_kelas = p_id_kelas;
END;
$$;

SELECT * FROM rekap_kelas(101) LIMIT 10;
```

---

## 2. Sifat Fungsi & Dampaknya ke Optimasi (`IMMUTABLE` / `STABLE` / `VOLATILE`)

Ini adalah salah satu konsep **paling penting untuk optimasi query dan UAS**:

| Kategori | Arti | Boleh Baca Tabel? | Boleh Ubah Data? | Dampak ke Planner & Index |
| :--- | :--- | :--- | :--- | :--- |
| **`IMMUTABLE`** | Input sama → output **pasti** selalu sama selamanya (misal: `is_lulus(75)`, `lower(nama)`). | **Tidak boleh** | **Tidak** | Bisa dievaluasi 1x saat planning (*constant folding*) **DAN boleh dipakai pada Expression Index!** |
| **`STABLE`** | Output tetap konsisten **dalam 1 query/snapshot yang sama** (boleh `SELECT` tabel, misal `hitung_ipk('23001')`). | **Ya** | **Tidak** | Planner boleh men-*cache* hasil per input dan **menggunakan Index Scan** saat dipakai di `WHERE tanggal > fungsi_batas()`. |
| **`VOLATILE`** *(Default!)* | Output bisa berubah kapan saja meski di dalam 1 query (misal `random()`, `now()` atau DML `INSERT/UPDATE`). | **Ya** | **Ya** | **Paling lambat:** dipanggil ulang **untuk setiap baris** dan **memblokir Index Scan** bila dibandingkan di `WHERE`! |

> **UAS FOCUS (Kesalahan Fatal yang Sering Terjadi):**
> 1. Jika kamu membuat fungsi murni perhitungan seperti `nilai_mutu(p_nilai)` tetapi **lupa** menulis `IMMUTABLE` (sehingga default-nya `VOLATILE`), maka query `WHERE nilai_mutu(nilai_angka) = 'A'` akan memaksa fungsi dipanggil per baris dan **tidak pernah bisa diindeks** dengan Expression Index (`CREATE INDEX ... ON nilai(nilai_mutu(nilai_angka))` akan DITOLAK oleh PostgreSQL jika fungsinya bukan `IMMUTABLE`!).
> 2. Sebaliknya, **dilarang keras** memberi label `IMMUTABLE` pada fungsi yang membaca tabel (seperti `hitung_ipk(nrp)`) hanya demi mengejar cepat! Jika tabel `nilai` berubah, query bisa memakai hasil lama yang salah. Gunakan **`STABLE`** untuk fungsi yang hanya `SELECT` tabel.

---

## 3. Exception Handling & `SECURITY DEFINER` di `FUNCTION`

Berbeda dengan `PROCEDURE`, `FUNCTION` **tidak boleh** melakukan `COMMIT` atau `ROLLBACK`. Namun `FUNCTION` tetap bisa menangkap error dengan `EXCEPTION`:

```sql
CREATE OR REPLACE FUNCTION ipk_mahasiswa(p_nrp text)
RETURNS numeric(4,2)
LANGUAGE plpgsql
VOLATILE -- Karena di blok EXCEPTION melakukan INSERT ke audit_log (mengubah data!)
AS $$
DECLARE
    v_ipk numeric(4,2);
BEGIN
    SELECT
        CASE
            WHEN SUM(mk.sks) > 0
                THEN ROUND((4 * SUM(mk.sks * n.nilai_angka)) / (100 * SUM(mk.sks))::numeric, 2)
            ELSE NULL
        END
    INTO v_ipk
    FROM krs k
    JOIN nilai n         ON n.id_krs = k.id_krs
    JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    WHERE k.nrp = p_nrp
      AND n.nilai_angka IS NOT NULL;

    RETURN v_ipk;
EXCEPTION
    WHEN OTHERS THEN
        INSERT INTO audit_log(msg)
        VALUES (format('ipk_mahasiswa error [%s]: %s', p_nrp, SQLERRM));
        RETURN NULL;
END;
$$;

SELECT ipk_mahasiswa('23001');
```

*(Perhatikan: fungsi yang bisa melakukan `INSERT` di blok `EXCEPTION` wajib berstatus `VOLATILE`, bukan `STABLE`.)*

Untuk `SECURITY DEFINER` pada function, gunakan pola aman yang sama seperti procedure:

```sql
CREATE OR REPLACE FUNCTION tulis_audit(p_msg text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kampus, pg_temp
AS $$
BEGIN
    INSERT INTO kampus.audit_log(msg) VALUES (p_msg);
END;
$$;

GRANT USAGE ON SCHEMA kampus TO admin_role;
GRANT INSERT, SELECT ON kampus.audit_log TO admin_role;
GRANT USAGE, SELECT ON SEQUENCE kampus.audit_log_id_seq TO admin_role;
ALTER FUNCTION tulis_audit(text) OWNER TO admin_role;
REVOKE ALL ON kampus.audit_log FROM PUBLIC;
```

---

## 4. Bahaya Tersembunyi: Memanggil Function di `SELECT` / `WHERE` (N+1 Query)

Bayangkan kamu menulis query berikut pada 50.000 mahasiswa:

```sql
-- POLA BERMASALAH (N+1 di dalam DB!)
-- Dibatasi 100 baris agar pengujian cepat (tanpa LIMIT pada 50.000 baris akan sangat lambat!)
SELECT m.nrp, m.nama, ipk_mahasiswa(m.nrp) AS ipk
FROM mahasiswa m
LIMIT 100;
```

Meskipun terlihat ringkas di SQL, di balik layar PostgreSQL harus mengeksekusi fungsi PL/pgSQL `ipk_mahasiswa(...)` **sebanyak 50.000 kali** (50.000 kali masuk-keluar konteks PL/pgSQL + 50.000 kali `JOIN` ke `krs`, `nilai`, `kelas_kuliah`, `mata_kuliah`)!

Bandingkan dengan **1 query Set-Based**:

```sql
-- POLA OPTIMAL (Set-Based SQL)
SELECT
    m.nrp,
    m.nama,
    ROUND((4 * SUM(mk.sks * n.nilai_angka)) / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk
FROM mahasiswa m
LEFT JOIN krs k           ON k.nrp = m.nrp
LEFT JOIN nilai n         ON n.id_krs = k.id_krs AND n.nilai_angka IS NOT NULL
LEFT JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
LEFT JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
GROUP BY m.nrp, m.nama;
```

Query set-based hanya melakukan satu kali rencana eksekusi `Hash Join` / `HashAggregate` untuk seluruh data, jauh lebih cepat berkali-kali lipat!

---

## 5. Hands-On Latihan

Buat dan uji tiga fungsi berikut pada skema `kampus`:

1. **`konversi_mutu(p_nilai numeric)`** → mengembalikan huruf `'A'`, `'B'`, `'C'`, `'D'`, `'E'` (atau `NULL` jika input `NULL`). Pastikan sifat volatilitasnya tepat!
2. **`hitung_ipk(p_nrp text)`** → mengembalikan `numeric(4,2)` IPK mahasiswa (skala 0–4) dari seluruh nilai yang sudah terisi. Pastikan sifat volatilitasnya tepat (`STABLE`)!
3. **`transkrip(p_nrp text)`** → Set-Returning Function (`RETURNS TABLE`) yang mengembalikan `kode_mk`, `nama_mk`, `sks`, `nilai_angka`, dan `mutu4` (angka mutu skala 4, misal A=4.0, B=3.0, C=2.0, D=1.0, E=0.0 atau proporsional `ROUND(4 * nilai_angka / 100, 2)`).

### Solusi Referensi

```sql
-- 1. konversi_mutu (IMMUTABLE!)
CREATE OR REPLACE FUNCTION konversi_mutu(p_nilai numeric)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
    IF p_nilai IS NULL THEN RETURN NULL;
    ELSIF p_nilai >= 85 THEN RETURN 'A';
    ELSIF p_nilai >= 75 THEN RETURN 'B';
    ELSIF p_nilai >= 60 THEN RETURN 'C';
    ELSIF p_nilai >= 45 THEN RETURN 'D';
    ELSE RETURN 'E';
    END IF;
END;
$$;

-- 2. hitung_ipk (STABLE!)
CREATE OR REPLACE FUNCTION hitung_ipk(p_nrp text)
RETURNS numeric(4,2)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_ipk numeric(4,2);
BEGIN
    SELECT ROUND((4 * SUM(mk.sks * n.nilai_angka)) / NULLIF(100 * SUM(mk.sks), 0), 2)
    INTO v_ipk
    FROM krs k
    JOIN nilai n         ON n.id_krs = k.id_krs
    JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    WHERE k.nrp = p_nrp
      AND n.nilai_angka IS NOT NULL;

    RETURN v_ipk;
END;
$$;

-- 3. transkrip (STABLE + RETURNS TABLE)
CREATE OR REPLACE FUNCTION transkrip(p_nrp text)
RETURNS TABLE(
    kode_mk     text,
    nama_mk     text,
    sks         int,
    nilai_angka numeric(5,2),
    mutu4       numeric(3,2)
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT
        mk.kode_mk,
        mk.nama_mk,
        mk.sks,
        n.nilai_angka,
        ROUND((4 * n.nilai_angka / 100)::numeric, 2) AS mutu4
    FROM krs k
    JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    LEFT JOIN nilai n    ON n.id_krs = k.id_krs
    WHERE k.nrp = p_nrp
    ORDER BY mk.kode_mk;
END;
$$;

-- Pengujian
SELECT konversi_mutu(88), hitung_ipk('23001');
SELECT * FROM transkrip('23001');
```
