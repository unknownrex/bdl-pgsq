# Bab 9 — Statistik, Strategi JOIN, Sort/GROUP BY, CTE, Maintenance & Optimasi PL/pgSQL

Optimasi query bukan cuma soal `WHERE` dan B-Tree. Banyak bottleneck muncul saat menggabungkan banyak tabel (`JOIN`), mengurutkan/mengagregasi ratusan ribu baris, statistik planner yang meleset, atau memanggil query berulang dari dalam PL/pgSQL.

Semua contoh di bab ini memakai database `bdl_uas_lab` (PostgreSQL 18.3). Sebelum mengulang eksperimen, kembalikan dulu kondisi baseline:

```sql
-- dari terminal
-- psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql
```

> **Cara membaca bab ini:** setiap topik disusun dengan pola **masalah → anatomi sintaks → mental model → bedah plan/output → cek pemahaman**. Angka waktu adalah *satu run* di mesin lab; bentuk plan dan jumlah buffer lebih stabil untuk dibandingkan.

---

## 1. Statistik Planner: `pg_stats`, `ANALYZE`, dan `CREATE STATISTICS`

### Masalah yang Diselesaikan

Planner PostgreSQL memilih rencana eksekusi berdasarkan **perkiraan jumlah baris (*cardinality estimation*)**. Jika perkiraan meleset jauh, planner bisa memilih strategi yang salah—misalnya `Nested Loop` untuk 180.000 baris, atau `Hash Join` yang tumpah ke disk.

Statistik yang segar membuat planner tahu:

- berapa banyak nilai unik di suatu kolom,
- berapa persen nilai `NULL`,
- seberapa terurut fisik data terhadap kolom itu,
- apakah dua kolom saling berkorelasi.

### Anatomi Sintaks

```sql
-- 1. Ambil sampel statistik untuk satu tabel
ANALYZE kampus.krs;

-- 2. Baca statistik yang dipakai planner
SELECT attname, n_distinct, null_frac, correlation
FROM pg_stats
WHERE schemaname = 'kampus'
  AND tablename  = 'krs'
ORDER BY attname;

-- 3. Statistik multi-kolom untuk kolom yang berkorelasi
CREATE STATISTICS IF NOT EXISTS stat_krs_kelas_status
    (dependencies, mcv)
ON id_kelas, status
FROM kampus.krs;

ANALYZE kampus.krs;
```

| Bagian | Arti |
| :--- | :--- |
| `ANALYZE tabel` | Mengambil sampel baris dan memperbarui `pg_statistic`; tanpa ini planner memakai statistik lama. |
| `pg_stats` | View yang menampilkan statistik dalam bentuk yang mudah dibaca. |
| `n_distinct` | Perkiraan jumlah nilai unik. Positif = jumlah pasti; negatif = proporsi terhadap total baris (misal `-0.2` berarti sekitar 20% baris unik). |
| `null_frac` | Proporsi nilai `NULL` (0.0–1.0). |
| `correlation` | Kedekatan urutan fisik tabel dengan urutan nilai kolom. `+1`/`-1` = sangat terurut; `0` = acak. |
| `CREATE STATISTICS` | Statistik tambahan untuk kombinasi kolom yang tidak independen. |

### Mental Model

Bayangkan planner sebagai navigator yang tidak melihat isi tabel, hanya melihat **peta statistik**. Peta yang salah membuatnya memilih jalan memutar.

- `n_distinct` tinggi → predikat `=` diperkirakan sangat selektif.
- `n_distinct` rendah → predikat `=` diperkirakan mengambil banyak baris.
- `correlation` tinggi → `Index Scan` diperkirakan murah karena halaman heap berdekatan.
- `correlation` rendah → `Index Scan` bisa mahal karena lompat-lompat halaman.

Untuk dua kolom yang saling bergantung, asumsi “independen” bisa menghasilkan estimasi terlalu kecil. Contoh: jika `status` hampir selalu `AKTIF` untuk kelas tertentu, maka `id_kelas = 101 AND status = 'AKTIF'` tidak sama dengan `selectivity(id_kelas) × selectivity(status)`. Di sinilah `CREATE STATISTICS` membantu.

### Bedah Baris-per-Baris

```sql
ANALYZE kampus.krs;
```

Mengambil sampel (bukan seluruh tabel) lalu memperbarui statistik. Pada tabel yang sering berubah, jalankan setelah perubahan besar atau gunakan `VACUUM ANALYZE`.

```sql
SELECT attname, n_distinct, null_frac, correlation
FROM pg_stats
WHERE schemaname = 'kampus' AND tablename = 'krs'
ORDER BY attname;
```

- `attname` — nama kolom.
- `n_distinct` — dipakai untuk estimasi selektivitas `=`.
- `null_frac` — dipakai untuk `IS NULL` dan estimasi kolom nullable.
- `correlation` — dipakai untuk memutuskan `Index Scan` vs `Bitmap Heap Scan`/`Seq Scan`.

```sql
CREATE STATISTICS ... (dependencies, mcv) ON id_kelas, status FROM kampus.krs;
```

- `dependencies` — menangkap ketergantungan fungsional antar kolom.
- `mcv` — *most common values* gabungan, untuk kombinasi nilai yang sering muncul.
- Setelah dibuat, **wajib** `ANALYZE` agar statistiknya terisi.

### Expected Output

**`pg_stats` untuk `kampus.krs`:**

```text
   attname   |  n_distinct  | null_frac |  correlation
-------------+--------------+-----------+----------------
 id_kelas    |         2999 |         0 |  -0.006415715
 id_krs      |           -1 |         0 |              1
 nrp         | -0.20018558 |         0 |   0.20308095
 status      |            2 |         0 |   0.81583744
 tanggal_krs |          900 |         0 |  0.00028152732
(5 rows)
```

> Angka persis `n_distinct`/`correlation` dapat sedikit berbeda setiap `ANALYZE` karena PostgreSQL mengambil sampel, bukan menghitung seluruh tabel. Yang penting adalah polanya: satu kolom unik, satu kolom kardinalitas rendah, dan korelasi fisik tertentu.

Tafsir:

- `id_krs` punya `n_distinct = -1` dan `correlation = 1` → semua nilai unik dan urutan fisik sama dengan urutan kunci primer.
- `nrp = -0.200...` → sekitar 20% baris punya `nrp` unik; satu mahasiswa rata-rata punya beberapa KRS.
- `status = 2` → hanya dua nilai (`AKTIF`, `BATAL`), jadi index penuh pada `status` kurang selektif.
- `correlation status = 0.8158` → baris dengan status sama cenderung mengelompok, sehingga index pada `status` bisa cukup ramah I/O.

**Plan setelah extended statistics:**

```text
 Finalize Aggregate  (actual rows=1.00 loops=1)
   Buffers: shared hit=2084
   ->  Gather  (actual rows=2.00 loops=1)
         Workers Launched: 1
         ->  Partial Aggregate  (actual rows=1.00 loops=2)
               ->  Parallel Seq Scan on krs
                     (cost=0.00..4290.09 rows=46 width=0)
                     (actual rows=39.50 loops=2)
                     Filter: ((id_kelas = 101) AND (status = 'AKTIF'::text))
                     Rows Removed by Filter: 124972
                     Buffers: shared hit=2084
 Execution Time: 36.815 ms
```

Estimasi total = `46 × 2 = 92` baris; aktual = `39.50 × 2 = 79` baris. Estimasi tidak sempurna, tetapi cukup dekat. Perhatikan bahwa plan tetap `Parallel Seq Scan` karena `id_kelas = 101` mengambil puluhan baris dan `krs` tidak punya index pada `id_kelas` pada kondisi ini.

### Cek Pemahaman

1. Mengapa `n_distinct = -0.2` pada `nrp` masuk akal untuk tabel `krs` yang berisi 250.023 baris dan 50.004 mahasiswa?
2. Apa efek `correlation` yang mendekati `1` terhadap keputusan planner memakai `Index Scan`?
3. Kapan `CREATE STATISTICS` lebih berguna daripada menambah index biasa?

---

## 2. Tiga Algoritma `JOIN` di PostgreSQL

### Masalah yang Diselesaikan

`JOIN` bukan satu operasi tunggal. PostgreSQL memilih algoritma fisik yang berbeda tergantung ukuran input, index, dan memori:

- **`Nested Loop`** — cocok untuk sisi luar sedikit dan sisi dalam punya index.
- **`Hash Join`** — cocok untuk menggabungkan banyak baris tanpa index.
- **`Merge Join`** — cocok jika kedua input sudah terurut pada kunci join.

Salah membaca plan `JOIN` adalah penyebab umum salah optimasi: orang menambah index, padahal masalahnya `Hash Join` yang tumpah ke disk atau `Nested Loop` yang berjalan 50.000 kali.

### Anatomi Sintaks

```sql
SELECT ...
FROM tabel_a a
JOIN tabel_b b ON b.kunci = a.kunci
WHERE ...;
```

Tidak ada sintaks khusus untuk “memilih” algoritma. Planner memilih berdasarkan:

- estimasi jumlah baris,
- ketersediaan index,
- `work_mem`,
- `enable_hashjoin`, `enable_nestloop`, `enable_mergejoin` (hanya untuk eksperimen).

### Mental Model

| Algoritma | Analogi | Kondisi Ideal | Tanda di `EXPLAIN` |
| :--- | :--- | :--- | :--- |
| `Nested Loop` | Untuk setiap orang di daftar A, cari namanya di indeks daftar B. | A sedikit, B punya index pada kunci join. | `Nested Loop`; cek anak dalam: `loops` besar = bahaya. |
| `Hash Join` | Buat tabel hash dari daftar B, lalu baca A sekali dan cocokkan. | Kedua sisi besar; tidak ada urutan yang bisa dimanfaatkan. | `Hash Join`, `Hash`, `Buckets`, `Batches`, `Memory Usage`. |
| `Merge Join` | Urutkan dua daftar lalu jalankan dua pointer seperti resleting. | Kedua input sudah terurut dari index/`ORDER BY`. | `Merge Join`, `Merge Cond`; waspadai `Sort` tambahan. |

`Batches > 1` pada `Hash` berarti hash tidak muat di `work_mem` dan tumpah ke disk. `loops` pada anak `Nested Loop` menunjukkan berapa kali sisi dalam dijalankan.

### Bedah Plan dan Expected Output

#### A. `Nested Loop` — satu mahasiswa, banyak KRS

```sql
SET search_path TO kampus, public;
CREATE INDEX IF NOT EXISTS idx_krs_nrp ON kampus.krs(nrp);
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT k.id_krs, k.nrp, kk.tahun, kk.semester
FROM kampus.krs k
JOIN kampus.kelas_kuliah kk ON kk.id_kelas = k.id_kelas
WHERE k.nrp = '2304321'
  AND (kk.tahun = 2025 OR kk.semester = 2);
```

```text
 Nested Loop  (actual time=0.074..0.123 rows=6.00 loops=1)
   Buffers: shared hit=30
   ->  Index Scan using idx_krs_nrp on krs k
         Index Cond: (nrp = '2304321'::text)
         actual rows=7.00 loops=1
         Buffers: shared hit=9
   ->  Index Scan using kelas_kuliah_pkey on kelas_kuliah kk
         Index Cond: (id_kelas = k.id_kelas)
         Filter: ((tahun = 2025) OR (semester = 2))
         actual rows=0.86 loops=7
         Buffers: shared hit=21
 Execution Time: 0.163 ms
```

Cara membacanya:

1. `Index Scan` pada `krs` menemukan **7** KRS milik mahasiswa tersebut.
2. Untuk setiap KRS, `Nested Loop` menjalankan `Index Scan` pada `kelas_kuliah` → `loops=7`.
3. Rata-rata tiap loop menghasilkan `0.86` baris; total `6` baris lolos filter.
4. Total buffer hanya `30` — sangat murah karena kedua sisi memakai index.

Jika `idx_krs_nrp` tidak ada, sisi luar bisa menjadi `Seq Scan` dan `loops` pada sisi dalam tetap 7, tetapi biaya membaca `krs` jauh lebih besar. Yang paling berbahaya adalah `loops` besar **tanpa index** di sisi dalam.

#### B. `Hash Join` — menggabungkan seluruh `krs` dan `mahasiswa`

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*)
FROM kampus.krs k
JOIN kampus.mahasiswa m ON m.nrp = k.nrp;
```

```text
 Finalize Aggregate  (actual time=180.454..187.226 rows=1.00 loops=1)
   Buffers: shared hit=2918
   ->  Gather  (actual time=170.301..187.216 rows=2.00 loops=1)
         Workers Launched: 1
         ->  Partial Aggregate  (actual rows=1.00 loops=2)
               ->  Hash Join  (actual time=17.868..88.591 rows=125011.50 loops=2)
                     Hash Cond: (k.nrp = m.nrp)
                     ->  Parallel Seq Scan on krs k
                           actual rows=125011.50 loops=2
                           Buffers: shared hit=2084
                     ->  Hash  (actual rows=50004.00 loops=2)
                           Buckets: 65536  Batches: 1  Memory Usage: 2466kB
                           ->  Seq Scan on mahasiswa m
                                 actual rows=50004.00 loops=2
 Execution Time: 187.707 ms
```

Cara membacanya:

1. `Hash Join` membangun hash dari `mahasiswa` (50.004 baris) di memori.
2. `Batches: 1` → hash **tidak** tumpah ke disk.
3. `Memory Usage: 2466kB` adalah memori per worker.
4. `loops=2` muncul karena ada 1 leader + 1 worker paralel; total baris join = `125011.50 × 2 = 250.023`, bukan 250.023 per worker.
5. `Parallel Seq Scan` membaca 2.084 halaman `krs`; ini sumber biaya utama.

Jika `work_mem` dikecilkan, `Batches` bisa menjadi `>1` dan muncul `temp read/written`. Itu tanda hash tumpah ke disk.

#### C. `Merge Join` — kedua input sudah terurut

```sql
CREATE INDEX IF NOT EXISTS idx_nilai_idkrs ON kampus.nilai(id_krs);
ANALYZE kampus.nilai;

-- Sengaja memaksa planner memilih Merge Join untuk demonstrasi
SET enable_hashjoin = off;
SET enable_nestloop = off;

EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*)
FROM kampus.krs k
JOIN kampus.nilai n ON n.id_krs = k.id_krs;

RESET enable_hashjoin;
RESET enable_nestloop;
```

```text
 Merge Join  (actual time=15.720..78.869 rows=79171.67 loops=3)
   Merge Cond: (k.id_krs = n.id_krs)
   Buffers: shared hit=2653
   ->  Parallel Index Only Scan using krs_pkey on krs k
         actual rows=83338.67 loops=3
         Heap Fetches: 56
         Buffers: shared hit=691
   ->  Index Only Scan using idx_nilai_idkrs on nilai n
         actual rows=237376.33 loops=3
         Heap Fetches: 699
         Buffers: shared hit=1962
 Execution Time: 136.182 ms
```

Cara membacanya:

1. Tidak ada node `Sort`: kedua input sudah terurut oleh index (`krs_pkey` dan `idx_nilai_idkrs`).
2. `Merge Cond` adalah kunci penggabungan.
3. `Parallel Index Only Scan` pada `krs` dan `Index Only Scan` pada `nilai` sama-sama menyentuh heap sedikit (`Heap Fetches` 56 dan 699), jadi sebagian besar data diambil dari index.
4. `loops=3` lagi-lagi efek parallel (1 leader + 2 worker); total baris join = `79171.67 × 3 ≈ 237.515`.

> **Penting:** plan ini **dipaksa** dengan `enable_hashjoin=off` dan `enable_nestloop=off`. Jangan mengubah setting global hanya untuk “membuat query cepat”; gunakan untuk memahami bentuk plan. Pada query nyata, planner mungkin tetap memilih `Hash Join`.

### Cek Pemahaman

1. Pada plan `Nested Loop` di atas, mengapa `loops=7` bukan `loops=250023`?
2. Apa arti `Batches: 1` pada node `Hash`, dan apa yang terjadi jika nilainya `> 1`?
3. Mengapa `Merge Join` bisa tanpa `Sort` tambahan pada contoh ini? Kapan ia justru membutuhkan `Sort`?

---

## 3. `JOIN ... DISTINCT` vs `EXISTS`

### Masalah yang Diselesaikan

Jika tujuan hanya mengecek **keberadaan** (“tampilkan mahasiswa yang punya minimal satu KRS aktif”), menulis `JOIN` lalu `DISTINCT` berarti:

1. menggandakan baris mahasiswa sebanyak KRS-nya,
2. baru membuang duplikat.

`EXISTS` mengekspresikan **semi-join**: “apakah ada minimal satu baris yang cocok?”. Secara semantik ini lebih tepat, dan planner punya lebih banyak kebebasan memilih strategi.

### Anatomi Sintaks

```sql
-- Kurang tepat secara semantik: JOIN + DISTINCT
SELECT DISTINCT m.nrp, m.nama
FROM kampus.mahasiswa m
JOIN kampus.krs k ON k.nrp = m.nrp
WHERE k.status = 'AKTIF';

-- Lebih tepat: EXISTS (semi-join)
SELECT m.nrp, m.nama
FROM kampus.mahasiswa m
WHERE EXISTS (
    SELECT 1
    FROM kampus.krs k
    WHERE k.nrp = m.nrp
      AND k.status = 'AKTIF'
);
```

### Mental Model

- `JOIN + DISTINCT` = “buat semua pasangan, lalu hapus duplikat”.
- `EXISTS` = “untuk setiap mahasiswa, berhenti begitu menemukan satu pasangan”.

Namun **jangan menganggap `EXISTS` selalu otomatis memakai `Nested Loop Semi Join`**. Planner bisa tetap memilih `Hash Join` + `HashAggregate` jika estimasi bilang itu lebih murah. Yang penting: `EXISTS` menghilangkan kebutuhan membawa duplikat dan memperjelas maksud query.

### Bedah Plan dan Expected Output

```sql
ANALYZE kampus.krs;
ANALYZE kampus.mahasiswa;

-- A. DISTINCT
EXPLAIN (ANALYZE, BUFFERS)
SELECT DISTINCT m.nrp, m.nama
FROM kampus.mahasiswa m
JOIN kampus.krs k ON k.nrp = m.nrp
WHERE k.status = 'AKTIF';

-- B. EXISTS
EXPLAIN (ANALYZE, BUFFERS)
SELECT m.nrp, m.nama
FROM kampus.mahasiswa m
WHERE EXISTS (
    SELECT 1
    FROM kampus.krs k
    WHERE k.nrp = m.nrp AND k.status = 'AKTIF'
);
```

**Expected Output A — `DISTINCT`:**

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
               ->  Seq Scan on mahasiswa m
 Execution Time: 208.309 ms
```

**Expected Output B — `EXISTS`:**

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
                     Buffers: shared hit=2084
 Execution Time: 151.997 ms
```

Perbandingan satu run:

| Query | Waktu | Buffer | Baris hasil | Catatan |
| :--- | ---: | ---: | ---: | :--- |
| `JOIN + DISTINCT` | 208,309 ms | 2.501 | 50.004 | Join menghasilkan 225.021 baris, lalu dideduplikasi. |
| `EXISTS` | 151,997 ms | 2.501 | 50.004 | Planner memilih `Hash Join` + `HashAggregate`; bukan `Nested Loop Semi Join`. |

Keduanya menghasilkan 50.004 baris. Pada run ini `EXISTS` lebih cepat, tetapi **jangan jadikan angka ini hukum mutlak**—plan bisa berubah jika statistik, `work_mem`, atau index berubah. Yang stabil adalah semantik dan bentuk kerja: `EXISTS` tidak perlu membawa duplikat ke level atas.

### Cek Pemahaman

1. Mengapa `JOIN + DISTINCT` bisa menghasilkan 225.021 baris antara, sedangkan hasil akhirnya hanya 50.004?
2. Pada plan `EXISTS` di atas, mengapa tetap muncul `HashAggregate`? Apa artinya `EXISTS` tidak selalu menjadi `Nested Loop Semi Join`?
3. Kapan `JOIN + DISTINCT` justru diperlukan dan tidak boleh diganti `EXISTS`?

---

## 4. `Sort`, `GROUP BY`, dan CTE

### 4.1 `Sort` dan `work_mem`

#### Masalah yang Diselesaikan

`ORDER BY` pada kolom yang tidak memiliki index terurut memaksa PostgreSQL membuat node `Sort`. Jika data melebihi `work_mem`, sort tumpah ke disk (`external merge`) dan menjadi jauh lebih mahal.

#### Anatomi Sintaks

```sql
SET work_mem = '64kB';   -- kecilkan untuk melihat spill
EXPLAIN (ANALYZE, BUFFERS)
SELECT nrp, nama
FROM kampus.mahasiswa
ORDER BY nama;

RESET work_mem;
```

#### Mental Model

`work_mem` adalah batas memori **per operasi sort/hash**, bukan total database. Sort yang muat memakai `quicksort`; yang tidak muat memakai `external merge` dan menulis file sementara.

#### Bedah Plan dan Expected Output

```text
-- work_mem = 64kB
 Sort  (actual time=158.226..176.091 rows=50004.00 loops=1)
   Sort Key: nama
   Sort Method: external merge  Disk: 1680kB
   Buffers: shared hit=420, temp read=625 written=673
   ->  Seq Scan on mahasiswa  (actual rows=50004.00 loops=1)
         Buffers: shared hit=417
 Execution Time: 185.672 ms

-- work_mem = 4MB
 Sort  (actual time=184.820..186.359 rows=50004.00 loops=1)
   Sort Key: nama
   Sort Method: quicksort  Memory: 3490kB
   Buffers: shared hit=417
   ->  Seq Scan on mahasiswa  (actual rows=50004.00 loops=1)
 Execution Time: 187.901 ms
```

Cara membacanya:

- `external merge Disk: 1680kB` → sort tidak muat di `work_mem` dan menulis sekitar 1,6 MB ke disk.
- `temp read=625 written=673` → jumlah blok sementara yang dibaca/ditulis.
- `quicksort Memory: 3490kB` → sort muat di memori.
- Pada dataset 50.000 baris, selisih waktunya tidak dramatis; efek disk akan jauh lebih terasa pada jutaan baris atau saat disk lambat. **Jangan menaikkan `work_mem` global**; atur per sesi/query dan ukur.

#### Cek Pemahaman

1. Apa arti `external merge` dan `temp read/written`?
2. Mengapa `work_mem` bukan “semakin besar selalu semakin baik” untuk server dengan banyak koneksi?

---

### 4.2 `HashAggregate` vs `GroupAggregate`

#### Masalah yang Diselesaikan

`GROUP BY` bisa dieksekusi dengan dua strategi:

- `HashAggregate` — membuat hash per grup; cepat jika grup muat di memori.
- `GroupAggregate` — membutuhkan input terurut; hemat memori untuk grup yang sangat banyak.

#### Anatomi Sintaks

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT nrp, count(*)
FROM kampus.krs
GROUP BY nrp;
```

#### Mental Model

`HashAggregate` seperti membuat banyak ember berlabel `nrp`; `GroupAggregate` seperti mengurutkan data lalu menghitung run yang berurutan. Jika index sudah menyediakan urutan `nrp`, `GroupAggregate` bisa membaca index secara berurutan tanpa `Sort` tambahan.

#### Bedah Plan dan Expected Output

```text
-- Default: HashAggregate
 HashAggregate  (actual time=50.933..59.054 rows=50004.00 loops=1)
   Group Key: nrp
   Batches: 1  Memory Usage: 3097kB
   Buffers: shared hit=2084
   ->  Seq Scan on krs  (actual rows=250023.00 loops=1)
         Buffers: shared hit=2084
 Execution Time: 60.852 ms

-- enable_hashagg = off: GroupAggregate
 GroupAggregate  (actual time=0.358..39.320 rows=50004.00 loops=1)
   Group Key: nrp
   Buffers: shared hit=359
   ->  Index Only Scan using idx_krs_nrp on krs
         (actual rows=250023.00 loops=1)
         Heap Fetches: 63
         Buffers: shared hit=359
 Execution Time: 40.715 ms
```

Cara membacanya:

- `HashAggregate` memakai 3.097 kB memori dan membaca seluruh tabel (2.084 buffer).
- `GroupAggregate` memanfaatkan index `idx_krs_nrp` yang sudah terurut; hanya 359 buffer dan tidak ada `Sort`.
- `Heap Fetches: 63` berarti sebagian kecil baris masih perlu dicek ke heap; belum sepenuhnya *index-only*.
- `enable_hashagg=off` hanya untuk demonstrasi. Jangan mematikan HashAggregate secara global.

#### Cek Pemahaman

1. Mengapa `GroupAggregate` bisa lebih hemat buffer pada contoh ini?
2. Apa yang terjadi jika `GROUP BY` memakai kolom yang tidak terurut oleh index?

---

### 4.3 CTE: Inlining vs `MATERIALIZED`

#### Masalah yang Diselesaikan

Banyak yang percaya “CTE selalu menjadi pagar optimasi”. Sejak PostgreSQL 12, CTE yang tidak rekursif, tidak mengandung DML, dan dipakai sekali bisa **di-inline** oleh planner. Tetapi `MATERIALIZED` memaksa hasil CTE dihitung dan disimpan lebih dulu.

#### Anatomi Sintaks

```sql
-- Bisa di-inline
WITH krs_feb AS (
    SELECT id_krs FROM kampus.krs
    WHERE tanggal_krs >= DATE '2026-02-01'
      AND tanggal_krs <  DATE '2026-03-01'
)
SELECT count(*) FROM krs_feb;

-- Dipaksa materialized
WITH krs_feb AS MATERIALIZED (
    SELECT id_krs FROM kampus.krs
    WHERE tanggal_krs >= DATE '2026-02-01'
      AND tanggal_krs <  DATE '2026-03-01'
)
SELECT count(*) FROM krs_feb;
```

#### Mental Model

- **Inline** = planner menempelkan isi CTE ke query utama, lalu mengoptimasi sebagai satu query.
- **Materialized** = planner membuat “tabel sementara” berisi hasil CTE, lalu query utama membacanya. Ini berguna jika CTE dipakai berkali-kali atau mahal, tetapi bisa menghalangi predicate pushdown.

#### Bedah Plan dan Expected Output

```text
-- Inline
 Aggregate  (actual time=0.640..0.640 rows=1.00 loops=1)
   Buffers: shared hit=11
   ->  Index Only Scan using idx_krs_tanggal on krs
         Index Cond: ((tanggal_krs >= '2026-02-01'::date)
                      AND (tanggal_krs < '2026-03-01'::date))
         actual rows=7792.00 loops=1
         Heap Fetches: 8
         Buffers: shared hit=11
 Execution Time: 0.653 ms

-- MATERIALIZED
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

Keduanya mengembalikan 7.792 baris. Perbedaannya:

| Versi | Waktu | Buffer | Plan |
| :--- | ---: | ---: | :--- |
| Inline | 0,653 ms | 11 | `Index Only Scan` langsung. |
| `MATERIALIZED` | 2,289 ms | 370 | `Bitmap Heap Scan` + `CTE Scan` + 308 kB memori. |

`MATERIALIZED` tidak selalu buruk: jika CTE dipakai 3 kali atau berisi agregasi mahal, materialisasi bisa menghemat. Tetapi untuk CTE sederhana yang dipakai sekali, biarkan planner melakukan inlining dan **buktikan dengan `EXPLAIN`**.

#### Cek Pemahaman

1. Mengapa `MATERIALIZED` bisa menghalangi `Index Only Scan` yang sebenarnya tersedia?
2. Kapan `MATERIALIZED` justru menguntungkan?

---

## 5. Partitioning, MVCC, `VACUUM`, dan Monitoring

### 5.1 Partition Pruning

#### Masalah yang Diselesaikan

Tabel arsip transaksi bisa berisi puluhan juta baris lintas tahun, tetapi laporan hampir selalu memfilter satu bulan. Dengan **range partitioning**, PostgreSQL hanya membuka partisi yang relevan (*partition pruning*).

#### Anatomi Sintaks

```sql
CREATE TABLE kampus.arsip_krs_partisi (
    id          bigint,
    tanggal_krs date NOT NULL,
    nrp         text NOT NULL
) PARTITION BY RANGE (tanggal_krs);

CREATE TABLE kampus.arsip_krs_2025
    PARTITION OF kampus.arsip_krs_partisi
    FOR VALUES FROM ('2025-01-01') TO ('2026-01-01');

CREATE TABLE kampus.arsip_krs_2026
    PARTITION OF kampus.arsip_krs_partisi
    FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');
```

#### Mental Model

Tabel induk hanyalah “katalog”; data fisik disimpan di partisi. Saat query memfilter `tanggal_krs`, planner memeriksa batas setiap partisi dan hanya memasukkan partisi yang beririsan.

#### Bedah Plan dan Expected Output

Demo berikut dijalankan di dalam transaksi lalu `ROLLBACK`, agar tidak mengubah database:

```sql
BEGIN;
DROP TABLE IF EXISTS kampus.arsip_krs_partisi_demo CASCADE;

CREATE TABLE kampus.arsip_krs_partisi_demo (
    id          bigint,
    tanggal_krs date NOT NULL,
    nrp         text NOT NULL
) PARTITION BY RANGE (tanggal_krs);

CREATE TABLE kampus.arsip_krs_2025_demo
    PARTITION OF kampus.arsip_krs_partisi_demo
    FOR VALUES FROM ('2025-01-01') TO ('2026-01-01');

CREATE TABLE kampus.arsip_krs_2026_demo
    PARTITION OF kampus.arsip_krs_partisi_demo
    FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');

INSERT INTO kampus.arsip_krs_partisi_demo(id, tanggal_krs, nrp)
SELECT id_krs, tanggal_krs, nrp
FROM kampus.krs
WHERE tanggal_krs >= DATE '2025-01-01'
  AND tanggal_krs <  DATE '2027-01-01'
LIMIT 1000;

ANALYZE kampus.arsip_krs_partisi_demo;

EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*)
FROM kampus.arsip_krs_partisi_demo
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01';
ROLLBACK;
```

```text
 Aggregate  (actual time=0.061..0.062 rows=1.00 loops=1)
   Buffers: shared hit=2
   ->  Seq Scan on arsip_krs_2026_demo arsip_krs_partisi_demo
         (actual rows=56.00 loops=1)
         Filter: ((tanggal_krs >= '2026-02-01'::date)
                  AND (tanggal_krs < '2026-03-01'::date))
         Rows Removed by Filter: 214
         Buffers: shared hit=2
 Execution Time: 0.130 ms
```

Perhatikan: **hanya `arsip_krs_2026_demo` yang muncul**. Partisi 2025 tidak disentuh sama sekali. Itulah partition pruning.

#### Cek Pemahaman

1. Mengapa partisi 2025 tidak muncul di plan?
2. Apa yang terjadi jika query memakai `EXTRACT(MONTH FROM tanggal_krs)` tanpa batas rentang?

---

### 5.2 MVCC, `VACUUM`, dan Bloat

#### Masalah yang Diselesaikan

PostgreSQL memakai **MVCC**: `UPDATE`/`DELETE` tidak langsung menghapus baris lama; baris lama ditandai *dead tuple* agar transaksi lain tetap melihat versi konsisten. Jika dead tuple menumpuk dan tidak di-`VACUUM`, tabel/index membengkak (*bloat*) dan `Seq Scan` melambat.

#### Anatomi Sintaks

```sql
VACUUM (ANALYZE) kampus.krs;

SELECT relname, n_live_tup, n_dead_tup
FROM pg_stat_user_tables
WHERE schemaname = 'kampus'
  AND relname IN ('krs', 'nilai', 'presensi_raw')
ORDER BY relname;
```

#### Mental Model

- `VACUUM` = membersihkan dead tuple dan memperbarui **Visibility Map**.
- `ANALYZE` = memperbarui statistik planner.
- Visibility Map penting untuk `Index Only Scan`: jika halaman ditandai *all-visible*, PostgreSQL tidak perlu `Heap Fetches`.

#### Bedah dan Expected Output

```text
   relname    | n_live_tup | n_dead_tup
--------------+------------+------------
 krs          |     250023 |          9
 nilai        |     237515 |          7
 presensi_raw |     300000 |        101
(3 rows)
```

Angka `n_dead_tup` bisa berubah setelah `UPDATE`/`DELETE`/autovacuum; yang penting adalah **membaca trennya**. Jika `n_dead_tup` terus naik dan ukuran tabel/index naik tanpa pertambahan data hidup, itu sinyal bloat.

> `VACUUM` biasa tidak mengembalikan ruang ke OS; ia menandai ruang bisa dipakai ulang. Untuk mengembalikan ruang, gunakan `VACUUM FULL` (mengunci tabel) atau `pg_repack` di produksi.

#### Cek Pemahaman

1. Mengapa `Index Only Scan` bisa memiliki `Heap Fetches > 0` setelah banyak `UPDATE`?
2. Apa perbedaan `VACUUM` dan `VACUUM FULL` dari sisi locking dan ruang disk?

---

### 5.3 Menemukan Query Lambat di Sistem Nyata

- **`pg_stat_statements`** — mencatat query yang sering dipanggil, total waktu, dan rata-rata. Query 4 ms yang dipanggil 100.000 kali bisa lebih kritis daripada query 2 detik yang dipanggil sekali sehari. Ekstensi ini perlu diaktifkan di `shared_preload_libraries`; di lab `bdl_uas_lab` belum tentu tersedia.
- **`pg_stat_activity`** — melihat query yang sedang berjalan dan apakah ia menunggu lock (`wait_event_type = 'Lock'`). Query “lambat” bisa jadi sebenarnya hanya menunggu transaksi lain yang belum `COMMIT`.

```sql
SELECT pid, state, wait_event_type, wait_event, query
FROM pg_stat_activity
WHERE datname = current_database()
  AND state <> 'idle';
```

Jangan pernah `pg_terminate_backend` tanpa memahami dampaknya; utamakan memperbaiki transaksi yang menggantung.

---

## 6. Optimasi Query di Dalam PL/pgSQL: Jebakan N+1

### Masalah yang Diselesaikan

Kesalahan paling umum di PL/pgSQL adalah menyembunyikan ribuan query kecil di dalam loop:

```sql
-- TIDAK OPTIMAL: 100 kali SELECT untuk 100 mahasiswa
DO $$
DECLARE
    r record;
    v_cnt int;
BEGIN
    FOR r IN SELECT nrp FROM kampus.mahasiswa LIMIT 100 LOOP
        SELECT COUNT(*) INTO v_cnt FROM kampus.krs WHERE nrp = r.nrp;
    END LOOP;
END $$;
```

### Mental Model

`LIMIT 100` hanya membatasi **baris luar**. Setiap iterasi tetap menjalankan satu query baru. Biaya total ≈ `jumlah_baris × biaya_query_kecil + overhead per panggilan`. Ini disebut **N+1**: 1 query untuk daftar + N query untuk detail.

### Bedah dan Expected Output

Dari eksperimen Bab 4 pada 100 mahasiswa:

| Pendekatan | Waktu | Buffer (`shared hit`) | Cara Kerja |
| :--- | ---: | ---: | :--- |
| N+1 (`ipk_mahasiswa` per baris) | **2.964 ms** | **362.810** | 100 query kecil berulang. |
| Set-based (`LEFT JOIN` + `GROUP BY`) | **55 ms** | **5.128** | Satu query agregat untuk semua baris. |

Plan set-based (diringkas):

```text
 GroupAggregate  (actual time=55.479..55.644 rows=100 loops=1)
   Buffers: shared hit=5128
   ->  Sort  (actual time=55.448..55.465 rows=508 loops=1)
         Sort Method: quicksort  Memory: 52kB
 Execution Time: 55.5 ms
```

Perhatikan: N+1 sudah **54× lebih lambat** dan memakai **71× lebih banyak buffer** untuk 100 baris. Jika 50.004 mahasiswa diproses, biayanya membengkak linear.

### Perbaikan Set-Based

```sql
SELECT m.nrp, m.nama, COUNT(k.id_krs) AS total_krs
FROM kampus.mahasiswa m
LEFT JOIN kampus.krs k ON k.nrp = m.nrp
GROUP BY m.nrp, m.nama
LIMIT 100;
```

Aturan tambahan dari Bab 4:

1. Beri label `IMMUTABLE` untuk fungsi komputasi murni, `STABLE` untuk read-only, dan `VOLATILE` hanya jika perlu (DML/`now()`/`random()`).
2. Jangan menaruh fungsi `VOLATILE` di sisi kiri `WHERE` pada tabel besar.

### Cek Pemahaman

1. Mengapa `LIMIT 100` tidak menyelamatkan query N+1 dari 100 pemanggilan function?
2. Mengapa jumlah buffer lebih dapat diandalkan daripada waktu eksekusi saat membandingkan N+1 dan set-based?

---

## 7. Cara Membuktikan Optimasi Secara Ilmiah

1. **Pastikan hasil sama.** Hitung `COUNT(*)` dan cek sampel baris sebelum vs sesudah rewrite. Optimasi tidak sah jika hasil bisnis berubah.
2. **Ubah satu variabel per eksperimen.** Jangan menambah index, mengubah `work_mem`, dan menulis ulang SQL bersamaan.
3. **Lakukan warm-up.** Run pertama bisa *cold cache* (`shared read` tinggi); run berikutnya *warm cache* (`shared hit`). Bandingkan median, bukan satu angka.
4. **Catat biaya samping.** Index mempercepat baca tetapi memperlambat tulis dan menambah disk. Cek `pg_size_pretty(pg_relation_size('...'))`.
5. **Baca bentuk plan, bukan hanya milidetik.** `Seq Scan` vs `Index Scan`, `Batches`, `loops`, `Rows Removed by Filter`, dan `Buffers` lebih stabil daripada waktu.

---

## 8. Pertanyaan Cek Pemahaman Akhir

1. Kapan `Hash Join` lebih baik daripada `Nested Loop`? Sebutkan dua kondisi.
2. Mengapa `Batches > 1` pada `Hash` berbahaya, dan bagaimana cara mendeteksinya?
3. Mengapa `EXISTS` tidak selalu menghasilkan `Nested Loop Semi Join`?
4. Apa perbedaan `Sort Method: quicksort` dan `external merge`?
5. Kapan `MATERIALIZED` pada CTE justru membantu?
6. Bagaimana partition pruning bekerja pada query rentang tanggal?
7. Mengapa `VACUUM` penting untuk `Index Only Scan`?
8. Mengapa N+1 di PL/pgSQL bisa jauh lebih lambat daripada satu query set-based, meskipun `LIMIT` kecil?
