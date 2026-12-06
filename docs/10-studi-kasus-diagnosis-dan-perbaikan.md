# Bab 10 — 12 Studi Kasus Optimasi: Query Awal → Diagnosa → Perbaikan

Bab ini menerapkan konsep Bab 6–9 pada skema `kampus` (`bdl_uas_lab`, PostgreSQL 18.3). Setiap kasus dibaca dengan urutan:

1. **Query awal** — apa yang ditulis aplikasi.
2. **Gejala plan** — node apa yang muncul, berapa buffer/baris.
3. **Diagnosa** — penyebab mekanis, bukan sekadar “kurang index”.
4. **Perbaikan** — rewrite dan/atau index.
5. **Expected Output** — plan nyata setelah perbaikan.
6. **Cek pemahaman** — satu pertanyaan untuk menguji penalaran.

> **Saran praktik:** jalankan `psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql` sebelum memulai, agar kamu melihat transisi dari baseline. Angka waktu adalah satu run di mesin lab; **bentuk plan dan buffer** lebih stabil daripada milidetik.

---

## Kasus 1 — Pencarian KRS Satu Mahasiswa (`nrp`) Lambat

**Query awal:**

```sql
SELECT id_krs, nrp, tanggal_krs
FROM kampus.krs
WHERE nrp = '23001';
```

**Gejala plan (baseline):**

```text
 Gather  (actual time=18.544..34.702 rows=4.00 loops=1)
   Workers Launched: 1
   Buffers: shared hit=2084
   ->  Parallel Seq Scan on krs
         Filter: (nrp = '23001'::text)
         Rows Removed by Filter: 125010
         Buffers: shared hit=2084
 Execution Time: 34.789 ms
```

**Diagnosa:** Foreign Key `krs.nrp` **tidak otomatis membuat index**. Satu mahasiswa hanya punya ~4–7 KRS, tetapi PostgreSQL harus membaca 2.084 halaman (≈16 MB) dan membuang hampir seluruh 250.023 baris.

**Perbaikan:**

```sql
CREATE INDEX IF NOT EXISTS idx_krs_nrp ON kampus.krs(nrp);
ANALYZE kampus.krs;
```

**Expected Output:**

```text
 Index Scan using idx_krs_nrp on krs
   (cost=0.42..23.88 rows=5 width=20)
   (actual time=0.048..0.049 rows=4.00 loops=1)
   Index Cond: (nrp = '23001'::text)
   Index Searches: 1
   Buffers: shared hit=1 read=3
 Execution Time: 0.064 ms
```

Buffer turun dari **2.084** menjadi **4**; waktu dari **34,789 ms** menjadi **0,064 ms**.

**Cek:** Mengapa `Rows Removed by Filter` bisa mencapai 125.010 per worker, dan mengapa angka itu tidak muncul lagi setelah index dibuat?

---

## Kasus 2 — Filter Tanggal Memakai `EXTRACT`

**Query awal:**

```sql
SELECT COUNT(*)
FROM kampus.krs
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2;
```

**Gejala plan:**

```text
 Finalize Aggregate  (actual time=35.105..40.410 rows=1.00 loops=1)
   Buffers: shared hit=4 read=226
   ->  Parallel Index Only Scan using idx_krs_tanggal on krs
         Filter: ((EXTRACT(year FROM tanggal_krs) = '2026'::numeric)
                  AND (EXTRACT(month FROM tanggal_krs) = '2'::numeric))
         Rows Removed by Filter: 80744
         Heap Fetches: 63
 Execution Time: 40.481 ms
```

**Diagnosa:** `EXTRACT(...)` membungkus kolom. B-Tree menyimpan `tanggal_krs` utuh, bukan hasil `EXTRACT`, sehingga tidak ada **`Index Cond`**. Planner masih bisa memakai `Index Only Scan`, tetapi ia memindai hampir seluruh index lalu membuang ~80.744 baris per worker.

**Perbaikan (SARGable):**

```sql
CREATE INDEX IF NOT EXISTS idx_krs_tanggal ON kampus.krs(tanggal_krs);
ANALYZE kampus.krs;

SELECT COUNT(*)
FROM kampus.krs
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01';
```

**Expected Output:**

```text
 Aggregate  (actual time=0.622..0.622 rows=1.00 loops=1)
   Buffers: shared hit=11
   ->  Index Only Scan using idx_krs_tanggal on krs
         Index Cond: ((tanggal_krs >= '2026-02-01'::date)
                      AND (tanggal_krs < '2026-03-01'::date))
         Heap Fetches: 8
         Index Searches: 1
         Buffers: shared hit=11
 Execution Time: 0.644 ms
```

Hasil tetap 7.792 baris, tetapi buffer turun dari `hit=4 read=226` menjadi `hit=11`, dan waktu dari **40,481 ms** menjadi **0,644 ms**.

**Cek:** Mengapa `EXTRACT` masih bisa memakai `Index Only Scan`, tetapi tetap jauh lebih mahal daripada rentang tanggal?

---

## Kasus 3 — `ORDER BY ... LIMIT` Masih Memunculkan `Sort`

**Query awal:**

```sql
SELECT id_krs, tanggal_krs, id_kelas
FROM kampus.krs
WHERE nrp = '12345'
ORDER BY tanggal_krs DESC, id_krs DESC
LIMIT 10;
```

**Gejala plan (hanya index `nrp`):**

```text
 Limit  (actual time=0.124..0.125 rows=6.00 loops=1)
   ->  Sort  (actual time=0.122..0.122 rows=6.00 loops=1)
         Sort Key: tanggal_krs DESC, id_krs DESC
         Sort Method: quicksort  Memory: 25kB
         ->  Index Scan using idx_krs_nrp_inc on krs
               Index Cond: (nrp = '12345'::text)
 Execution Time: 0.148 ms
```

**Diagnosa:** Index `(nrp)` hanya membantu `WHERE`; ia tidak menyediakan urutan `tanggal_krs DESC, id_krs DESC`. PostgreSQL mengambil semua KRS mahasiswa, lalu menyortirnya.

**Perbaikan (composite index sesuai `WHERE` + `ORDER BY`):**

```sql
CREATE INDEX IF NOT EXISTS idx_krs_nrp_tgl_id
ON kampus.krs (nrp, tanggal_krs DESC, id_krs DESC);
ANALYZE kampus.krs;
```

**Expected Output:**

```text
 Limit  (actual time=0.066..0.068 rows=6.00 loops=1)
   Buffers: shared hit=1 read=3
   ->  Index Scan using idx_krs_nrp_tgl_id on krs
         Index Cond: (nrp = '12345'::text)
 Execution Time: 0.079 ms
```

Node `Sort` hilang. PostgreSQL mengambil 10 entri teratas yang sudah terurut dari index lalu berhenti (*top-N stop*).

**Cek:** Mengapa urutan kolom `(nrp, tanggal_krs DESC, id_krs DESC)` harus mengikuti pola *equality → sort → range*?

---

## Kasus 4 — Pencarian Nama Case-Insensitive `lower(nama)`

**Query awal:**

```sql
SELECT nrp, nama
FROM kampus.mahasiswa
WHERE lower(nama) = 'mahasiswa 12345';
```

**Diagnosa:** Index B-Tree biasa pada `(nama)` menyimpan nilai asli, bukan `lower(nama)`. Predikat `lower(nama) = ...` tidak cocok dengan kunci index biasa.

**Perbaikan (expression index):**

```sql
CREATE INDEX IF NOT EXISTS idx_mhs_lower_nama
ON kampus.mahasiswa (lower(nama));
ANALYZE kampus.mahasiswa;
```

**Expected Output:**

```text
 Index Scan using idx_mhs_lower_nama on mahasiswa
   (cost=0.29..8.31 rows=1 width=22)
   (actual time=0.081..0.083 rows=2.00 loops=1)
   Index Cond: (lower(nama) = 'mahasiswa 12345'::text)
   Index Searches: 1
   Buffers: shared hit=2 read=2
 Execution Time: 0.118 ms
```

Ekspresi di index harus **persis sama** dengan ekspresi di query. `lower(nama)` cocok untuk `=`, tetapi **tidak** menyelesaikan `ILIKE '%moko%'`; untuk wildcard di depan gunakan GIN trigram.

**Cek:** Mengapa expression index `lower(nama)` tidak membantu `WHERE nama ILIKE '%budi%'`?

---

## Kasus 5 — `JOIN ... DISTINCT` untuk Mengecek Keberadaan

**Query awal:**

```sql
SELECT DISTINCT m.nrp, m.nama
FROM kampus.mahasiswa m
JOIN kampus.krs k ON k.nrp = m.nrp
WHERE k.status = 'AKTIF';
```

**Gejala plan:**

```text
 HashAggregate  (actual time=198.500..205.279 rows=50004.00 loops=1)
   Group Key: m.nrp, m.nama
   Batches: 1  Memory Usage: 3097kB
   Buffers: shared hit=2501
   ->  Hash Join  (actual rows=225021.00 loops=1)
         Hash Cond: (k.nrp = m.nrp)
         ->  Seq Scan on krs k
               Filter: (status = 'AKTIF'::text)
               Rows Removed by Filter: 25002
               Buffers: shared hit=2084
         ->  Hash  (actual rows=50004.00 loops=1)
               Buckets: 65536  Batches: 1  Memory Usage: 3236kB
 Execution Time: 208.309 ms
```

**Diagnosa:** Join menghasilkan **225.021 pasangan** sebelum `HashAggregate` membuang duplikat menjadi 50.004 baris. Tujuan bisnis sebenarnya hanya “punya minimal satu KRS aktif”.

**Perbaikan (`EXISTS`):**

```sql
SELECT m.nrp, m.nama
FROM kampus.mahasiswa m
WHERE EXISTS (
    SELECT 1
    FROM kampus.krs k
    WHERE k.nrp = m.nrp
      AND k.status = 'AKTIF'
);
```

**Expected Output:**

```text
 Hash Join  (actual time=120.388..149.559 rows=50004.00 loops=1)
   Hash Cond: (m.nrp = k.nrp)
   Buffers: shared hit=2501
   ->  Seq Scan on mahasiswa m  (actual rows=50004.00 loops=1)
   ->  Hash  (actual rows=50004.00 loops=1)
         Buckets: 65536  Batches: 1  Memory Usage: 2466kB
         ->  HashAggregate  (actual rows=50004.00 loops=1)
               Group Key: k.nrp
               Batches: 1  Memory Usage: 2329kB
               ->  Seq Scan on krs k
                     Filter: (status = 'AKTIF'::text)
                     Rows Removed by Filter: 25002
 Execution Time: 151.997 ms
```

Pada run ini: **208,309 ms → 151,997 ms**, buffer sama-sama 2.501. Perhatikan: planner **tidak** memilih `Nested Loop Semi Join`; ia memilih `Hash Join` + `HashAggregate`. `EXISTS` tetap lebih tepat secara semantik dan menghindari duplikat di level atas, tetapi kecepatannya tetap harus diukur.

**Cek:** Kapan `EXISTS` bisa berhenti lebih awal, dan mengapa pada plan di atas ia belum benar-benar berhenti di kecocokan pertama?

---

## Kasus 6 — Partial Index pada Data Mayoritas (`status = 'AKTIF'`)

**Query awal:**

```sql
SELECT id_krs, id_kelas
FROM kampus.krs
WHERE nrp = '23001' AND status = 'BATAL';
```

**Pertanyaan diagnosis:** Apakah `CREATE INDEX ... ON krs(nrp) WHERE status = 'AKTIF'` menguntungkan?

**Analisis:** Pada dataset ini, sekitar **90%** baris berstatus `AKTIF` dan hanya **10%** `BATAL`. Ukuran index:

| Index | Predikat | Ukuran |
| :--- | :--- | ---: |
| `idx_krs_nrp` | semua baris | **2.872 kB** |
| `idx_krs_aktif_nrp` | `WHERE status = 'AKTIF'` | **2.648 kB** |
| `idx_krs_batal_nrp` | `WHERE status = 'BATAL'` | **568 kB** |

Partial index untuk `AKTIF` hampir sebesar index penuh → penghematan ruang hampir nol. Partial index untuk minoritas `BATAL` jauh lebih kecil.

**Perbaikan:**

```sql
CREATE INDEX IF NOT EXISTS idx_krs_batal_nrp
ON kampus.krs(nrp)
WHERE status = 'BATAL';
ANALYZE kampus.krs;
```

**Expected Output:**

```text
 Index Scan using idx_krs_batal_nrp on krs
   (cost=0.29..8.30 rows=1 width=16)
   (actual time=0.123..0.124 rows=1.00 loops=1)
   Index Cond: (nrp = '23001'::text)
   Index Searches: 1
   Buffers: shared hit=1 read=2
 Execution Time: 0.159 ms
```

Query **wajib** menyertakan `status = 'BATAL'` agar partial index dipakai. Jika predikatnya dihilangkan, planner tidak bisa membuktikan bahwa semua baris yang dicari ada di index.

**Cek:** Mengapa partial index `WHERE status = 'AKTIF'` tidak menghemat banyak, meskipun `status` hanya punya dua nilai?

---

## Kasus 7 — Mengagregasi KRS Sebelum `JOIN`

**Query awal:**

```sql
SELECT p.nama_prodi, COUNT(*) AS total_krs_aktif
FROM kampus.krs k
JOIN kampus.mahasiswa m ON m.nrp = k.nrp
JOIN kampus.prodi p     ON p.id_prodi = m.id_prodi
WHERE k.status = 'AKTIF'
GROUP BY p.nama_prodi;
```

**Gejala plan (diringkas):**

```text
 Finalize GroupAggregate  (actual time=190.931..196.698 rows=9.00 loops=1)
   Buffers: shared hit=2928
   ->  Gather Merge
         ->  Sort  (Sort Key: p.nama_prodi)
               Sort Method: quicksort  Memory: 25kB
               ->  Partial HashAggregate
                     ->  Hash Join  (actual rows=112510.50 loops=2)
                           ->  Parallel Seq Scan on krs k
                                 Filter: (status = 'AKTIF'::text)
                           ->  Hash  (actual rows=50004.00 loops=2)
                                 ->  Seq Scan on mahasiswa m
 Execution Time: 197.235 ms
```

**Diagnosa:** `krs` dan `mahasiswa` di-join **sebelum** agregasi. Setiap mahasiswa punya beberapa KRS, sehingga join menghasilkan ~225.021 baris yang harus diagregasi dan diurutkan per prodi.

**Kandidat perbaikan (pre-agregasi di CTE):**

```sql
WITH per_mhs AS (
    SELECT nrp, COUNT(*) AS jml
    FROM kampus.krs
    WHERE status = 'AKTIF'
    GROUP BY nrp
)
SELECT p.nama_prodi, SUM(pm.jml) AS total_krs_aktif
FROM per_mhs pm
JOIN kampus.mahasiswa m ON m.nrp = pm.nrp
JOIN kampus.prodi p     ON p.id_prodi = m.id_prodi
GROUP BY p.nama_prodi;
```

**Expected Output (diringkas):**

```text
 HashAggregate  (actual time=107.419..107.424 rows=9.00 loops=1)
   Buffers: shared hit=2502
   ->  Hash Join  (actual rows=50004.00 loops=1)
         ->  Hash Join  (actual rows=50004.00 loops=1)
               ->  HashAggregate  (actual rows=50004.00 loops=1)
                     Group Key: krs.nrp
                     ->  Seq Scan on krs
                           Filter: (status = 'AKTIF'::text)
                           Rows Removed by Filter: 25002
         ->  Hash  (actual rows=50004.00 loops=1)
               ->  Seq Scan on mahasiswa m
 Execution Time: 108.248 ms
```

**Catatan kritis:** Pada dataset ini satu mahasiswa hanya punya ~4–5 KRS, jadi pre-agregasi **tidak selalu** menang dramatis. Empat run menunjukkan:

- query awal: **94–155 ms**,
- pre-agregasi: **98–126 ms**.

Buffer turun dari 2.928 menjadi 2.502, dan plan menjadi serial (tanpa `Gather Merge`). Keuntungan besar baru muncul jika satu mahasiswa punya puluhan/ratusan baris fakta, atau jika join menghasilkan ledakan baris yang jauh lebih besar. Selalu bandingkan hasil `COUNT(*)` dan `SUM` agar semantik tidak berubah—terutama pada `LEFT JOIN`.

**Cek:** Mengapa pre-agregasi bisa mengubah hasil pada `LEFT JOIN` dengan `COUNT(*)`? Kapan ia justru menambah biaya?

---

## Kasus 8 — Pagination Halaman ke-10.001 (`OFFSET 200000`)

**Query awal:**

```sql
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
ORDER BY id_krs
LIMIT 20 OFFSET 200000;
```

**Gejala plan:**

```text
 Limit  (actual time=... rows=20.00 loops=1)
   Buffers: shared hit=2216
   ->  Index Scan using krs_pkey on krs
         (actual rows=200020.00 loops=1)
 Execution Time: 32.747 ms
```

**Diagnosa:** `OFFSET 200000` tidak “melompat”; executor tetap membaca dan membuang 200.000 baris sebelum mengirim 20 baris.

**Perbaikan (keyset pagination):**

```sql
-- id_krs terakhir dari halaman sebelumnya = 200000
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
WHERE id_krs > 200000
ORDER BY id_krs
LIMIT 20;
```

**Expected Output:**

```text
 Limit  (actual time=0.012..0.020 rows=20.00 loops=1)
   Buffers: shared hit=3 read=4
   ->  Index Scan using krs_pkey on krs
         Index Cond: (id_krs > 200000)
         Index Searches: 1
 Execution Time: 0.032 ms
```

Buffer turun dari **2.216** menjadi **7**; waktu dari **32,747 ms** menjadi **0,032 ms**.

**Catatan semantik:** `OFFSET 200000` dan `WHERE id_krs > 200000` tidak selalu identik jika ada baris yang dihapus. `OFFSET` menghitung baris hasil saat ini; keyset memakai nilai kunci. Jelaskan trade-off ini saat menjawab soal.

**Cek:** Mengapa keyset pagination tidak bisa dipakai begitu saja jika `ORDER BY` memakai kolom yang tidak unik?

---

## Kasus 9 — `HAVING` vs `WHERE`: Kebenaran Semantik Sebelum Kinerja

**Query awal (bermasalah):**

```sql
SELECT id_kelas, COUNT(*)
FROM kampus.krs
GROUP BY id_kelas, tanggal_krs
HAVING tanggal_krs >= DATE '2026-02-01'
   AND tanggal_krs <  DATE '2026-03-01'
   AND COUNT(*) >= 2;
```

**Gejala plan:**

```text
 HashAggregate  (actual time=2.859..3.021 rows=1400.00 loops=1)
   Group Key: id_kelas, tanggal_krs
   Filter: (count(*) >= 2)
   Batches: 1  Memory Usage: 281kB
   Rows Removed by Filter: 8
   Buffers: shared hit=370
   ->  Bitmap Heap Scan on krs
         Recheck Cond: ((tanggal_krs >= '2026-02-01'::date)
                       AND (tanggal_krs < '2026-03-01'::date))
         actual rows=7792.00 loops=1
         Heap Blocks: exact=361
         Buffers: shared hit=370
         ->  Bitmap Index Scan on idx_krs_tanggal
               Index Cond: ((tanggal_krs >= '2026-02-01'::date)
                            AND (tanggal_krs < '2026-03-01'::date))
 Execution Time: 3.195 ms
```

**Diagnosa:** Masalah utamanya **semantik**, bukan otomatis “memaksa scan 250.000 baris”. Karena `tanggal_krs` adalah kolom grup, PostgreSQL dapat mendorong predikat tanggal ke scan (`Bitmap Heap Scan`) sehingga hanya 7.792 baris yang diproses. Tetapi hasilnya **tetap salah**: `GROUP BY id_kelas, tanggal_krs` memecah satu kelas menjadi banyak baris per tanggal. Satu kelas dengan 12 peserta tersebar di beberapa tanggal tidak akan muncul sebagai “12 peserta”.

Perhatikan juga: filter `COUNT(*) >= 2` tetap di `Filter` setelah agregasi—itu memang pekerjaan `HAVING`. Predikat tanggal, sebaliknya, lebih tepat di `WHERE` karena menyaring **baris mentah**, bukan hasil agregat.

**Perbaikan:**

```sql
SELECT id_kelas, COUNT(*) AS peserta
FROM kampus.krs
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01'
GROUP BY id_kelas
HAVING COUNT(*) >= 2;
```

**Expected Output:**

```text
 HashAggregate  (actual time=1.704..1.833 rows=1280.00 loops=1)
   Group Key: id_kelas
   Filter: (count(*) >= 2)
   Batches: 1  Memory Usage: 153kB
   Rows Removed by Filter: 5
   Buffers: shared hit=370
   ->  Bitmap Heap Scan on krs
         Recheck Cond: ((tanggal_krs >= '2026-02-01'::date)
                       AND (tanggal_krs < '2026-03-01'::date))
         actual rows=7792.00 loops=1
         Heap Blocks: exact=361
         Buffers: shared hit=370
         ->  Bitmap Index Scan on idx_krs_tanggal
               Index Cond: ((tanggal_krs >= '2026-02-01'::date)
                            AND (tanggal_krs < '2026-03-01'::date))
 Execution Time: 1.912 ms
```

Perbandingan:

| Versi | Baris hasil | Arti |
| :--- | ---: | :--- |
| `GROUP BY id_kelas, tanggal_krs` | **1.400** | Satu baris per kelas **per tanggal** (salah untuk laporan per kelas). |
| `GROUP BY id_kelas` | **1.280** | Satu baris per kelas (benar). |

Jika ambangnya `COUNT(*) >= 100`, kedua query mengembalikan **0 baris** karena Februari 2026 hanya berisi 7.792 KRS dan peserta per kelas maksimal sekitar 12. Gunakan ambang yang masuk akal untuk data uji, tetapi jangan ubah ambang hanya agar “ada hasil”.

**Cek:** Mengapa predikat pada kolom grup bisa didorong ke `WHERE` oleh planner, dan mengapa itu tidak memperbaiki kesalahan `GROUP BY`?

---

## Kasus 10 — CTE untuk Keterbacaan vs Kecepatan

**Pertanyaan:** Apakah mengubah query biasa menjadi CTE membuatnya lebih lambat?

**Query A (CTE biasa):**

```sql
WITH krs_feb AS (
    SELECT id_krs
    FROM kampus.krs
    WHERE tanggal_krs >= DATE '2026-02-01'
      AND tanggal_krs <  DATE '2026-03-01'
)
SELECT count(*) FROM krs_feb;
```

**Expected Output:**

```text
 Aggregate  (actual time=0.640..0.640 rows=1.00 loops=1)
   Buffers: shared hit=11
   ->  Index Only Scan using idx_krs_tanggal on krs
         Index Cond: ((tanggal_krs >= '2026-02-01'::date)
                      AND (tanggal_krs < '2026-03-01'::date))
         actual rows=7792.00 loops=1
         Heap Fetches: 8
         Buffers: shared hit=11
 Execution Time: 0.653 ms
```

**Query B (`MATERIALIZED`):**

```sql
WITH krs_feb AS MATERIALIZED (
    SELECT id_krs
    FROM kampus.krs
    WHERE tanggal_krs >= DATE '2026-02-01'
      AND tanggal_krs <  DATE '2026-03-01'
)
SELECT count(*) FROM krs_feb;
```

**Expected Output:**

```text
 Aggregate  (actual time=2.197..2.199 rows=1.00 loops=1)
   Buffers: shared hit=370
   CTE krs_feb
     ->  Bitmap Heap Scan on krs
           actual rows=7792.00 loops=1
           Heap Blocks: exact=361
           Buffers: shared hit=370
           ->  Bitmap Index Scan on idx_krs_tanggal
                 Index Cond: (...)
   ->  CTE Scan on krs_feb  (actual rows=7792.00 loops=1)
         Storage: Memory  Maximum Storage: 308kB
         Buffers: shared hit=370
 Execution Time: 2.289 ms
```

**Diagnosa:** Di PostgreSQL 12+, CTE sederhana yang dipakai sekali biasanya di-*inline*. `MATERIALIZED` memaksa hasil CTE dihitung dan disimpan lebih dulu, sehingga planner kehilangan kesempatan `Index Only Scan` langsung dan harus membaca 361 halaman heap.

Keduanya mengembalikan 7.792 baris. Untuk CTE sederhana yang dipakai sekali, biarkan inlining. `MATERIALIZED` berguna jika CTE dipakai beberapa kali atau berisi agregasi mahal.

**Cek:** Kapan `MATERIALIZED` justru lebih murah daripada inlining?

---

## Kasus 11 — `OR` Lintas Kolom dan `BitmapOr`

**Query awal:**

```sql
SELECT id_krs, id_kelas
FROM kampus.krs
WHERE nrp = '2304321' OR id_kelas = 101;
```

**Diagnosa:** Satu composite index `(nrp, id_kelas)` tidak bisa dipakai optimal untuk `id_kelas = 101` karena `nrp` adalah kolom pertama. Planner perlu dua jalur akses terpisah.

**Perbaikan:**

```sql
CREATE INDEX IF NOT EXISTS idx_krs_nrp ON kampus.krs(nrp);
CREATE INDEX IF NOT EXISTS idx_krs_idkelas ON kampus.krs(id_kelas);
ANALYZE kampus.krs;
```

**Expected Output:**

```text
 Bitmap Heap Scan on krs
   (cost=9.42..305.41 rows=88 width=16)
   (actual time=0.120..0.265 rows=102.00 loops=1)
   Recheck Cond: ((nrp = '2304321'::text) OR (id_kelas = 101))
   Heap Blocks: exact=89
   Buffers: shared hit=95 read=2
   ->  BitmapOr
         ->  Bitmap Index Scan on idx_krs_nrp
               Index Cond: (nrp = '2304321'::text)
               actual rows=7.00 loops=1
         ->  Bitmap Index Scan on idx_krs_idkelas
               Index Cond: (id_kelas = 101)
               actual rows=96.00 loops=1
 Execution Time: 0.289 ms
```

`BitmapOr` menggabungkan hasil dua index; `Bitmap Heap Scan` membaca halaman secara terurut, lalu `Recheck` memastikan kondisi `OR` benar. `Recheck` diperlukan karena bitmap bisa mengandung baris yang hanya cocok sebagian.

**Cek:** Mengapa `BitmapOr` lebih cocok daripada satu composite index untuk query `OR` lintas kolom?

---

## Kasus 12 — Query Berulang (N+1) di Dalam PL/pgSQL

**Pola awal (buruk):**

```sql
-- 100 baris pertama: 100 kali pemanggilan function
SELECT m.nrp, m.nama, ipk_mahasiswa(m.nrp)
FROM kampus.mahasiswa m
LIMIT 100;
```

**Diagnosa:** `EXPLAIN` utama hanya menampilkan `Seq Scan on mahasiswa`, tetapi di balik layar `ipk_mahasiswa` menjalankan query `JOIN` ke `krs`, `nilai`, `kelas_kuliah`, dan `mata_kuliah` untuk **setiap** baris. `LIMIT 100` membatasi baris luar, bukan jumlah eksekusi function.

**Expected Output (perbandingan dari Bab 4):**

| Pendekatan | Waktu | Buffer (`shared hit`) | Cara kerja |
| :--- | ---: | ---: | :--- |
| N+1 (`ipk_mahasiswa` per baris) | **2.964 ms** | **362.810** | 100 query kecil berulang. |
| Set-based (`LEFT JOIN` + `GROUP BY`) | **55 ms** | **5.128** | Satu query agregat. |

Plan set-based (diringkas):

```text
 GroupAggregate  (actual time=55.479..55.644 rows=100 loops=1)
   Buffers: shared hit=5128
   ->  Sort  (actual time=55.448..55.465 rows=508 loops=1)
         Sort Method: quicksort  Memory: 52kB
 Execution Time: 55.5 ms
```

**Perbaikan:**

```sql
SELECT m.nrp, m.nama, COUNT(k.id_krs) AS total_krs
FROM kampus.mahasiswa m
LEFT JOIN kampus.krs k ON k.nrp = m.nrp
GROUP BY m.nrp, m.nama
LIMIT 100;
```

Untuk IPK, gunakan `LEFT JOIN` ke `nilai`, `kelas_kuliah`, dan `mata_kuliah`, lalu agregasi dengan `SUM(nilai_angka * sks) / NULLIF(SUM(sks),0)`.

**Cek:** Mengapa N+1 bisa 54× lebih lambat dan 71× lebih banyak buffer, meskipun `LIMIT` hanya 100?

---

## Ringkasan Pola Diagnosis

| Gejala di Plan | Penyebab Umum | Perbaikan |
| :--- | :--- | :--- |
| `Seq Scan` + `Rows Removed by Filter` besar | Tidak ada index selektif | Index pada kolom filter |
| `Filter` berisi `EXTRACT`/`lower` | Non-SARGable | Rewrite rentang / expression index |
| `Sort` sebelum `Limit` | Urutan `ORDER BY` tidak disediakan index | Composite index sesuai `WHERE` + `ORDER BY` |
| `HashAggregate` setelah `Hash Join` besar | Duplikat dari join | `EXISTS` / semi-join |
| `Hash` dengan `Batches > 1` | `work_mem` kurang | Naikkan `work_mem` per query atau perkecil input |
| `Nested Loop` dengan `loops` besar | Sisi dalam tidak punya index | Index pada kunci join sisi dalam |
| `CTE Scan` + `Bitmap Heap Scan` | `MATERIALIZED` memblokir inlining | Hapus `MATERIALIZED` jika CTE dipakai sekali |
| `Offset` membaca ratusan ribu baris | Pagination berbasis offset | Keyset pagination |
| `GROUP BY` per tanggal, bukan per kelas | Kesalahan semantik | Pindahkan filter ke `WHERE`, perbaiki `GROUP BY` |
| Function dipanggil di `SELECT` | N+1 | Rewrite set-based |

## Pertanyaan Cek Pemahaman Akhir

1. Mengapa index pada `nrp` tidak otomatis dibuat saat mendeklarasikan Foreign Key?
2. Kapan `EXISTS` lebih tepat daripada `JOIN + DISTINCT`, dan kapan keduanya tidak setara?
3. Mengapa partial index `WHERE status = 'BATAL'` bisa jauh lebih kecil daripada index penuh?
4. Mengapa `GROUP BY` yang salah tidak bisa diperbaiki hanya dengan menambah index?
5. Apa yang harus kamu periksa sebelum menyimpulkan “query B lebih cepat” dari satu kali `EXPLAIN ANALYZE`?
