# Bab 6 — Cara Kerja Optimizer & Membaca `EXPLAIN (ANALYZE, BUFFERS)` dari Nol

Pernahkah kamu menulis query `SELECT` yang hasilnya **100% benar**, tetapi dijalankan di tabel besar terasa macet puluhan detik? Masalahnya bukan pada kebenaran logika SQL, melainkan pada **berapa banyak pekerjaan fisik** (baca blok disk/memori, sortir, loop) yang dilakukan PostgreSQL untuk menghasilkan data tersebut.

Bab ini membedah cara PostgreSQL menyusun rencana eksekusi dan cara membaca `EXPLAIN` baris demi baris—kemampuan inti untuk optimasi query maupun UAS.

---

## 1. Untuk Apa `EXPLAIN`? Anatomi Sintaks & Kapan Dipakai

### Masalah yang Diselesaikan

Query SQL bersifat **deklaratif**: kita hanya menyebutkan *apa* yang dicari. PostgreSQL bebas memilih *bagaimana* cara mengambilnya:

- membaca seluruh tabel (`Seq Scan`),
- melompat lewat index (`Index Scan`),
- mengambil langsung dari index (`Index Only Scan`),
- atau menggabungkan beberapa index lewat bitmap (`Bitmap Index Scan` + `Bitmap Heap Scan`).

Tanpa `EXPLAIN`, kita hanya melihat **hasil** dan **waktu total**. Kita tidak tahu:

- apakah 250.000 baris dibaca lalu dibuang, atau hanya 4 baris yang disentuh;
- apakah query memakai index yang sudah dibuat;
- apakah estimasi planner akurat;
- apakah waktu habis di baca disk, sortir, atau loop join.

`EXPLAIN` adalah **foto rontgen** query: ia menunjukkan rencana fisik yang dipilih planner, bukan sekadar hasil akhir.

### Anatomi Sintaks

```text
EXPLAIN [ ( option [, ...] ) ] perintah_sql;

-- Option yang paling sering dipakai:
EXPLAIN (ANALYZE, BUFFERS)
SELECT ...;
```

| Option | Arti | Wajib untuk Belajar? |
| :--- | :--- | :---: |
| `ANALYZE` | **Benar-benar menjalankan** query dan menampilkan waktu serta jumlah baris nyata. | Ya |
| `BUFFERS` | Menampilkan halaman memori/disk yang dibaca (`shared hit`, `shared read`, `temp`). | Ya |
| `VERBOSE` | Menampilkan daftar kolom output dan detail internal. | Kadang |
| `COSTS` / `TIMING` | Menampilkan/menyembunyikan estimasi biaya atau pengukuran waktu. | Opsional |
| `FORMAT TEXT` / `JSON` | Bentuk keluaran; `JSON` enak untuk diproses program. | Opsional |

Contoh paling penting:

```sql
SET search_path TO kampus, public;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs
FROM krs
WHERE nrp = '23001';
```

> **Peringatan keselamatan:** `EXPLAIN ANALYZE` **menjalankan** perintah. Untuk `UPDATE`/`DELETE`/`INSERT`, bungkus dengan transaksi lalu batalkan:
>
> ```sql
> BEGIN;
> EXPLAIN (ANALYZE, BUFFERS) DELETE FROM krs WHERE nrp = '23001';
> ROLLBACK;
> ```

### Kapan Sebaiknya Tidak Memakai `EXPLAIN ANALYZE`?

- Pada query yang mengubah data produksi, tanpa transaksi yang dibatalkan.
- Untuk mengukur performa aplikasi secara keseluruhan: `EXPLAIN` hanya mengukur satu statement, bukan latency jaringan atau antrean koneksi.
- Pada query yang memakai `now()`/`random()`: hasil baris bisa berubah antar-run; fokus pada **bentuk plan** dan **buffers**, bukan milidetiknya.

---

## 2. Cara Kerja di Balik Layar: Lima Tahap Eksekusi Query

SQL masuk ke PostgreSQL melalui lima tahap:

```text
1. Parse & Analisis  ──► Cek sintaks, nama tabel/kolom, dan tipe data.
         │
2. Rewrite           ──► Terapkan aturan/view (mengembangkan definisi VIEW, dll.).
         │
3. Planner/Optimizer ──► Bandingkan biaya berbagai jalur akses, urutan & metode JOIN.
         │               Output-nya disebut Execution Plan (Physical Plan).
4. Executor          ──► Jalankan pohon operator fisik (Seq Scan, Index Scan, Hash Join...).
         │
5. Hasil             ──► Kirim baris hasil ke klien.
```

### Logical Plan vs Physical Plan

- **Logical Plan**: *"Ambil baris `krs` dengan `nrp = '23001'`."* (Apa yang diminta SQL).
- **Physical Plan**: *"Pakai `Seq Scan` pada `krs` lalu filter"* **atau** *"Pakai `Index Scan` pada `idx_krs_nrp`"*. (Bagaimana mesin mengeksekusinya).

SQL yang sama bisa mendapat **Physical Plan berbeda** tergantung:

- ukuran tabel dan jumlah halaman,
- ada/tidaknya index,
- statistik data (`pg_statistic`, hasil `ANALYZE`),
- parameter biaya (`seq_page_cost`, `random_page_cost`, `cpu_tuple_cost`),
- `work_mem` dan jumlah worker paralel.

### Bagaimana Planner Memilih?

Planner tidak mencoba semua rencana secara harfiah; ia memakai **model biaya** dan statistik. Secara sederhana:

```text
biaya Seq Scan   ≈ jumlah halaman tabel × seq_page_cost
biaya Index Scan ≈ halaman index + halaman heap yang disentuh × random_page_cost
biaya Sort       ≈ jumlah baris × log(jumlah baris) × cpu_operator_cost
```

Angka `cost` adalah **satuan relatif**, bukan milidetik. `cost=4922` bukan berarti 4,9 detik. Yang penting adalah perbandingan relatif dan kecocokan dengan `actual time`.

### Tiga Tingkat `EXPLAIN`

| Perintah | Menunjukkan Plan? | Menjalankan Query? | Waktu & Baris Nyata? | Info Blok Memori/Disk? |
| :--- | :---: | :---: | :---: | :---: |
| `EXPLAIN SELECT ...` | Ya | **Tidak** | Tidak | Tidak |
| `EXPLAIN ANALYZE SELECT ...` | Ya | **Ya!** | Ya | Tidak |
| `EXPLAIN (ANALYZE, BUFFERS) SELECT ...` | Ya | **Ya!** | Ya | **Ya** |

Gunakan `EXPLAIN` biasa untuk melihat rencana tanpa risiko; gunakan `ANALYZE, BUFFERS` saat ingin membuktikan berapa halaman yang benar-benar dibaca.

---

## 3. Bedah Output `EXPLAIN (ANALYZE, BUFFERS)` Baris demi Baris

Pastikan kamu sudah menjalankan `sql/02_reset_indexes.sql` agar berada di baseline tanpa index tambahan. Lalu jalankan:

```sql
SET search_path TO kampus, public;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs
FROM krs
WHERE nrp = '23001';
```

**Expected Output (baseline, contoh run):**

```text
 Gather  (cost=1000.00..4922.90 rows=5 width=19) (actual time=18.544..34.702 rows=4.00 loops=1)
   Workers Planned: 1
   Workers Launched: 1
   Buffers: shared hit=2084
   ->  Parallel Seq Scan on krs  (cost=0.00..3922.40 rows=3 width=19) (actual time=9.100..9.101 rows=2.00 loops=2)
         Filter: (nrp = '23001'::text)
         Rows Removed by Filter: 125010
         Buffers: shared hit=2084
 Planning:
   Buffers: shared hit=67
 Planning Time: 1.977 ms
 Execution Time: 34.789 ms
(12 rows)
```

> Angka `actual time` bisa berbeda di mesin lain. Yang relatif stabil: **bentuk plan**, **`shared hit=2084`**, dan **`Rows Removed by Filter`**. Selalu bandingkan plan, bukan hanya milidetik.

### Langkah 1: Cari Operator & Arah Pohon (Baca dari Anak Terdalam)

Baris yang menjorok ke dalam (`->`) adalah **node anak** yang menyuplai data ke **node induk** di atasnya.

Di sini: `Parallel Seq Scan on krs` membaca tabel `krs` secara berurutan (dibagi 2 proses: leader + 1 worker), menyaring `nrp = '23001'`, lalu `Gather` mengumpulkan hasilnya ke klien.

```text
Gather
  └── Parallel Seq Scan on krs
        Filter: nrp = '23001'
```

### Langkah 2: Pahami `cost=1000.00..4922.90 rows=5 width=19`

- **`cost=1000.00..4922.90`**:
  - Angka pertama (`1000.00`): perkiraan *startup cost* (biaya sebelum baris pertama keluar, misalnya menyiapkan worker).
  - Angka kedua (`4922.90`): perkiraan *total cost* hingga seluruh baris selesai.
  - **INGAT:** `cost` adalah **satuan relatif** (berbasis biaya baca halaman & CPU), **BUKAN milidetik**.
  - Biaya node induk **sudah mencakup** biaya anak-anaknya—jangan dijumlahkan lagi.
- **`rows=5`**: estimasi jumlah baris output oleh planner (berdasarkan statistik tabel).
- **`width=19`**: estimasi rata-rata ukuran satu baris output dalam **byte**.

### Langkah 3: Bandingkan Estimasi vs Realita `(actual time=... rows=... loops=...)`

- **`actual time=9.100..9.101`**: waktu nyata rata-rata per loop (milidetik) hingga baris pertama keluar dan hingga baris terakhir selesai.
- **`rows=2.00 loops=2`**: rata-rata menghasilkan 2 baris per loop, dijalankan 2 loop (2 worker) → total baris nyata = `2 × 2 = 4` baris.
- **Aturan wajib:** total baris nyata sebuah node = **`rows × loops`**.
- Bandingkan estimasi planner (`rows=5`) dengan aktual (`4`): estimasi cukup akurat. Jika estimasi `10` tetapi aktual `100.000`, curigai **statistik basi** atau **korelasi antar-kolom** (dibahas Bab 9).

### Langkah 4: Bedakan `Filter` vs `Index Cond`

- **`Filter: (nrp = '23001'::text)`**: PostgreSQL mengambil baris dari tabel dulu, lalu mengecek satu per satu apakah `nrp = '23001'`.
- **`Rows Removed by Filter: 125010`** per worker; dua worker berarti sekitar **250.020 baris dibuang**. Hanya 4 baris yang dicari, tetapi hampir seluruh tabel ikut dibaca.
- **`Index Cond: (nrp = '23001'::text)`** *(akan muncul setelah ada index)*: syarat dipakai langsung untuk menelusuri pohon index—baris yang tidak cocok tidak disentuh.

Perbedaan `Filter` dan `Index Cond` adalah salah satu sinyal terpenting dalam optimasi:

```text
Filter       -> baca banyak baris, buang yang tidak cocok
Index Cond   -> lompat langsung ke baris yang cocok
```

### Langkah 5: Lihat `Buffers` (`shared hit` / `shared read` / `temp`)

- **`shared hit=2084`**: PostgreSQL membaca **2.084 halaman** (1 halaman = 8 KB → sekitar 16,7 MB) dari *shared buffers* di memori.
- **`shared read`**: halaman tidak ada di shared buffers sehingga dibaca dari OS cache/disk.
- **`temp read / written`**: data terlalu besar untuk `work_mem` saat `Sort`/`Hash` sehingga tumpah ke disk sementara.

`Buffers` adalah metrik yang lebih stabil daripada `Execution Time`; gunakan ini untuk membandingkan efisiensi sebenarnya.

### Langkah 6: `Planning Time` vs `Execution Time`

- `Planning Time`: waktu menyusun rencana (`1.977 ms`).
- `Execution Time`: waktu menjalankan rencana (`34.789 ms`).

Query dengan `Planning Time` besar tetapi `Execution Time` kecil biasanya bukan masalah; sebaliknya, `Execution Time` besar dengan `Buffers` besar adalah sinyal untuk optimasi.

---

## 4. Empat Cara PostgreSQL Membaca Tabel (*Access Methods*)

| Access Method | Cara Kerja | Kapan Optimal? |
| :--- | :--- | :--- |
| **`Seq Scan`** | Membaca seluruh blok tabel dari awal sampai akhir secara berurutan. | Tabel kecil, **atau** query memang mengambil **porsi besar tabel** (misal >15–30% baris), **atau** tidak ada index yang cocok. |
| **`Index Scan`** | Menelusuri pohon index untuk mendapat lokasi fisik (*TID*), lalu mengambil baris ke tabel (*heap*). | Mengambil **sebagian sangat kecil** baris (selektivitas tinggi, misal 1–50 baris dari 250.000). |
| **`Index Only Scan`** | Mengambil semua kolom yang dibutuhkan **langsung dari index** tanpa menyentuh tabel, asalkan halaman tabel sudah ditandai *all-visible*. | Kolom di `SELECT` & `WHERE` seluruhnya ada di index (lewat kolom kunci atau `INCLUDE`). Periksa `Heap Fetches`: makin mendekati `0`, makin cepat. |
| **`Bitmap Index Scan` + `Bitmap Heap Scan`** | Mengumpulkan daftar lokasi halaman yang cocok ke dalam peta bit (*bitmap*) di memori, mengurutkannya berdasarkan nomor halaman, lalu membaca *heap* secara terurut (tidak acak). | Mengambil jumlah baris **menengah** (terlalu banyak untuk `Index Scan` satu-per-satu, terlalu sedikit untuk `Seq Scan`), atau menggabungkan beberapa index pada kondisi **`OR` / `AND`** (*BitmapOr* / *BitmapAnd*). |

### A. `Seq Scan` — Baseline

Plan baseline di atas adalah contoh `Seq Scan` (paralel). Semua 2.084 halaman tabel dibaca, lalu filter membuang hampir semuanya.

### B. `Index Scan` — Setelah Index pada `nrp`

```sql
CREATE INDEX idx_krs_nrp ON kampus.krs(nrp);
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';
```

**Expected Output:**

```text
 Index Scan using idx_krs_nrp on krs  (cost=0.42..23.88 rows=5 width=20) (actual time=0.048..0.049 rows=4.00 loops=1)
   Index Cond: (nrp = '23001'::text)
   Index Searches: 1
   Buffers: shared hit=1 read=3
 Planning Time: 0.198 ms
 Execution Time: 0.064 ms
```

Perhatikan: `Filter` hilang, diganti `Index Cond`; buffer turun dari **2.084** menjadi **4**. Waktu turun dari puluhan milidetik menjadi **0,064 ms**.

### C. `Index Only Scan` — Setelah Covering Index

```sql
CREATE INDEX idx_krs_nrp_cover_tgl
ON kampus.krs(nrp) INCLUDE (tanggal_krs, id_krs);
VACUUM ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';
```

**Expected Output:**

```text
 Index Only Scan using idx_krs_nrp_cover_tgl on krs  (cost=0.42..8.51 rows=5 width=19) (actual time=0.072..0.074 rows=4.00 loops=1)
   Index Cond: (nrp = '23001'::text)
   Heap Fetches: 4
   Index Searches: 1
   Buffers: shared hit=2 read=3
 Planning Time: 0.104 ms
 Execution Time: 0.091 ms
```

`Index Only Scan` berarti PostgreSQL mengambil `id_krs`, `nrp`, dan `tanggal_krs` **dari index**, tanpa membaca tabel utama. Namun tetap ada `Heap Fetches: 4` pada run ini. Mengapa?

### Mengapa `Index Only Scan` Masih Bisa Punya `Heap Fetches > 0`?

PostgreSQL memakai **MVCC**: informasi apakah sebuah baris masih terlihat oleh transaksi tidak disimpan di index, melainkan di tabel utama (*heap*). PostgreSQL punya **Visibility Map**: jika semua baris di suatu halaman sudah pasti terlihat oleh semua transaksi, `VACUUM` menandai halaman itu *all-visible*.

- Jika Visibility Map bersih → `Heap Fetches: 0` (murni baca index).
- Jika ada halaman yang belum *all-visible* (baru di-`INSERT`/`UPDATE`, atau `VACUUM` belum sempat menandai) → `Heap Fetches > 0`.

Pada run ini, `VACUUM ANALYZE` sudah dijalankan, tetapi masih ada 4 heap fetch. Ini normal pada database yang aktif; yang penting adalah **plan-nya sudah `Index Only Scan`** dan jumlah heap fetch jauh lebih kecil daripada jumlah baris tabel.

### D. `Bitmap Heap Scan` — Contoh dari GIN Trigram

`Bitmap` sering muncul saat mengambil **jumlah menengah** baris atau menggabungkan beberapa index. Contoh nyata pada `mahasiswa`:

```sql
CREATE INDEX idx_mhs_nama_trgm
ON kampus.mahasiswa USING gin (nama gin_trgm_ops);
ANALYZE kampus.mahasiswa;

EXPLAIN (ANALYZE, BUFFERS)
SELECT nrp, nama FROM mahasiswa WHERE nama ILIKE '%moko%';
```

**Expected Output (diringkas):**

```text
 Bitmap Heap Scan on mahasiswa  (cost=21.52..39.94 rows=5 width=22) (actual time=0.067..0.151 rows=20.00 loops=1)
   Recheck Cond: (nama ~~* '%moko%'::text)
   Heap Blocks: exact=20
   Buffers: shared hit=25
   ->  Bitmap Index Scan on idx_mhs_nama_trgm  (cost=0.00..21.52 rows=5 width=0) (actual time=0.043..0.043 rows=20.00 loops=1)
         Index Cond: (nama ~~* '%moko%'::text)
         Index Searches: 1
         Buffers: shared hit=5
 Execution Time: 0.417 ms
```

Cara membacanya:

1. `Bitmap Index Scan` mengumpulkan **lokasi halaman** yang mungkin cocok ke bitmap.
2. `Bitmap Heap Scan` membaca halaman-halaman itu secara terurut.
3. `Recheck Cond` mengecek ulang kondisi asli, karena bitmap bisa *lossy* (tidak menyimpan semua detail baris).

---

## 5. Hands-On: Baseline vs Index vs Covering Index

Jalankan reset terlebih dahulu dari terminal:

```bash
psql -U postgres -h localhost -d bdl_uas_lab -f sql/02_reset_indexes.sql
```

Lalu di psql:

```sql
SET search_path TO kampus, public;

-- 1. Baseline
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';

-- 2. Index biasa
CREATE INDEX idx_krs_nrp ON kampus.krs(nrp);
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';

-- 3. Covering index
CREATE INDEX idx_krs_nrp_cover_tgl
ON kampus.krs(nrp) INCLUDE (tanggal_krs, id_krs);
VACUUM ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';
```

**Ringkasan hasil nyata:**

| Tahap | Plan | Execution Time | Buffers | Keterangan |
| :--- | :--- | ---: | ---: | :--- |
| Baseline | `Parallel Seq Scan` | **34,789 ms** | `shared hit=2084` | Membaca hampir seluruh tabel lalu membuang ~250.020 baris. |
| Index `nrp` | `Index Scan` | **0,064 ms** | `hit=1 read=3` (4) | `Index Cond` langsung menuju 4 baris; heap tetap dibaca. |
| Covering `(nrp) INCLUDE (tanggal_krs,id_krs)` | `Index Only Scan` | **0,091 ms** | `hit=2 read=3` (5) | Kolom diambil dari index; `Heap Fetches: 4`. |

> **Jangan hafalkan milidetiknya.** Pada tabel kecil, `Index Only Scan` bisa terlihat sama cepat atau bahkan sedikit lebih lambat karena index-nya lebih besar. Keunggulannya baru terasa saat baris yang diambil banyak, kolom `SELECT` lebar, atau tabelnya sangat besar.

---

## 6. Lima Mitos Pemula yang Wajib Dihindari

1. **Mitos: "Muncul `Seq Scan` berarti query jelek dan wajib dikasih index."**
   - **Fakta:** Pada tabel `prodi` (10 baris) atau `mata_kuliah` (203 baris), `Seq Scan` jauh lebih cepat daripada `Index Scan`. Begitu juga jika `WHERE status = 'AKTIF'` cocok dengan **90% isi tabel**.

2. **Mitos: "`cost=9000` artinya butuh waktu 9 detik."**
   - **Fakta:** `cost` adalah angka estimasi relatif planner, bukan satuan waktu.

3. **Mitos: "Menjumlahkan `Buffers` dari node anak + node induk = total buffer query."**
   - **Fakta:** Nilai `Buffers` pada node induk **sudah merangkum** buffer anak-anaknya.

4. **Mitos: "Jika `Index Cond` muncul, query pasti sudah optimal."**
   - **Fakta:** Jika `Index Cond` cocok dengan 100.000 baris, melompati index dan heap 100.000 kali bisa lebih lambat daripada `Seq Scan`.

5. **Mitos: "Query lebih pendek teksnya = lebih cepat."**
   - **Fakta:** Subquery/CTE/JOIN yang panjang sering menghasilkan plan identik atau bahkan lebih cepat dibanding query pendek yang memicu fungsi per baris.

---

## 7. Pertanyaan Cek Pemahaman

1. Pada plan baseline, mengapa `rows=2.00 loops=2` menghasilkan total **4 baris**, bukan 2? Di mana kamu harus mengalikan `rows × loops`?
2. Apa perbedaan mendasar antara `Filter` dan `Index Cond`? Mengapa `Filter` pada 250.000 baris lebih mahal daripada `Index Cond` pada 4 baris?
3. Jika `Index Only Scan` menampilkan `Heap Fetches: 4`, apakah berarti index tidak dipakai? Jelaskan hubungannya dengan Visibility Map dan `VACUUM`.
4. Mengapa `Buffers` lebih dapat diandalkan daripada `Execution Time` saat membandingkan dua query?
5. Kapan `Seq Scan` justru **lebih baik** daripada `Index Scan`, walaupun index tersedia?
