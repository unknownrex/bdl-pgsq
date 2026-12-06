# Bab 4 — Function & Volatilitas (`IMMUTABLE`, `STABLE`, `VOLATILE`)

Jika `PROCEDURE` dipakai untuk melakukan aksi lewat `CALL`, maka **`FUNCTION`** dirancang untuk **menghitung dan mengembalikan nilai** — baik satu nilai tunggal, satu baris, maupun banyak baris seperti tabel — sehingga bisa dipanggil langsung di dalam `SELECT`, `WHERE`, `JOIN`, bahkan di dalam definisi **Expression Index**.

Bab ini membahas tiga hal yang paling sering salah dipahami:

1. Bagaimana **membuat** function dan mengembalikan hasil dengan cara yang tepat.
2. Mengapa label **`IMMUTABLE` / `STABLE` / `VOLATILE`** bukan sekadar formalitas, tetapi menentukan apakah index bisa dipakai.
3. Mengapa memanggil function di dalam `SELECT` bisa menjadi jebakan **N+1 query**.

---

## 1. Anatomi `CREATE FUNCTION` dan Function Skalar

### Untuk Apa?

Function skalar dipakai ketika kamu butuh **satu nilai hasil perhitungan** yang bisa dipakai berulang di query:

- Menentukan lulus/tidak dari sebuah nilai.
- Mengubah angka menjadi huruf mutu.
- Menghitung IPK dari NRP.
- Menghitung diskon, PPN, atau kategori usia.

Karena bisa dipakai di `SELECT` dan `WHERE`, function harus **murni dan cepat** jika memungkinkan. Jika function membaca tabel, ia harus diberi label `STABLE`, bukan `IMMUTABLE`.

### Anatomi Sintaks & Cara Membuatnya

```text
CREATE OR REPLACE FUNCTION nama_function (
    parameter1 tipe [DEFAULT nilai_default],
    parameter2 tipe
)
RETURNS tipe_hasil
LANGUAGE plpgsql
[IMMUTABLE | STABLE | VOLATILE]
[STRICT]
[SECURITY INVOKER | SECURITY DEFINER]
[SET search_path = skema1, skema2]
AS $$
DECLARE
    -- variabel lokal
BEGIN
    -- logika
    RETURN nilai_hasil;
END;
$$;
```

Arti bagian penting:

- **`RETURNS tipe_hasil`**: tipe nilai yang dikembalikan. Bisa `boolean`, `numeric`, `text`, `TABLE(...)`, atau `SETOF tipe`.
- **`LANGUAGE plpgsql`**: bahasa badan function.
- **`IMMUTABLE`**: hasil hanya bergantung pada argumen dan tidak pernah berubah.
- **`STABLE`**: hasil konsisten dalam satu query/snapshot, tetapi boleh membaca tabel.
- **`VOLATILE`**: hasil bisa berubah kapan saja; default jika tidak ditulis.
- **`STRICT`**: jika ada argumen `NULL`, function langsung mengembalikan `NULL` tanpa menjalankan badan function.
- **`SECURITY DEFINER`**: berjalan dengan hak pemilik function.

### Contoh 1: Function Murni (`IMMUTABLE`)

```sql
SET search_path TO kampus, public;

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

**Expected Output:**

```text
 lulus1 | lulus2
--------+--------
 f      | t
(1 row)
```

**Bedah:**

- `IMMUTABLE` tepat karena `is_lulus(58)` akan **selalu** `false` dan `is_lulus(75)` selalu `true`, tidak peduli isi tabel.
- `RETURN p_nilai >= 60`: ekspresi boolean langsung menjadi nilai kembalian.
- Function ini bisa dipakai di `WHERE is_lulus(nilai_angka)` atau bahkan di Expression Index.

### Contoh 2: Default Parameter & Named Argument

```sql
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

SELECT nilai_mutu(65) AS default_65,
       nilai_mutu(p_nilai => 65, p_batas_lulus => 70) AS ketat_65;
```

**Expected Output:**

```text
 default_65 | ketat_65
------------+----------
 C          | D
(1 row)
```

**Bedah:**

- `DEFAULT 60`: jika pemanggil hanya memberi satu argumen, batas lulus dianggap 60.
- `nilai_mutu(65)` → `65 >= 60`, jadi `C` (dan `65 < 75`, jadi bukan `B`).
- `nilai_mutu(p_nilai => 65, p_batas_lulus => 70)` → `65 < 70`, lalu `65 >= 45`, jadi `D`.
- *Named argument* `=>` membuat pemanggilan lebih jelas, terutama saat ada banyak parameter bertipe sama.
- **Catatan:** contoh awal yang memakai `74` kurang tepat karena `74` menghasilkan `C` untuk kedua batas (60 dan 70). Gunakan `65` agar perbedaannya terlihat.

### Contoh 3: Function dengan `STRICT`

`STRICT` berguna jika `NULL` tidak masuk akal untuk diproses:

```sql
CREATE OR REPLACE FUNCTION judul_atas(p_teks text)
RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
    SELECT upper(p_teks);
$$;

SELECT judul_atas('basis data') AS hasil,
       judul_atas(NULL)        AS hasil_null;
```

**Expected Output:**

```text
    hasil    | hasil_null
-------------+------------
 BASIS DATA  |
(1 row)
```

Tanpa `STRICT`, function tetap menerima `NULL`; dengan `STRICT`, PostgreSQL langsung mengembalikan `NULL` tanpa menjalankan `upper(NULL)`.

---

## 2. Mengembalikan Banyak Baris: `RETURNS TABLE`, `RETURN QUERY`, dan `RETURN NEXT`

### Untuk Apa?

Function tidak selalu mengembalikan satu nilai. Kadang kita butuh **tabel hasil** yang bisa di-`SELECT * FROM function(...)` atau di-`JOIN`, misalnya:

- Ringkasan studi satu mahasiswa.
- Daftar nilai satu kelas.
- Transkrip lengkap.
- Deret angka atau hasil pencarian dinamis.

### Tiga Cara Mengembalikan Hasil

| Cara | Bentuk Kembalian | Kapan Dipakai |
| :--- | :--- | :--- |
| **`RETURN nilai`** | Satu nilai / satu baris | Function skalar (`RETURNS int`, `RETURNS text`). |
| **`RETURN QUERY`** | Banyak baris dari satu query | Paling umum untuk `RETURNS TABLE`/`SETOF`; query ditulis statis. |
| **`RETURN NEXT`** | Menambahkan satu baris per pemanggilan | Saat hasil dibentuk bertahap di dalam loop/percabangan. |
| **`RETURN QUERY EXECUTE`** | Banyak baris dari query dinamis | Saat nama tabel/kolom harus disusun saat runtime; gunakan `USING` agar aman. |

### A. `RETURNS TABLE` + `RETURN QUERY`

```sql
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
                THEN ROUND((4 * SUM(mk.sks * n.nilai_angka))
                           / (100 * SUM(mk.sks))::numeric, 2)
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

**Expected Output:**

```text
  nrp  |     nama     | total_sks | ipk
-------+--------------+-----------+------
 23001 | Budi Santoso |        12 | 3.13
(1 row)
```

**Bedah:**

- `RETURNS TABLE(nrp text, nama text, ...)`: mendefinisikan nama dan tipe kolom hasil. Di dalam badan function, nama-nama itu berfungsi seperti variabel output.
- `RETURN QUERY SELECT ...`: menjalankan query dan mengembalikan **semua barisnya**.
- `LEFT JOIN krs`: mahasiswa tetap muncul walaupun belum punya KRS.
- `LEFT JOIN nilai ... AND n.nilai_angka IS NOT NULL`: nilai kosong tidak ikut dihitung, tetapi baris KRS tetap ada.
- `COALESCE(SUM(mk.sks), 0)`: jika tidak ada KRS/nilai, total SKS menjadi `0`, bukan `NULL`.
- `CASE WHEN SUM(mk.sks) > 0`: mencegah pembagian nol saat mahasiswa belum punya nilai.
- `STABLE`: function hanya membaca tabel, tidak mengubah data, dan hasilnya konsisten dalam satu query.

> **Hati-hati:** `RETURNS TABLE` membuat nama kolom output sekaligus menjadi variabel PL/pgSQL. Jika nama kolom sama dengan kolom tabel (misalnya `nrp`), kualifikasikan kolom tabel dengan alias (`m.nrp`) agar tidak ambigu.

### B. `RETURN NEXT` untuk Hasil Bertahap

`RETURN NEXT` menambahkan **satu baris** ke hasil, lalu eksekusi berlanjut. Setelah loop selesai, function mengembalikan seluruh baris yang sudah dikumpulkan.

```sql
CREATE OR REPLACE FUNCTION angka_ganjil(p_batas int)
RETURNS SETOF int
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    i int;
BEGIN
    FOR i IN 1..p_batas LOOP
        IF i % 2 = 1 THEN
            RETURN NEXT i;   -- tambahkan satu baris hasil
        END IF;
    END LOOP;
END;
$$;

SELECT array_agg(x) AS hasil FROM angka_ganjil(7) AS x;
```

**Expected Output:**

```text
   hasil
-----------
 {1,3,5,7}
(1 row)
```

**Bedah:**

- `RETURNS SETOF int`: hasilnya kumpulan nilai `int`, bukan satu nilai.
- `RETURN NEXT i`: memasukkan `i` ke buffer hasil; function **tidak berhenti**.
- Setelah loop selesai, function berakhir dan seluruh buffer dikembalikan.
- `SELECT array_agg(x) FROM angka_ganjil(7) AS x`: memanggil function seperti tabel, lalu menggabungkan hasilnya menjadi array agar mudah ditampilkan.

**Perbedaan `RETURN QUERY` vs `RETURN NEXT`:**

- `RETURN QUERY` cocok saat hasil sudah berupa satu query utuh.
- `RETURN NEXT` cocok saat hasil dibentuk bertahap (loop, kondisi, atau gabungan beberapa query).
- Keduanya bisa dipakai dalam satu function, tetapi pastikan tipe barisnya cocok dengan `RETURNS TABLE`/`SETOF`.

### C. `RETURN QUERY EXECUTE` untuk Query Dinamis

Jika query baru bisa disusun saat runtime, gunakan `RETURN QUERY EXECUTE`:

```sql
CREATE OR REPLACE FUNCTION cari_mk(p_prefix text)
RETURNS TABLE(kode_mk text, nama_mk text)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY EXECUTE
        'SELECT kode_mk, nama_mk
         FROM kampus.mata_kuliah
         WHERE kode_mk ILIKE $1
         ORDER BY kode_mk'
        USING p_prefix || '%';
END;
$$;

SELECT * FROM cari_mk('MK10') LIMIT 3;
```

**Expected Output:**

```text
 kode_mk |          nama_mk
---------+----------------------------
 MK101   | Pemrograman Basis Data
 MK102   | Administrasi Basis Data
 MK103   | Data Warehouse & OLAP
(3 rows)
```

**Bedah:**

- `$1` adalah placeholder parameter; nilainya dikirim lewat `USING`.
- Jangan menyambung string dengan `||` untuk nilai input; itu membuka celah SQL Injection. Gunakan `USING` untuk **nilai**, dan `format('%I', ...)` untuk **identifier** (nama tabel/kolom).

### D. `rekap_kelas`: Bukti `LEFT JOIN` yang Menghasilkan `NULL`

```sql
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

SELECT * FROM rekap_kelas(101) ORDER BY nrp LIMIT 5;
```

**Expected Output:**

```text
   nrp   |      nama       | kode_mk | nilai_angka | lulus
---------+-----------------+---------+-------------+-------
 12345   | Mahasiswa 12345 | MK101   |       65.00 | t
 2300001 | Mahasiswa 1     | MK101   |             |
 2300002 | Mahasiswa 2     | MK101   |             |
 2300003 | Mahasiswa 3     | MK101   |             |
 2300004 | Mahasiswa 4     | MK101   |             |
(5 rows)
```

**Bedah:**

- `LEFT JOIN nilai`: mahasiswa yang belum punya nilai tetap muncul.
- `(n.nilai_angka >= 60) AS lulus`: jika `nilai_angka` NULL, hasilnya juga NULL (bukan `false`). Ini penting saat menghitung “berapa yang lulus”: gunakan `COUNT(*) FILTER (WHERE lulus IS TRUE)`, bukan `COUNT(*)`.
- `ORDER BY nrp` diberikan di pemanggilan, bukan di dalam function, agar function tetap fleksibel.

### E. `transkrip`: Menggabungkan Beberapa Mata Kuliah

```sql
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

SELECT * FROM transkrip('23001');
```

**Expected Output:**

```text
 kode_mk |        nama_mk         | sks | nilai_angka | mutu4
---------+------------------------+-----+-------------+-------
 MK0102  | Pemrograman PL/pgSQL   |   2 |       74.00 |  2.96
 MK0103  | Mata Kuliah 103        |   3 |       50.00 |  2.00
 MK0104  | Mata Kuliah 104        |   4 |       87.00 |  3.48
 MK101   | Pemrograman Basis Data |   3 |       98.00 |  3.92
(4 rows)
```

**Bedah:**

- `mutu4 = 4 * nilai_angka / 100`: pemetaan **proporsional**. Nilai 98 menjadi 3.92, bukan 4.00.
- Ini berbeda dari `konversi_mutu`/`nilai_mutu` yang memakai **huruf mutu diskret** (A=4, B=3, dst.). Jelaskan metode mana yang dipakai dosen/aplikasi; jangan mencampur keduanya dalam satu perhitungan IPK.
- `ORDER BY mk.kode_mk` di dalam function membuat urutan transkrip stabil.

---

## 3. Sifat Function: `IMMUTABLE`, `STABLE`, dan `VOLATILE`

### Untuk Apa?

Label volatilitas memberi tahu **planner** seberapa bebas ia boleh menyederhanakan atau mengulang pemanggilan function. Label yang salah bukan hanya soal “gaya”: ia bisa membuat query **tidak memakai index**, atau sebaliknya membuat hasil **salah** karena function dianggap konstan padahal membaca tabel.

### Perbandingan

| Kategori | Arti | Boleh Baca Tabel? | Boleh Ubah Data? | Dampak ke Planner & Index |
| :--- | :--- | :---: | :---: | :--- |
| **`IMMUTABLE`** | Input sama → output **pasti** sama selamanya. | **Tidak** | **Tidak** | Bisa dievaluasi saat planning (*constant folding*) dan **boleh dipakai di Expression Index**. |
| **`STABLE`** | Konsisten dalam satu query/snapshot; boleh membaca tabel. | **Ya** | **Tidak** | Boleh di-*cache* per query; **index masih bisa dipakai** jika dibandingkan dengan kolom. |
| **`VOLATILE`** (default) | Bisa berubah kapan saja; boleh baca/tulis. | **Ya** | **Ya** | Dipanggil ulang per baris; **memblokir Index Scan** jika dipakai di `WHERE` terhadap kolom terindeks. |

### Aturan Praktis

- **`IMMUTABLE`** hanya untuk function murni: `is_lulus`, `nilai_mutu`, `konversi_mutu`, `lower`, `upper`, operasi matematika.
- **`STABLE`** untuk function yang hanya membaca tabel: `hitung_ipk`, `ringkas_mahasiswa`, `rekap_kelas`, `transkrip`.
- **`VOLATILE`** untuk function yang mengubah data, memakai `now()`, `random()`, `nextval()`, atau menulis audit log.

> **Jangan pernah** memberi label `IMMUTABLE` pada function yang membaca tabel hanya agar bisa dipakai di index. Jika isi tabel berubah, index bisa menyimpan hasil lama yang salah. PostgreSQL tidak bisa mendeteksi kecurangan ini.

### Bukti 1: Expression Index Menolak Function Non-Immutable

```sql
BEGIN;
DROP INDEX IF EXISTS kampus.idx_demo_stable_pl;

CREATE OR REPLACE FUNCTION demo_stable_pl(x numeric)
RETURNS numeric
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN x + 1;
END;
$$;

-- Akan gagal: function STABLE tidak boleh dipakai di index expression.
CREATE INDEX idx_demo_stable_pl
ON kampus.nilai ((demo_stable_pl(nilai_angka)));
ROLLBACK;
```

**Expected Output:**

```text
DROP INDEX
CREATE FUNCTION
ERROR:  functions in index expression must be marked IMMUTABLE
ROLLBACK
```

> **Nuansa:** Function SQL sederhana seperti `LANGUAGE sql AS 'SELECT x + 1'` bisa **di-inline** oleh planner sehingga ekspresinya berubah menjadi aritmetika murni. Karena itu, untuk melihat aturan ini dengan jelas, gunakan function PL/pgSQL seperti contoh di atas. Aturan konseptualnya tetap: **index expression harus immutable**.

### Bukti 2: `STABLE` vs `VOLATILE` di `WHERE`

Siapkan index pada `krs(tanggal_krs)`, lalu bandingkan dua function yang sama-sama mengembalikan tanggal, tetapi berbeda label:

```sql
BEGIN;
DROP INDEX IF EXISTS kampus.idx_krs_tgl_demo;
CREATE INDEX idx_krs_tgl_demo ON kampus.krs(tanggal_krs);
ANALYZE kampus.krs;

CREATE OR REPLACE FUNCTION batas_stable()
RETURNS date
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN DATE '2026-02-01';
END;
$$;

CREATE OR REPLACE FUNCTION batas_volatile()
RETURNS date
LANGUAGE plpgsql
VOLATILE
AS $$
BEGIN
    RETURN DATE '2026-02-01';
END;
$$;

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM kampus.krs
WHERE tanggal_krs >= batas_stable();

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM kampus.krs
WHERE tanggal_krs >= batas_volatile();
ROLLBACK;
```

**Expected Output (diringkas):**

```text
-- STABLE: index dipakai
Aggregate  (actual time=4.095..4.096 rows=1 loops=1)
  Buffers: shared hit=2 read=38
  ->  Index Only Scan using idx_krs_tgl_demo on krs
        Index Cond: (tanggal_krs >= batas_stable())
        Heap Fetches: 8
        Buffers: shared hit=2 read=38

-- VOLATILE: index tidak dipakai
Aggregate  (actual time=67.437..67.438 rows=1 loops=1)
  Buffers: shared hit=2084
  ->  Seq Scan on krs
        Filter: (tanggal_krs >= batas_volatile())
        Rows Removed by Filter: 209268
        Buffers: shared hit=2084
```

**Mengapa berbeda?**

- `STABLE` boleh dievaluasi **sekali** di awal query, lalu nilainya dipakai sebagai batas index. Planner dapat membentuk `Index Cond`.
- `VOLATILE` dianggap bisa berubah **setiap baris**, sehingga tidak boleh dianggap konstanta. Planner terpaksa membaca seluruh tabel dan memanggil function per baris (`Filter`), bukan `Index Cond`.
- Perhatikan metrik yang stabil: **`Buffers`** dan **bentuk plan**. Angka `actual time` bisa berbeda tergantung mesin/cache; jangan hafalkan milidetiknya.

> **`now()` vs `random()`:** `now()` adalah `STABLE` (nilainya tetap dalam satu transaksi), sedangkan `random()` adalah `VOLATILE` (berubah setiap panggilan). Itulah sebabnya `now()` aman dipakai di `WHERE` dan index, tetapi `random()` tidak.

### Bukti 3: Function yang Menulis Log Harus `VOLATILE`

```sql
CREATE OR REPLACE FUNCTION ipk_mahasiswa(p_nrp text)
RETURNS numeric(4,2)
LANGUAGE plpgsql
VOLATILE   -- karena blok EXCEPTION melakukan INSERT ke audit_log
AS $$
DECLARE
    v_ipk numeric(4,2);
BEGIN
    SELECT
        CASE
            WHEN SUM(mk.sks) > 0
                THEN ROUND((4 * SUM(mk.sks * n.nilai_angka))
                           / (100 * SUM(mk.sks))::numeric, 2)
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

**Expected Output:**

```text
 ipk_mahasiswa
---------------
          3.13
(1 row)
```

Function ini **tidak boleh** `STABLE` karena blok `EXCEPTION` bisa melakukan `INSERT`. Perhatikan bahwa `ipk_mahasiswa` menghitung IPK keseluruhan, sedangkan `close_semester` di Bab 3 menghitung IPK per semester — keduanya menjawab pertanyaan berbeda.

---

## 4. Jebakan N+1: Memanggil Function di Dalam `SELECT`

### Untuk Apa Bagian Ini?

Bagian ini bukan mengajarkan fitur baru, melainkan **pola berbahaya** yang sering muncul saat function dipakai di `SELECT` pada tabel besar.

### Pola Bermasalah

```sql
-- 100 baris pertama: 100 kali pemanggilan function
EXPLAIN (ANALYZE, BUFFERS)
SELECT m.nrp, m.nama, ipk_mahasiswa(m.nrp) AS ipk
FROM mahasiswa m
LIMIT 100;
```

**Expected Output (diringkas):**

```text
Limit  (actual time=58.538..2963.608 rows=100 loops=1)
  Buffers: shared hit=362810
  ->  Seq Scan on mahasiswa m
        (actual time=58.536..2963.473 rows=100 loops=1)
Execution Time: 2964.482 ms
```

**Mengapa lambat?**

- `LIMIT 100` membatasi **baris hasil**, bukan jumlah kerja function. Function `ipk_mahasiswa` dipanggil **100 kali**.
- Setiap panggilan masuk-keluar konteks PL/pgSQL, lalu menjalankan query `JOIN` ke `krs`, `nilai`, `kelas_kuliah`, dan `mata_kuliah` untuk satu NRP.
- `EXPLAIN` hanya menampilkan `Seq Scan on mahasiswa`; kerja di dalam function **tidak terlihat** di plan utama. Inilah sebabnya pola ini mudah lolos dari pemeriksaan mata.

Jika query dijalankan untuk seluruh 50.004 mahasiswa, jumlah pemanggilan function menjadi 50.004 — bukan 100. Jangan menganggap hasil `LIMIT 100` mewakili biaya penuh.

### Solusi: Satu Query Set-Based

```sql
EXPLAIN (ANALYZE, BUFFERS)
WITH mhs AS (
    SELECT nrp, nama FROM mahasiswa LIMIT 100
)
SELECT
    m.nrp,
    m.nama,
    ROUND((4 * SUM(mk.sks * n.nilai_angka))
          / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk
FROM mhs m
LEFT JOIN krs k           ON k.nrp = m.nrp
LEFT JOIN nilai n         ON n.id_krs = k.id_krs AND n.nilai_angka IS NOT NULL
LEFT JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
LEFT JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
GROUP BY m.nrp, m.nama;
```

**Expected Output (diringkas):**

```text
GroupAggregate  (actual time=55.479..55.644 rows=100 loops=1)
  Buffers: shared hit=5128
  ->  Sort  (actual time=55.448..55.465 rows=508 loops=1)
        Sort Method: quicksort  Memory: 52kB
Execution Time: 55.5 ms
```

**Perbandingan:**

| Pendekatan | 100 baris | Buffer (`shared hit`) | Cara Kerja |
| :--- | ---: | ---: | :--- |
| N+1 (`ipk_mahasiswa` per baris) | **2.964 ms** | **362.810** | 100 query kecil berulang. |
| Set-based (`LEFT JOIN` + `GROUP BY`) | **55 ms** | **5.128** | Satu query agregat untuk semua baris. |

> **Catatan:** Angka waktu adalah **contoh run** pada mesin lab ini; angka buffer dan bentuk plan lebih stabil untuk dibandingkan. Jika menghitung seluruh 50.004 mahasiswa sekaligus, query set-based juga bisa memicu `HashAggregate` yang tumpah ke disk (`Batches > 1`, `temp read/written`) seperti yang dibahas di Bab 9. Tetap jauh lebih baik daripada 50.004 pemanggilan function.

### Kapan Function di `SELECT` Masih Wajar?

- Function murni yang sangat murah, misal `nilai_mutu(nilai_angka)` untuk 100 baris laporan.
- Function yang dipanggil sekali per query, bukan per baris.
- Function yang memang perlu efek samping (audit) dan jumlah barisnya kecil.

Untuk laporan besar, utamakan **set-based SQL**.

---

## 5. Hands-On Latihan

Buat dan uji tiga function berikut pada skema `kampus`:

1. **`konversi_mutu(p_nilai numeric)`** → mengembalikan huruf `'A'`, `'B'`, `'C'`, `'D'`, `'E'` (atau `NULL` jika input `NULL`). Tentukan volatilitasnya dengan tepat.
2. **`hitung_ipk(p_nrp text)`** → mengembalikan `numeric(4,2)` IPK mahasiswa dari seluruh nilai yang sudah terisi. Gunakan `STABLE`.
3. **`transkrip(p_nrp text)`** → Set-Returning Function (`RETURNS TABLE`) yang mengembalikan `kode_mk`, `nama_mk`, `sks`, `nilai_angka`, dan `mutu4` (angka mutu skala 4).

### Solusi Referensi

```sql
-- 1. konversi_mutu (IMMUTABLE)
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

-- 2. hitung_ipk (STABLE)
CREATE OR REPLACE FUNCTION hitung_ipk(p_nrp text)
RETURNS numeric(4,2)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_ipk numeric(4,2);
BEGIN
    SELECT ROUND((4 * SUM(mk.sks * n.nilai_angka))
                 / NULLIF(100 * SUM(mk.sks), 0), 2)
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
SELECT konversi_mutu(88) AS mutu88, hitung_ipk('23001') AS ipk23001;
SELECT * FROM transkrip('23001');
```

**Expected Output:**

```text
 mutu88 | ipk23001
--------+----------
 A      |     3.13
(1 row)

 kode_mk |        nama_mk         | sks | nilai_angka | mutu4
---------+------------------------+-----+-------------+-------
 MK0102  | Pemrograman PL/pgSQL   |   2 |       74.00 |  2.96
 MK0103  | Mata Kuliah 103        |   3 |       50.00 |  2.00
 MK0104  | Mata Kuliah 104        |   4 |       87.00 |  3.48
 MK101   | Pemrograman Basis Data |   3 |       98.00 |  3.92
(4 rows)
```

### Pertanyaan Cek Pemahaman

1. Mengapa `nilai_mutu` boleh `IMMUTABLE`, sedangkan `hitung_ipk` harus `STABLE`? Apa yang bisa salah jika `hitung_ipk` diberi label `IMMUTABLE` lalu dipakai di Expression Index?
2. Apa perbedaan hasil dan cara kerja `RETURN QUERY` dengan `RETURN NEXT`? Berikan satu situasi yang lebih cocok memakai `RETURN NEXT`.
3. Pada bukti `STABLE` vs `VOLATILE`, mengapa function `VOLATILE` membuat planner memilih `Seq Scan` walaupun ada index pada `tanggal_krs`?
4. Mengapa `LIMIT 100` tidak menyelamatkan query N+1 dari 100 pemanggilan function? Apa yang sebenarnya dibatasi oleh `LIMIT`?
5. Jika sebuah function SQL sederhana bisa di-inline, mengapa aturan “index expression harus `IMMUTABLE`” tetap penting? Kapan function tidak bisa di-inline?
