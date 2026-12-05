# Bab 6 — Cara Kerja Optimizer & Membaca `EXPLAIN (ANALYZE, BUFFERS)` dari Nol

Pernahkah kamu menulis query `SELECT` yang hasilnya **100% benar**, tapi ketika dijalankan di tabel besar aplikasi terasa macet puluhan detik? Masalahnya bukan pada kebenaran logika SQL, melainkan pada **berapa banyak pekerjaan fisik** (baca blok disk/memori, sortir, loop) yang dilakukan PostgreSQL untuk menghasilkan data tersebut.

Bab ini membedah cara PostgreSQL menyusun rencana eksekusi dan cara membaca `EXPLAIN` baris demi baris—kemampuan inti untuk optimasi query maupun UAS.

---

## 1. Lima Tahap Eksekusi Query di PostgreSQL

SQL bersifat **deklaratif**: kita menyebutkan *apa* yang dicari, PostgreSQL menentukan *bagaimana* cara mengambilnya melalui 5 tahap:

```
1. Parse & Analisis  ──► Cek sintaks SQL, nama tabel/kolom, dan tipe data.
         │
2. Rewrite           ──► Terapkan rule/view (mengembangkan definisi VIEW, dll.).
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

SQL yang sama persis bisa mendapat **Physical Plan berbeda** tergantung ukuran tabel, ada/tidaknya index, statistik data, dan parameter konfigurasi memori.

---

## 2. Perbedaan `EXPLAIN`, `EXPLAIN ANALYZE`, dan `EXPLAIN (ANALYZE, BUFFERS)`

| Perintah | Menunjukkan Plan? | Menjalankan Query? | Waktu & Baris Nyata? | Info Blok Memori/Disk? |
| :--- | :---: | :---: | :---: | :---: |
| `EXPLAIN SELECT ...` | Ya | **Tidak** | Tidak | Tidak |
| `EXPLAIN ANALYZE SELECT ...` | Ya | **Ya!** | Ya | Tidak |
| `EXPLAIN (ANALYZE, BUFFERS) SELECT ...` | Ya | **Ya!** | Ya | **Ya** |

> **WARNING (Keselamatan Praktikum):** `EXPLAIN ANALYZE` **benar-benar mengeksekusi** perintah SQL! Jika kamu menguji `UPDATE`, `DELETE`, atau `INSERT`, bungkus dengan transaksi lalu batalkan:
> ```sql
> BEGIN;
> EXPLAIN (ANALYZE, BUFFERS) DELETE FROM krs WHERE nrp = '23001';
> ROLLBACK;
> ```

---

## 3. Membedah Output `EXPLAIN (ANALYZE, BUFFERS)` Baris demi Baris

Pastikan kamu sudah menjalankan `sql/02_reset_indexes.sql` terlebih dahulu (kondisi baseline tanpa index tambahan), lalu jalankan query ini pada `bdl_uas_lab`:

```sql
SET search_path TO kampus, public;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs
FROM krs
WHERE nrp = '23001';
```

Contoh keluaran nyata pada PostgreSQL 18 (angka bisa sedikit berbeda di laptopmu):

```text
Gather  (cost=1000.00..4922.90 rows=5 width=19) (actual time=16.887..43.415 rows=4.00 loops=1)
  Workers Planned: 1
  Workers Launched: 1
  Buffers: shared hit=2084
  ->  Parallel Seq Scan on krs  (cost=0.00..3922.40 rows=3 width=19) (actual time=8.268..8.269 rows=2.00 loops=2)
        Filter: (nrp = '23001'::text)
        Rows Removed by Filter: 125010
        Buffers: shared hit=2084
Planning:
  Buffers: shared hit=67
Planning Time: 1.147 ms
Execution Time: 43.517 ms
```

Mari kita baca **6 komponen penting** dari output tersebut:

### Langkah 1: Cari Operator & Arah Pohon (Baca dari Anak Terdalam!)
Baris yang menjorok ke dalam (`->`) adalah **node anak** yang menyuplai data ke **node induk** di atasnya.
Di sini: `Parallel Seq Scan on krs` membaca tabel `krs` secara berurutan (dibagi 2 worker/proses: leader + 1 worker), menyaring `nrp = '23001'`, lalu `Gather` mengumpulkan hasilnya ke klien.

### Langkah 2: Pahami `cost=1000.00..4922.90 rows=5 width=19`
- **`cost=1000.00..4922.90`**:
  - Angka pertama (`1000.00`): perkiraan *startup cost* (biaya sebelum baris pertama keluar, misal biaya menyiapkan worker/sort).
  - Angka kedua (`4922.90`): perkiraan *total cost* hingga seluruh baris selesai.
  - **INGAT:** `cost` adalah **satuan relatif** (berbasis biaya baca halaman & CPU), **BUKAN milidetik**! `cost=4922` bukan berarti 4,9 detik.
  - Biaya node induk **sudah mencakup** biaya anak-anaknya—jangan dijumlahkan lagi!
- **`rows=5`**: Estimasi jumlah baris output oleh planner (berdasarkan statistik tabel).
- **`width=19`**: Estimasi rata-rata ukuran 1 baris output dalam **byte**.

### Langkah 3: Bandingkan Estimasi vs Realita `(actual time=... rows=... loops=...)`
- **`actual time=8.268..8.269`**: Waktu nyata rata-rata per loop (dalam **milidetik**) hingga baris pertama keluar (`8.268 ms`) dan hingga baris terakhir selesai (`8.269 ms`).
- **`rows=2.00 loops=2`**: Rata-rata menghasilkan 2 baris per loop, dan dijalankan sebanyak 2 loop (2 worker) → total baris asli = `2 × 2 = 4` baris!
  - **Aturan Wajib:** Total baris nyata sebuah node = **`rows × loops`**.
  - Bandingkan dengan estimasi planner (`rows=5` vs aktual `4`): estimasi akurat! Jika estimasi meleset jauh (misal estimasi `10`, aktual `100.000`), artinya **statistik basi** atau ada **korelasi antar-kolom** (lihat Bab 9).

### Langkah 4: Bedakan `Filter` vs `Index Cond`
- **`Filter: (nrp = '23001'::text)`**: PostgreSQL mengambil seluruh baris tabel dulu, lalu mengecek satu per satu apakah `nrp = '23001'`.
- **`Rows Removed by Filter: 125010`** (per worker, total ~250.019 baris dibuang!): Hanya 4 baris yang dicari, tapi **250 ribu baris ikut dibaca dan dibuang**! Ini sinyal kuat adanya pemborosan besar.
- **`Index Cond: (nrp = '23001'::text)`** *(akan muncul setelah ada index)*: Syarat dipakai langsung untuk menelusuri pohon index—baris yang tidak cocok tidak disentuh sama sekali.

### Langkah 5: Lihat `Buffers` (`shared hit` / `shared read` / `temp`)
- **`shared hit=2084`**: PostgreSQL membaca **2.084 halaman/blok data** (1 blok = 8 KB → ~16,7 MB data!) dari memori *shared buffers*.
- **`shared read`**: Blok tidak ada di *shared buffers* sehingga harus dibaca dari OS cache / disk fisik.
- **`temp read / written`**: Data terlalu besar untuk memori (`work_mem`) saat Sort atau Hash sehingga tumpah ke disk sementara.

### Langkah 6: `Planning Time` vs `Execution Time`
- `Planning Time`: Waktu menyusun rencana eksekusi (`1.147 ms`).
- `Execution Time`: Waktu menjalankan rencana eksekusi (`43.517 ms`).

---

## 4. Empat Cara PostgreSQL Membaca Tabel (*Access Methods*)

Sebelum buru-buru membuat index, kenali 4 cara utama PostgreSQL membaca data:

| Access Method | Cara Kerja | Kapan Optimal? |
| :--- | :--- | :--- |
| **`Seq Scan`** | Membaca seluruh blok tabel dari awal sampai akhir secara berurutan. | Tabel kecil, **atau** query memang mengambil **porsi besar tabel** (misal >15–30% baris), **atau** tidak ada index yang cocok. |
| **`Index Scan`** | Menelusuri pohon index untuk mendapat lokasi fisik (*TID*), lalu mengambil baris ke tabel (*heap*). | Mengambil **sebagian sangat kecil** baris (selektivitas tinggi, misal 1–50 baris dari 250.000). |
| **`Index Only Scan`** | Mengambil semua kolom yang dibutuhkan **langsung dari index** tanpa menyentuh tabel (*heap*), asalkan halaman tabel sudah ditandai *all-visible*. | Kolom di `SELECT` & `WHERE` seluruhnya ada di index (lewat kolom kunci atau `INCLUDE`). Periksa `Heap Fetches`: makin mendekati `0`, makin cepat! |
| **`Bitmap Index Scan` + `Bitmap Heap Scan`** | Mengumpulkan daftar lokasi halaman yang cocok ke dalam peta bit (*bitmap*) di memori, mengurutkannya berdasarkan nomor halaman, lalu membaca *heap* secara terurut (tidak acak). | Mengambil jumlah baris **menengah** (terlalu banyak untuk `Index Scan` satu-per-satu, terlalu sedikit untuk `Seq Scan`), atau menggabungkan beberapa index pada kondisi **`OR` / `AND`** (*BitmapOr* / *BitmapAnd*). |

### Mengapa `Index Only Scan` Masih Bisa Punya `Heap Fetches > 0`?
PostgreSQL menggunakan **MVCC** (*Multi-Version Concurrency Control*): informasi apakah sebuah baris sudah di-commit/masih berlaku tidak disimpan di dalam index, melainkan di tabel utama (*heap*). Namun PostgreSQL punya **Visibility Map**: jika semua baris di suatu halaman tabel sudah pasti terlihat oleh semua transaksi, `VACUUM` menandai halaman itu *all-visible*.
- Jika Visibility Map bersih → `Heap Fetches: 0` (murni baca index, super cepat!).
- Jika banyak baris baru di-`INSERT`/`UPDATE` dan belum di-`VACUUM` → `Heap Fetches` naik.

---

## 5. Lima Mitos Pemula yang Wajib Dihindari (Penting di UAS!)

1. **Mitos: *"Muncul `Seq Scan` berarti query jelek dan wajib dikasih index."***
   - **Fakta:** Pada tabel `prodi` (10 baris) atau `mata_kuliah` (203 baris), `Seq Scan` **jauh lebih cepat** daripada `Index Scan` (cukup baca 1–2 halaman berurutan tanpa lompat ke halaman index). Begitu juga jika `WHERE status = 'AKTIF'` cocok dengan **90% isi tabel**!
2. **Mitos: *"`cost=9000` artinya butuh waktu 9 detik."***
   - **Fakta:** `cost` adalah angka estimasi relatif planner, bukan satuan waktu.
3. **Mitos: *"Menjumlahkan `Buffers` dari node anak + node induk = total buffer query."***
   - **Fakta:** Nilai `Buffers` pada node induk **sudah merangkum** buffer anak-anaknya.
4. **Mitos: *"Jika `Index Cond` muncul, query pasti sudah optimal."***
   - **Fakta:** Jika kondisi `Index Cond` ternyata cocok dengan 100.000 baris, melompati index dan heap 100.000 kali bisa lebih lambat daripada `Seq Scan`.
5. **Mitos: *"Query lebih pendek teksnya = lebih cepat."***
   - **Fakta:** Subquery/CTE/JOIN yang panjang sering menghasilkan *plan* identik atau bahkan lebih cepat dibanding query pendek yang memicu fungsi per baris.

---

## 6. Hands-On Mini — Membandingkan `Seq Scan` vs `Index Scan` vs `Index Only Scan`

Jalankan eksperimen singkat ini pada `bdl_uas_lab`:

```sql
SET search_path TO kampus, public;

-- 1. Baseline (sudah kita lihat di atas: ~43 ms, Parallel Seq Scan, shared hit=2084)
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';

-- 2. Buat Index B-Tree pada krs(nrp)
CREATE INDEX IF NOT EXISTS idx_krs_nrp ON kampus.krs(nrp);
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';
-- Amati perubahan: berubah menjadi Index Scan / Bitmap Heap Scan!
-- Buffers turun drastis dari ~2084 menjadi hanya ~4-10 hit!

-- 3. Uji Covering Index untuk Index Only Scan
CREATE INDEX IF NOT EXISTS idx_krs_nrp_inc ON kampus.krs(nrp) INCLUDE (tanggal_krs, id_krs);
VACUUM ANALYZE kampus.krs; -- Agar Visibility Map bersih (Heap Fetches: 0)

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, tanggal_krs FROM krs WHERE nrp = '23001';
-- Amati: muncul "Index Only Scan" dan "Heap Fetches: 0"!
```

*(Jangan lupa: nanti setelah selesai Bab 6–7, jalankan `psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql` bila ingin mengulang dari baseline bersih.)*
