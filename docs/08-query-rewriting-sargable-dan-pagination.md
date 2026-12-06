# Bab 8 — Query Rewriting: SARGable, `SELECT *`, `ORDER BY`, dan Pagination

Sering kali sebuah query berjalan lambat **bukan karena kurang index**, melainkan karena **cara penulisan SQL-nya membuat index yang sudah ada tidak bisa dipakai secara optimal**!

Bab ini membahas teknik menulis ulang query (*query rewriting*) tanpa mengubah hasil bisnisnya—salah satu materi favorit dalam soal **UAS identifikasi query**.

---

## 1. Untuk Apa Query Rewriting?

### Masalah yang Diselesaikan

Index B-Tree menyimpan nilai kolom **apa adanya**. Jika query membungkus kolom dengan fungsi:

```sql
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
```

maka PostgreSQL tidak bisa membandingkan `EXTRACT(...)` dengan kunci index `tanggal_krs` secara langsung. Ia harus menghitung `EXTRACT` untuk setiap baris. Akibatnya:

- `Index Cond` hilang,
- muncul `Filter`,
- query membaca jauh lebih banyak baris daripada yang dibutuhkan.

Query rewriting bertujuan menulis ulang kondisi agar **kolom tetap “polos” di sisi kiri** dan **nilai pembanding berada di sisi kanan**:

```sql
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01'
```

Hasil bisnisnya sama, tetapi planner bisa memakai index untuk **mempersempit rentang**.

### Kapan Rewriting Tidak Cukup?

- Jika memang tidak ada index yang cocok, rewrite saja tidak membuat query cepat.
- Jika query mengambil porsi besar tabel (>15–30%), `Seq Scan` bisa tetap lebih murah.
- Jika kondisi memakai wildcard di depan (`LIKE '%kata%'`), B-Tree tidak bisa membantu; perlu GIN trigram.
- Jika ekspresi memang harus dipakai (misal `lower(nama)`), buat **Expression Index** yang persis sama, bukan memaksa rewrite yang mengubah hasil.

---

## 2. Anatomi SARGable: Kolom Polos vs Kolom Terbungkus

### Template

```text
-- SARGable (index-friendly)
WHERE kolom OPERATOR konstanta

-- Non-SARGable (index sering tidak bisa mempersempit)
WHERE fungsi(kolom) OPERATOR konstanta
   OR kolom OPERATOR1 konstanta OPERATOR2 konstanta
```

Prinsipnya:

1. **Jangan bungkus kolom** dengan fungsi/aritmetika jika bisa dipindahkan ke sisi konstanta.
2. Gunakan **rentang inklusif–eksklusif** untuk tanggal.
3. Untuk wildcard di depan, gunakan **GIN trigram**, bukan B-Tree.
4. Untuk ekspresi yang sering dipakai, buat **Expression Index**.

### Tabel Rewrite yang Sering Keluar di UAS

| Bentuk Non-SARGable (Buruk) | Bentuk SARGable (Optimal) | Alasan |
| :--- | :--- | :--- |
| `WHERE EXTRACT(YEAR FROM tgl) = 2026` | `WHERE tgl >= '2026-01-01' AND tgl < '2027-01-01'` | Fungsi membungkus kolom; rentang memakai `Index Cond`. |
| `WHERE sks + 1 > 3` | `WHERE sks > 2` | Pindahkan aritmetika ke sisi konstanta. |
| `WHERE COALESCE(status, 'AKTIF') = 'AKTIF'` | `WHERE status = 'AKTIF' OR status IS NULL` | `COALESCE` membungkus kolom sehingga memblokir index biasa. |
| `WHERE upper(kode_mk) = 'MK0001'` | Simpan data terstandar + `WHERE kode_mk = 'MK0001'` *(atau Expression Index `ON (upper(kode_mk))`)* | Kolom terbungkus fungsi tidak cocok dengan B-Tree biasa. |
| `WHERE nrp LIKE '%001'` | Gunakan `pg_trgm` GIN, atau ubah kebutuhan menjadi prefix `'23001%'` | B-Tree terurut dari kiri ke kanan; wildcard di depan tidak bisa dilompati. |
| `WHERE DATE(tanggal_krs) = '2026-02-10'` | `WHERE tanggal_krs >= '2026-02-10' AND tanggal_krs < '2026-02-11'` | `DATE()` membungkus kolom; rentang tetap SARGable. |

---

## 3. Cara Kerja di Balik Layar: Mengapa `EXTRACT` Menghilangkan `Index Cond`

B-Tree menyimpan kunci `tanggal_krs` **utuh**, misalnya `2026-02-10`. Ia tidak menyimpan hasil `EXTRACT(YEAR ...)` atau `EXTRACT(MONTH ...)`.

Saat query menulis:

```sql
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2
```

PostgreSQL harus:

1. membaca nilai `tanggal_krs` dari index/tabel,
2. menghitung `EXTRACT` untuk setiap baris,
3. membandingkan hasilnya dengan `2026`/`2`.

Karena tidak ada kunci index yang bisa dibandingkan langsung, planner **tidak bisa membentuk `Index Cond`**. Ia hanya bisa memakai `Filter`.

> **Koreksi penting:** Ini **tidak selalu** berarti PostgreSQL memilih `Seq Scan`. Jika query hanya butuh `COUNT(*)`, planner bisa tetap memakai **`Index Only Scan`** untuk membaca seluruh index (lebih kecil daripada tabel), lalu memfilter semua entri. Tetapi karena tidak ada `Index Cond`, ia tetap memeriksa hampir seluruh index—jauh lebih mahal daripada rentang tanggal.

### Bukti Nyata: `EXTRACT` vs Rentang

Siapkan index:

```sql
SET search_path TO kampus, public;
CREATE INDEX idx_krs_tanggal ON kampus.krs(tanggal_krs);
ANALYZE kampus.krs;
```

**Query non-SARGable:**

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2;
```

**Expected Output (diringkas):**

```text
 Finalize Aggregate  (actual time=35.105..40.410 rows=1.00 loops=1)
   Buffers: shared hit=4 read=226
   ->  Gather  (actual time=34.738..40.398 rows=3.00 loops=1)
         ->  Parallel Index Only Scan using idx_krs_tanggal on krs
               Filter: ((EXTRACT(year FROM tanggal_krs) = '2026'::numeric)
                        AND (EXTRACT(month FROM tanggal_krs) = '2'::numeric))
               Rows Removed by Filter: 80744
               Heap Fetches: 63
               Buffers: shared hit=4 read=226
 Execution Time: 40.481 ms
```

Perhatikan:

- **Tidak ada `Index Cond`**; yang muncul `Filter`.
- Planner tetap memakai `Index Only Scan`, tetapi ia memindai hampir seluruh index dan membuang ~80.744 baris **per worker**.
- Buffer `read=226` menunjukkan banyak halaman index harus dibaca.

**Query SARGable:**

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01';
```

**Expected Output:**

```text
 Aggregate  (cost=212.15..212.16 rows=1 width=8) (actual time=0.622..0.622 rows=1.00 loops=1)
   Buffers: shared hit=11
   ->  Index Only Scan using idx_krs_tanggal on krs
         Index Cond: ((tanggal_krs >= '2026-02-01'::date)
                      AND (tanggal_krs < '2026-03-01'::date))
         Heap Fetches: 8
         Index Searches: 1
         Buffers: shared hit=11
 Execution Time: 0.644 ms
```

Perbedaan kuncinya:

| Aspek | `EXTRACT` | Rentang Tanggal |
| :--- | :--- | :--- |
| `Index Cond` | **Tidak ada** | **Ada** |
| Cara menyaring | `Filter` setelah membaca index | Lompat langsung ke rentang |
| Buffer | `hit=4 read=226` | `shared hit=11` |
| Waktu | **40,481 ms** | **0,644 ms** |
| Jumlah hasil | 7.792 | 7.792 (sama) |

> **Rentang inklusif–eksklusif:** gunakan `>= awal` dan `< awal_bulan_berikutnya`, bukan `BETWEEN '2026-02-01' AND '2026-02-28'`. Alasannya: (1) tidak perlu memikirkan tahun kabisat, dan (2) untuk `timestamptz`, `< '2026-03-01'` mencakup seluruh hari terakhir Februari. Tetap perhatikan zona waktu jika kolomnya `timestamptz`.

---

## 4. `SELECT *` vs Kolom Eksplisit

### Masalah

`SELECT *` mengambil **semua kolom**, termasuk kolom yang tidak dipakai aplikasi. Jika ada covering index yang hanya memuat beberapa kolom, `SELECT *` memaksa PostgreSQL kembali ke tabel utama (*heap*) untuk mengambil sisanya.

### Bukti Nyata

Dengan covering index:

```sql
CREATE INDEX idx_krs_nrp_inc
ON kampus.krs(nrp) INCLUDE (id_kelas, id_krs);
VACUUM ANALYZE kampus.krs;
```

**`SELECT *`:**

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM krs WHERE nrp = '23001';
```

```text
 Index Scan using idx_krs_nrp_inc on krs
   Index Cond: (nrp = '23001'::text)
   Buffers: shared hit=4
 Execution Time: 0.111 ms
```

**Kolom eksplisit yang semuanya ada di index:**

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM krs WHERE nrp = '23001';
```

```text
 Index Only Scan using idx_krs_nrp_inc on krs
   Index Cond: (nrp = '23001'::text)
   Heap Fetches: 4
   Buffers: shared hit=5
 Execution Time: 0.105 ms
```

### Cara Membacanya

- `SELECT *` → `Index Scan` (harus ke heap untuk kolom `status`, `tanggal_krs`, dll.).
- Kolom eksplisit → `Index Only Scan` (cukup dari index).
- Pada 4 baris, selisih waktunya kecil. Pada tabel lebar dengan ribuan baris, menghindari heap bisa menghemat **I/O dan memori secara signifikan**.
- Perhatikan `width`: `SELECT *` menunjukkan `width=33`, sedangkan kolom eksplisit `width=16`. Lebar baris memengaruhi `Sort`/`Hash` dan transfer jaringan.

### Tiga Kerugian `SELECT *`

1. **Menutup peluang `Index Only Scan`**.
2. **Boros memori, sort/hash buffer, dan network I/O** karena kolom besar ikut dipindahkan.
3. **Rentan perubahan skema**: penambahan kolom baru langsung mengubah output aplikasi.

---

## 5. Menghilangkan `Sort` pada `ORDER BY ... LIMIT`

### Masalah

Query menampilkan 10 KRS terbaru untuk satu mahasiswa:

```sql
SELECT id_krs, tanggal_krs, id_kelas
FROM kampus.krs
WHERE nrp = '12345'
ORDER BY tanggal_krs DESC, id_krs DESC
LIMIT 10;
```

Jika hanya ada index `(nrp)`, PostgreSQL harus:

1. mengambil **semua** baris milik `'12345'`,
2. memasukkannya ke node **`Sort`**,
3. baru memotong `LIMIT 10`.

Jika satu mahasiswa punya ribuan baris, `Sort` ini mahal.

### Solusi: Composite Index yang Mengikuti `WHERE` lalu `ORDER BY`

```sql
CREATE INDEX idx_krs_nrp_tgl_id
ON kampus.krs (nrp, tanggal_krs DESC, id_krs DESC);
VACUUM ANALYZE kampus.krs;
```

**Sebelum composite** (dengan index `nrp` yang sudah ada):

```text
 Limit  (actual time=0.124..0.125 rows=6.00 loops=1)
   ->  Sort  (actual time=0.122..0.122 rows=6.00 loops=1)
         Sort Key: tanggal_krs DESC, id_krs DESC
         Sort Method: quicksort  Memory: 25kB
         ->  Index Scan using idx_krs_nrp_inc on krs
               Index Cond: (nrp = '12345'::text)
 Execution Time: 0.148 ms
```

**Setelah composite:**

```text
 Limit  (actual time=0.066..0.068 rows=6.00 loops=1)
   Buffers: shared hit=1 read=3
   ->  Index Scan using idx_krs_nrp_tgl_id on krs
         Index Cond: (nrp = '12345'::text)
 Execution Time: 0.079 ms
```

Node `Sort` hilang. PostgreSQL mengambil 10 entri teratas yang **sudah terurut** dari index dan langsung berhenti (*top-N stop*).

> **Catatan:** Arah `ASC`/`DESC` pada multi-kolom harus konsisten dengan `ORDER BY`, atau seragam terbalik agar bisa memakai `Backward Index Scan`. Pada contoh ini index memakai `DESC` untuk `tanggal_krs` dan `id_krs`, sesuai query.

---

## 6. `OFFSET` Besar vs Keyset Pagination

### Masalah `OFFSET`

Cara paling umum untuk pagination:

```sql
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
ORDER BY id_krs
LIMIT 20 OFFSET 200000;
```

Meskipun `id_krs` adalah Primary Key, PostgreSQL tetap harus **membaca dan membuang 200.000 baris pertama**. Semakin besar halaman, semakin lambat (*linear O(offset)*).

**Expected Output:**

```text
 Limit  (actual time=32.734..32.737 rows=20.00 loops=1)
   Buffers: shared hit=2216
   ->  Index Scan using krs_pkey on krs
         (actual time=0.023..28.232 rows=200020.00 loops=1)
         Index Searches: 1
         Buffers: shared hit=2216
 Execution Time: 32.747 ms
```

Perhatikan `rows=200020`: PostgreSQL benar-benar berjalan melalui 200.020 entri index, lalu membuang 200.000 di antaranya.

### Solusi: Keyset Pagination

Gunakan nilai kunci terakhir dari halaman sebelumnya sebagai titik mulai:

```sql
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
WHERE id_krs > 200000
ORDER BY id_krs
LIMIT 20;
```

**Expected Output:**

```text
 Limit  (actual time=0.021..0.025 rows=20.00 loops=1)
   Buffers: shared hit=7
   ->  Index Scan using krs_pkey on krs
         Index Cond: (id_krs > 200000)
         (actual time=0.020..0.023 rows=20.00 loops=1)
 Execution Time: 0.032 ms
```

| Perbandingan | `OFFSET` Pagination | Keyset Pagination (`WHERE id_krs > ...`) |
| :--- | :--- | :--- |
| **Halaman ke-10.000** | Scan & buang 200.000 baris | Lompat langsung ke `200001`, baca 20 baris |
| **Buffer** | `shared hit=2216` | `shared hit=7` |
| **Waktu** | **32,747 ms** | **0,032 ms** |
| **Stabilitas saat ada `INSERT`/`DELETE`** | Baris bisa geser/duplikat antar-halaman | Stabil, tidak ada duplikat |
| **Keterbatasan** | Bisa langsung lompat ke “Halaman 500” | Cocok untuk Next/Prev & infinite scroll; butuh key terakhir |

### Anatomi Keyset untuk Kunci Majemuk

Jika urutannya `(tanggal_krs DESC, id_krs DESC)`, gunakan perbandingan tuple:

```sql
WHERE (tanggal_krs, id_krs) < (DATE '2026-02-10', 123456)
ORDER BY tanggal_krs DESC, id_krs DESC
LIMIT 20;
```

Ini menjaga urutan tetap deterministik saat ada nilai yang sama.

> **Catatan semantik:** `OFFSET 200000` dan `WHERE id_krs > 200000` tidak selalu identik jika ada baris `id_krs <= 200000` yang pernah dihapus. `OFFSET` menghitung **baris hasil saat ini**, sedangkan keyset memakai **nilai kunci**. Jelaskan perbedaan ini saat menjawab soal UAS.

---

## 7. Hands-On Verifikasi di `bdl_uas_lab`

Jalankan reset terlebih dahulu:

```bash
psql -U postgres -h localhost -d bdl_uas_lab -f sql/02_reset_indexes.sql
```

Lalu:

```sql
SET search_path TO kampus, public;

-- Eksperimen 1: EXTRACT vs Rentang Tanggal
CREATE INDEX idx_krs_tanggal ON kampus.krs(tanggal_krs);
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2;

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01';

-- Eksperimen 2: OFFSET besar vs Keyset
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, id_kelas
FROM krs
ORDER BY id_krs
LIMIT 20 OFFSET 200000;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, id_kelas
FROM krs
WHERE id_krs > 200000
ORDER BY id_krs
LIMIT 20;
```

### Ringkasan Hasil

| Eksperimen | Plan | Waktu | Buffer |
| :--- | :--- | ---: | ---: |
| `EXTRACT` | `Parallel Index Only Scan` + `Filter` | **40,481 ms** | `hit=4 read=226` |
| Rentang tanggal | `Index Only Scan` + `Index Cond` | **0,644 ms** | `shared hit=11` |
| `OFFSET 200000` | `Index Scan`, 200.020 baris dibaca | **32,747 ms** | `shared hit=2216` |
| Keyset `id_krs > 200000` | `Index Scan`, 20 baris | **0,032 ms** | `shared hit=7` |

Keduanya mengembalikan **jumlah baris yang sama** (7.792 untuk Februari 2026; 20 untuk halaman), tetapi biaya fisiknya berbeda jauh.

---

## 8. Pertanyaan Cek Pemahaman

1. Mengapa `EXTRACT(YEAR FROM tanggal_krs) = 2026` tidak bisa membentuk `Index Cond`, sedangkan `tanggal_krs >= '2026-01-01'` bisa? Jelaskan dari cara B-Tree menyimpan kunci.
2. Pada bukti `EXTRACT`, planner tetap memakai `Index Only Scan`. Mengapa ini tidak berarti query sudah optimal? Di mana pemborosan kerjanya?
3. Kapan `SELECT *` tetap menghasilkan `Index Scan` yang sama cepat dengan kolom eksplisit, dan kapan perbedaannya menjadi besar?
4. Mengapa composite index `(nrp, tanggal_krs DESC, id_krs DESC)` bisa menghilangkan node `Sort`, sedangkan index `(nrp)` saja tidak?
5. Mengapa keyset pagination jauh lebih cepat daripada `OFFSET 200000`? Apa trade-off-nya dibanding pagination berbasis nomor halaman?
6. Jika tabel memiliki `timestamptz`, mengapa `< '2026-03-01'` lebih aman daripada `BETWEEN '2026-02-01' AND '2026-02-28'`? Kaitkan dengan zona waktu dan tahun kabisat.
