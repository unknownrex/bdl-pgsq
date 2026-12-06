# Bab 7 — Jenis & Strategi Index PostgreSQL (B-Tree, Hash, GIN, GiST, BRIN & Desain Lanjut)

Bayangkan kamu mencari satu kata di dalam buku tebal 1.000 halaman. Tanpa daftar indeks di belakang buku, kamu harus membuka halaman 1 sampai 1.000 satu per satu (*Sequential Scan*). Dengan daftar indeks, kamu langsung melompat ke halaman yang tepat.

Namun ingat: **indeks membuat buku lebih tebal dan setiap kali ada revisi isi buku, daftar indeks di belakang harus ikut diperbarui!** Prinsip yang sama persis berlaku di database.

---

## 1. Untuk Apa Index? Kapan Memakai, Kapan Tidak

### Masalah yang Diselesaikan

Tanpa index, PostgreSQL harus membaca **seluruh tabel** untuk menemukan sedikit baris:

```sql
SELECT id_krs, id_kelas
FROM kampus.krs
WHERE nrp = '23001';
```

Pada `krs` yang berisi 250.023 baris, query ini membaca sekitar **2.084 halaman** (≈16 MB) lalu membuang hampir semuanya. Index B-Tree pada `nrp` menyimpan kunci terurut sehingga PostgreSQL bisa **melompat langsung** ke 4 baris yang cocok.

### Kapan Index **Tidak** Perlu?

Index bukan obat untuk semua query lambat. Index justru merugikan jika:

| Situasi | Mengapa Index Tidak Membantu |
| :--- | :--- |
| Tabel sangat kecil (`prodi` 10 baris, `mata_kuliah` 203 baris) | Membaca 1–2 halaman tabel berurutan lebih murah daripada menelusuri index lalu heap. |
| Query mengambil **porsi besar** tabel (>15–30%) | `Seq Scan` berurutan lebih murah daripada melompat ke ribuan halaman heap secara acak. |
| Tabel sangat sering di-`INSERT`/`UPDATE`/`DELETE` | Setiap index harus ikut diperbarui; write menjadi lebih lambat. |
| Kolom kardinalitas rendah (misal `status` hanya `AKTIF`/`BATAL`) | Index tidak banyak menyaring; partial index lebih masuk akal daripada index penuh. |
| Query memakai fungsi di sisi kolom (`EXTRACT`, `lower`) tanpa expression index | B-Tree biasa tidak bisa mencocokkan ekspresi. |
| `LIKE '%kata%'` tanpa trigram/GIN | B-Tree hanya bisa prefix `'kata%'`, bukan wildcard di depan. |

> **Prinsip:** Index mempercepat **baca** dengan biaya **tulis** dan **disk**. Selalu ukur dengan `EXPLAIN (ANALYZE, BUFFERS)` sebelum dan sesudah.

---

## 2. Anatomi `CREATE INDEX`

### Template Sintaks

```text
CREATE [UNIQUE] INDEX [CONCURRENTLY] [IF NOT EXISTS] nama_index
ON [ONLY] nama_tabel
[USING metode_index]
(
    kolom_atau_ekspresi [opclass] [ASC | DESC] [NULLS FIRST | NULLS LAST],
    ...
)
[INCLUDE (kolom_payload, ...)]
[WITH (parameter_penyimpanan = nilai, ...)]
[WHERE predikat];
```

| Bagian | Arti | Wajib? |
| :--- | :--- | :---: |
| `CREATE INDEX` | Membuat struktur index baru. | Ya |
| `UNIQUE` | Menjamin nilai kunci unik; juga dipakai constraint `UNIQUE`. | Opsional |
| `CONCURRENTLY` | Membuat index tanpa mengunci tabel dari write; lebih lambat dan tidak boleh di dalam transaksi. | Opsional |
| `IF NOT EXISTS` | Lewati jika index dengan nama sama sudah ada. | Opsional |
| `ON nama_tabel` | Tabel yang diindeks. | Ya |
| `USING btree` | Metode index; default `btree`. | Opsional |
| `(kolom)` | Kolom kunci index, urut dari kiri ke kanan. | Ya |
| `INCLUDE (...)` | Kolom tambahan yang disimpan di daun index, bukan sebagai kunci pencarian. | Opsional |
| `WHERE ...` | Partial index: hanya mengindeks baris yang memenuhi predikat. | Opsional |

Contoh paling dasar:

```sql
CREATE INDEX idx_krs_nrp ON kampus.krs(nrp);
ANALYZE kampus.krs;
```

`ANALYZE` memperbarui statistik agar planner tahu berapa baris yang kira-kira cocok. Tanpa statistik yang segar, planner bisa memilih plan yang buruk.

> **Catatan locking:** `CREATE INDEX` biasa mengambil lock yang memblokir write ke tabel selama pembuatan. Untuk tabel produksi yang besar, pertimbangkan `CREATE INDEX CONCURRENTLY`—tetapi ia tidak boleh dijalankan di dalam blok transaksi dan bisa meninggalkan index `INVALID` jika gagal.

---

## 3. Cara Kerja di Balik Layar: Lima Jenis Index

### A. B-Tree — Raksasa Serbaguna

B-Tree adalah **pohon seimbang** yang menyimpan kunci **terurut**. Setiap node berisi beberapa kunci dan pointer ke anak.

```text
                 [ root: 100 | 200 ]
                /          |          \
     [branch: 20|50]   [branch:120|170]  [branch:220|270]
        /   |   \          /    \             /     \
     leaf  leaf leaf    leaf   leaf         leaf    leaf
      │
      └── (kunci, TID) -> halaman & posisi baris di heap
```

Konsekuensi:

- Pencarian **equality** (`=`) dan **range** (`<`, `>`, `BETWEEN`) efisien: `O(log n)`.
- Bisa mendukung `ORDER BY` karena kunci sudah terurut.
- Bisa mendukung `LIKE 'abc%'` (prefix) karena B-Tree mencari rentang awalan.
- **Tidak** bisa mendukung `LIKE '%abc%'` (wildcard di depan) dengan baik.

**Leftmost Prefix** pada composite index: index `(A, B)` bisa dipakai untuk `WHERE A = ...` atau `WHERE A = ... AND B = ...`, tetapi **tidak** untuk `WHERE B = ...` saja. Urutan kolom sangat penting.

### B. Hash — Hanya Equality

Hash index mengubah nilai kunci menjadi **bucket** lewat fungsi hash.

```text
nilai '23001' --hash--> bucket 7 --> daftar TID
```

- Cocok hanya untuk `=` (exact match).
- Tidak mendukung `<`, `>`, `BETWEEN`, `ORDER BY`, atau prefix.
- Sejak PostgreSQL 10 sudah *crash-safe* (WAL-logged), tetapi B-Tree biasanya sudah cukup cepat untuk equality.

### C. GIN — Inverted Index untuk Banyak Token

GIN (*Generalized Inverted Index*) memetakan **setiap token** ke daftar baris yang memilikinya—seperti indeks kata di mesin pencari.

#### Trigram (`pg_trgm`) untuk `ILIKE '%...%'`

Trigram memecah string menjadi potongan tiga karakter. Contoh `'moko'` kira-kira menghasilkan token:

```text
'  m', ' mo', 'mok', 'oko', 'ko '
```

Query `nama ILIKE '%moko%'` diterjemahkan menjadi pencarian token-token tersebut, lalu GIN mengembalikan kandidat baris. Karena itu wildcard di depan tetap bisa dioptimasi—sesuatu yang tidak bisa dilakukan B-Tree.

```sql
CREATE INDEX idx_mhs_nama_trgm
ON kampus.mahasiswa USING gin (nama gin_trgm_ops);
```

#### JSONB untuk `@>`

Untuk `extra jsonb`, GIN menyimpan token kunci/nilai. Query:

```sql
SELECT * FROM presensi_raw
WHERE extra @> '{"ip":"10.0.1.10"}';
```

dapat memakai `Bitmap Index Scan` pada index GIN, lalu `Bitmap Heap Scan` untuk mengambil baris.

> **Biaya GIN:** pembacaan sangat cepat, tetapi `INSERT`/`UPDATE` lebih mahal karena harus memperbarui banyak entri token. GIN juga punya *pending list* untuk menunda sebagian update.

### D. GiST — Untuk Data Berdimensi/Rentang

GiST (*Generalized Search Tree*) adalah kerangka pohon seimbang yang bisa diperluas untuk tipe data khusus:

- data spasial (`point`, `PostGIS`),
- tipe `range` (`int4range`, `tsrange`) dengan operator `&&`, `@>`,
- pencarian tetangga terdekat (KNN) dengan `<->`.

GiST cocok saat kamu mencari **tumpang tindih rentang** atau **lokasi terdekat**, bukan sekadar equality/range biasa. Untuk kasus teks/angka sederhana, B-Tree lebih murah.

### E. BRIN — Min-Max per Blok, Sangat Kecil

BRIN (*Block Range Index*) tidak menyimpan setiap nilai. Ia menyimpan **nilai minimum dan maksimum** untuk setiap kelompok halaman fisik (default 128 halaman; bisa diatur `pages_per_range`).

```text
Blok 1-64   : min ts = 2026-05-10, max ts = 2026-06-01
Blok 65-128 : min ts = 2026-06-01, max ts = 2026-07-15
...
```

Saat query mencari `ts >= '2026-11-28'`, PostgreSQL bisa **melewati** blok-blok yang max-nya lebih kecil dari batas. Index-nya sangat kecil, tetapi hanya efektif jika data **tersimpan terurut secara fisik** (misalnya timestamp pada tabel append-only). Jika data diacak, hampir semua blok harus diperiksa dan BRIN tidak berguna.

### Ringkasan Lima Jenis

| Tipe | Struktur | Operator Utama | Ukuran | Kapan Dipakai |
| :--- | :--- | :--- | :--- | :--- |
| **B-Tree** | Pohon terurut | `=`, `<`, `>`, `BETWEEN`, `ORDER BY`, prefix `LIKE` | Sedang | Default untuk hampir semua kasus. |
| **Hash** | Bucket hash | `=` saja | Sedang | Equality murni; jarang lebih baik dari B-Tree. |
| **GIN** | Inverted token | `@>`, `?`, `@@`, `ILIKE '%...%'` (trigram) | Besar | JSONB, array, full-text, substring. |
| **GiST** | Pohon multidimensi | `&&`, `@>`, `<->` | Sedang–besar | Spasial, range, KNN. |
| **BRIN** | Min-max per blok | Range pada data terurut | **Sangat kecil** | Time-series/log besar yang append-only. |

> **Catatan tentang "Bitmap Index":** PostgreSQL **tidak** punya tipe index fisik `USING bitmap`. Yang ada adalah **`Bitmap Index Scan`** sebagai metode eksekusi sementara yang dibangun dari B-Tree/GIN, lalu `Bitmap Heap Scan`. Istilah "Bitmap Index" di slide Oracle/teori data warehouse berbeda dengan PostgreSQL.

---

## 4. Empat Pola Desain Index Lanjut

### A. Composite Index & Aturan Urutan Kolom

```sql
CREATE INDEX idx_krs_nrp_tgl_id
ON kampus.krs (nrp, tanggal_krs DESC, id_krs DESC);
```

Aturan **ESR** (*Equality → Sort → Range*):

- **Equality** di depan: `nrp = '12345'`.
- **Sort** di tengah: `tanggal_krs DESC`.
- **Range** di belakang: `id_krs > ...` (jika ada).

Query yang cocok:

```sql
SELECT id_krs, tanggal_krs, id_kelas
FROM kampus.krs
WHERE nrp = '12345'
ORDER BY tanggal_krs DESC, id_krs DESC
LIMIT 10;
```

**Sebelum composite index** (hanya ada index `nrp`):

```text
 Limit
   ->  Sort  (Sort Key: tanggal_krs DESC, id_krs DESC)
         Sort Method: quicksort  Memory: 25kB
         ->  Index Scan using idx_krs_nrp_inc on krs
               Index Cond: (nrp = '12345'::text)
 Execution Time: 0.148 ms
```

**Setelah composite index:**

```text
 Limit  (actual time=0.066..0.068 rows=6.00 loops=1)
   Buffers: shared hit=1 read=3
   ->  Index Scan using idx_krs_nrp_tgl_id on krs
         Index Cond: (nrp = '12345'::text)
 Execution Time: 0.079 ms
```

Node `Sort` hilang. PostgreSQL mengambil 10 entri teratas yang **sudah terurut** dari index, lalu berhenti (*top-N stop*).

> **Leftmost prefix:** Index `(nrp, tanggal_krs, id_krs)` tidak bisa dipakai efisien untuk `WHERE tanggal_krs = ...` saja. Kolom paling kiri harus muncul dalam kondisi equality/range agar kolom berikutnya bisa dimanfaatkan.

### B. Covering Index (`INCLUDE`)

```sql
CREATE INDEX idx_krs_nrp_inc
ON kampus.krs(nrp) INCLUDE (id_kelas, id_krs);
```

Kolom di `INCLUDE` disimpan sebagai **payload** di daun B-Tree; bukan kunci pencarian, tetapi cukup untuk `SELECT` tanpa menyentuh heap.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM krs WHERE nrp = '23001';
```

```text
 Index Only Scan using idx_krs_nrp_inc on krs
   Index Cond: (nrp = '23001'::text)
   Heap Fetches: 4
   Buffers: shared hit=2 read=3
 Execution Time: 0.107 ms
```

Bandingkan dengan index biasa:

```text
 Index Scan using idx_krs_nrp on krs
   Index Cond: (nrp = '23001'::text)
   Buffers: shared hit=1 read=3
 Execution Time: 0.141 ms
```

Perhatikan trade-off ukuran:

| Index | Ukuran |
| :--- | ---: |
| `idx_krs_nrp` (kunci saja) | **2.872 kB** |
| `idx_krs_nrp_inc` (dengan `INCLUDE`) | **9.920 kB** |

Covering index ~3,5× lebih besar. Jangan memasukkan kolom `text` panjang ke `INCLUDE` tanpa alasan.

### C. Partial Index (`WHERE ...`)

```sql
CREATE INDEX idx_krs_batal_nrp
ON kampus.krs(nrp)
WHERE status = 'BATAL';
```

Hanya baris `status = 'BATAL'` (~10% tabel) yang diindeks. Query **wajib** menyertakan predikat yang sama agar index dipakai:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas
FROM krs
WHERE nrp = '23001' AND status = 'BATAL';
```

```text
 Index Scan using idx_krs_batal_nrp on krs
   Index Cond: (nrp = '23001'::text)
   Buffers: shared hit=1 read=2
 Execution Time: 0.065 ms
```

Ukuran:

| Index | Ukuran |
| :--- | ---: |
| `idx_krs_nrp` (semua baris) | **2.872 kB** |
| `idx_krs_batal_nrp` (hanya `BATAL`) | **568 kB** |

Partial index juga mengurangi biaya write: `INSERT` untuk KRS `AKTIF` tidak perlu memperbarui index ini.

> **Jebakan:** Partial index `WHERE status = 'AKTIF'` mencakup ~90% baris, jadi ukurannya hampir sama dengan index penuh. Partial index baru masuk akal untuk **minoritas** data.

### D. Expression Index

Jika query sering memakai `lower(nama)`:

```sql
CREATE INDEX idx_mhs_lower_nama ON kampus.mahasiswa (lower(nama));
```

Maka query berikut bisa memakai index:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT nrp, nama
FROM kampus.mahasiswa
WHERE lower(nama) = 'budi santoso';
```

```text
 Index Scan using idx_mhs_lower_nama on mahasiswa
   Index Cond: (lower(nama) = 'budi santoso'::text)
   Buffers: shared hit=1 read=2
 Execution Time: 0.076 ms
```

Ukuran index ini **1.552 kB**. Ingat Bab 4: ekspresi index wajib **`IMMUTABLE`**. `lower()` immutable, jadi aman; function yang membaca tabel tidak boleh dipakai di sini.

---

## 5. Hands-On Lengkap: Baseline vs Optimasi (`A1–A5` → `B1–B6`)

Jalankan reset terlebih dahulu:

```bash
psql -U postgres -h localhost -d bdl_uas_lab -f sql/02_reset_indexes.sql
```

### Langkah 1: Ukur Baseline (Sebelum Index Tambahan)

```sql
SET search_path TO kampus, public;

-- A1: Cari KRS milik satu mahasiswa
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM krs WHERE nrp = '23001';

-- A2: Hitung peserta satu kelas
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs WHERE id_kelas = 101;

-- A3: Cari nama mengandung substring (case-insensitive)
EXPLAIN (ANALYZE, BUFFERS)
SELECT nrp, nama FROM mahasiswa WHERE nama ILIKE '%moko%';

-- A4: Query raw presensi 7 hari terakhir untuk kelas 100
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM presensi_raw
WHERE id_kelas = 100
  AND ts BETWEEN now() - interval '7 days' AND now();

-- A5: Query JSONB containment
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM presensi_raw
WHERE extra @> '{"ip":"10.0.1.10"}';
```

**Ringkasan baseline nyata:**

| Kode | Plan | Execution Time | Buffers | Baris Hasil |
| :--- | :--- | ---: | ---: | ---: |
| A1 | `Parallel Seq Scan` pada `krs` | 33,424 ms | `shared hit=2084` | 4 |
| A2 | `Parallel Seq Scan` pada `krs` | 33,767 ms | `shared hit=2084` | 1 (count 96) |
| A3 | `Seq Scan` pada `mahasiswa` | 16,975 ms | `shared hit=417` | 20 |
| A4 | `Parallel Seq Scan` pada `presensi_raw` | 42,605 ms | `shared hit=5175` | 103 |
| A5 | `Parallel Seq Scan` pada `presensi_raw` | 152,280 ms | `shared hit=5175` | 35 |

Contoh plan A1 (diringkas):

```text
 Gather  (actual time=16.099..33.335 rows=4.00 loops=1)
   Buffers: shared hit=2084
   ->  Parallel Seq Scan on krs
         Filter: (nrp = '23001'::text)
         Rows Removed by Filter: 125010
 Execution Time: 33.424 ms
```

### Langkah 2: Terapkan Index Tepat Sasaran (`B1–B6`) & Ukur Ulang

```sql
-- B1: B-Tree dasar untuk FK & filter umum
CREATE INDEX idx_krs_nrp     ON kampus.krs(nrp);
CREATE INDEX idx_krs_idkelas ON kampus.krs(id_kelas);
CREATE INDEX idx_nilai_idkrs ON kampus.nilai(id_krs);
CREATE INDEX idx_kelas_mk_thsms ON kampus.kelas_kuliah(kode_mk, tahun, semester);
ANALYZE kampus.krs;
ANALYZE kampus.nilai;
ANALYZE kampus.kelas_kuliah;

-- B2: Covering index untuk A1
CREATE INDEX idx_krs_nrp_inc ON kampus.krs(nrp) INCLUDE (id_kelas, id_krs);
VACUUM ANALYZE kampus.krs;

-- B3: Partial index untuk data minoritas
CREATE INDEX idx_krs_batal_nrp ON kampus.krs(nrp) WHERE status = 'BATAL';
ANALYZE kampus.krs;

-- B4: Trigram GIN untuk ILIKE '%moko%'
CREATE INDEX idx_mhs_nama_trgm
ON kampus.mahasiswa USING gin (nama gin_trgm_ops);
ANALYZE kampus.mahasiswa;

-- B5: BRIN untuk time-series
CREATE INDEX idx_pr_brin_ts
ON kampus.presensi_raw USING brin (ts) WITH (pages_per_range = 64);
ANALYZE kampus.presensi_raw;

-- B6: GIN untuk JSONB
CREATE INDEX idx_pr_extra_gin
ON kampus.presensi_raw USING gin (extra);
ANALYZE kampus.presensi_raw;
```

**Ringkasan setelah index:**

| Kode | Plan | Execution Time | Buffers | Catatan |
| :--- | :--- | ---: | ---: | :--- |
| A1 (B1) | `Index Scan` `idx_krs_nrp` | 0,141 ms | `hit=1 read=3` | `Index Cond` pada `nrp`. |
| A1 (B2) | `Index Only Scan` `idx_krs_nrp_inc` | 0,107 ms | `hit=2 read=3` | `Heap Fetches: 4`. |
| A2 | `Index Only Scan` `idx_krs_idkelas` | 0,112 ms | `hit=5 read=2` | `COUNT(*)` hanya butuh index. |
| A3 | `Bitmap Heap Scan` + GIN trigram | 0,417 ms | `shared hit=25` | 20 baris cocok. |
| A4 | `Bitmap Heap Scan` + BRIN | 2,391 ms | `shared hit=191` | `Heap Blocks: lossy=183`; recheck. |
| A5 | `Bitmap Heap Scan` + GIN JSONB | 0,803 ms | `shared hit=106` | 35 baris cocok. |
| B3 | `Index Scan` partial `idx_krs_batal_nrp` | 0,065 ms | `hit=1 read=2` | Hanya baris `BATAL`. |

#### Plan A2 setelah index

```text
 Aggregate  (actual time=0.091..0.091 rows=1.00 loops=1)
   Buffers: shared hit=5 read=2
   ->  Index Only Scan using idx_krs_idkelas on krs
         Index Cond: (id_kelas = 101)
         Heap Fetches: 13
 Execution Time: 0.112 ms
```

#### Plan A3 setelah trigram GIN

```text
 Bitmap Heap Scan on mahasiswa  (actual time=0.067..0.151 rows=20.00 loops=1)
   Recheck Cond: (nama ~~* '%moko%'::text)
   Heap Blocks: exact=20
   Buffers: shared hit=25
   ->  Bitmap Index Scan on idx_mhs_nama_trgm
         Index Cond: (nama ~~* '%moko%'::text)
 Execution Time: 0.417 ms
```

#### Plan A4 setelah BRIN

```text
 Aggregate  (actual time=2.355..2.356 rows=1.00 loops=1)
   Buffers: shared hit=191
   ->  Bitmap Heap Scan on presensi_raw
         Recheck Cond: ((ts >= (now() - '7 days'::interval)) AND (ts <= now()))
         Rows Removed by Index Recheck: 2529
         Filter: (id_kelas = 100)
         Rows Removed by Filter: 7830
         Heap Blocks: lossy=183
         ->  Bitmap Index Scan on idx_pr_brin_ts
 Execution Time: 2.391 ms
```

BRIN sangat kecil, tetapi karena setiap blok merangkum banyak baris, bitmap bisa **lossy**: PostgreSQL harus `Recheck` dan menyaring ulang. Itu wajar dan tetap jauh lebih cepat daripada membaca seluruh tabel.

#### Plan A5 setelah GIN JSONB

```text
 Aggregate  (actual time=0.789..0.789 rows=1.00 loops=1)
   Buffers: shared hit=106
   ->  Bitmap Heap Scan on presensi_raw
         Recheck Cond: (extra @> '{"ip": "10.0.1.10"}'::jsonb)
         Heap Blocks: exact=35
         ->  Bitmap Index Scan on idx_pr_extra_gin
 Execution Time: 0.803 ms
```

#### Plan B3 partial index

```text
 Index Scan using idx_krs_batal_nrp on krs
   Index Cond: (nrp = '23001'::text)
   Buffers: shared hit=1 read=2
 Execution Time: 0.065 ms
```

### Ukuran Index (Nyata)

```sql
SELECT pg_size_pretty(pg_relation_size('kampus.idx_krs_nrp')) AS idx_nrp,
       pg_size_pretty(pg_relation_size('kampus.idx_krs_nrp_inc')) AS idx_inc,
       pg_size_pretty(pg_relation_size('kampus.idx_krs_batal_nrp')) AS idx_batal,
       pg_size_pretty(pg_relation_size('kampus.idx_mhs_nama_trgm')) AS idx_trgm,
       pg_size_pretty(pg_relation_size('kampus.idx_pr_brin_ts')) AS idx_brin,
       pg_size_pretty(pg_relation_size('kampus.idx_pr_extra_gin')) AS idx_gin;
```

```text
 idx_nrp |  idx_inc | idx_batal | idx_trgm | idx_brin |  idx_gin
---------+----------+-----------+----------+----------+-----------
 2872 kB | 9920 kB  |   568 kB  | 1520 kB  |   24 kB  | 12 MB
```

Perbandingan BRIN vs B-Tree pada kolom `ts` yang sama:

```text
 brin  |  btree
-------+---------
 24 kB | 6600 kB
```

BRIN **275× lebih kecil**. Tetapi ia hanya secepat ini karena `ts` tersimpan terurut secara fisik. Jika baris ditambahkan acak, keunggulannya bisa hilang.

---

## 6. Latihan Strategi Index pada Kondisi `AND`, `OR`, dan `JOIN`

### Soal 1 — `WHERE` Tunggal

```sql
SELECT nrp, nama FROM kampus.mahasiswa WHERE id_prodi = 7;
```

- **Analisis:** Ada 10 prodi dengan distribusi merata (~10% = 5.000 baris untuk `id_prodi = 7`).
- **Strategi:** Buat index B-Tree `ON mahasiswa(id_prodi) INCLUDE (nrp, nama)`. Jika mengambil ~10% baris, planner biasanya memilih **`Bitmap Heap Scan`** (atau `Index Only Scan` jika visibility map bersih).
- **Catatan kritis:** Jika satu prodi ternyata mencakup 70% mahasiswa, `Seq Scan` justru bisa menang.

### Soal 2 — `WHERE` dengan Operator `AND`

```sql
SELECT id_kelas, kode_mk
FROM kampus.kelas_kuliah
WHERE tahun = 2025 AND semester = 2;
```

- **Strategi:** Composite index `ON kelas_kuliah(tahun, semester) INCLUDE (id_kelas, kode_mk)`.
- **Catatan:** `kelas_kuliah` hanya punya 3.000 baris (~500 baris cocok, ~16% tabel). Amati `EXPLAIN`: pada tabel kecil, `Seq Scan` sangat wajar.

### Soal 3 — `WHERE` dengan Operator `OR`

```sql
SELECT id_krs, id_kelas FROM kampus.krs
WHERE nrp = '2304321' OR id_kelas = 101;
```

**Mengapa Composite `(nrp, id_kelas)` tidak cukup?** Karena syarat `OR id_kelas = 101` tetap harus mencari `id_kelas = 101` tanpa tahu `nrp`-nya. Dua index terpisah lebih tepat:

```sql
CREATE INDEX idx_krs_nrp ON kampus.krs(nrp);
CREATE INDEX idx_krs_idkelas ON kampus.krs(id_kelas);
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM kampus.krs
WHERE nrp = '2304321' OR id_kelas = 101;
```

**Expected Output:**

```text
 Bitmap Heap Scan on krs  (actual time=0.107..0.187 rows=102.00 loops=1)
   Recheck Cond: ((nrp = '2304321'::text) OR (id_kelas = 101))
   Heap Blocks: exact=89
   Buffers: shared hit=92 read=5
   ->  BitmapOr
         ->  Bitmap Index Scan on idx_krs_nrp_inc
               Index Cond: (nrp = '2304321'::text)
         ->  Bitmap Index Scan on idx_krs_idkelas
               Index Cond: (id_kelas = 101)
 Execution Time: 0.213 ms
```

`BitmapOr` menggabungkan hasil dua index; `Bitmap Heap Scan` membaca halaman secara terurut, lalu `Recheck` memastikan kondisi `OR` benar. Nama index pertama bisa `idx_krs_nrp` atau `idx_krs_nrp_inc`—yang penting adalah **dua `Bitmap Index Scan` digabung `BitmapOr`**.

### Soal 4 — Gabungan `AND` dan `OR`

```sql
SELECT id_nilai, id_krs
FROM kampus.nilai
WHERE (status = true AND nilai_angka >= 80) OR status IS NULL;
```

**Analisis selektivitas nyata:**

```sql
SELECT COUNT(*) FROM kampus.nilai
WHERE (status = true AND nilai_angka >= 80) OR status IS NULL;
```

```text
 count
--------
 81767
```

Dari 237.515 baris, sekitar **34%** cocok. Pada proporsi ini, `Seq Scan` biasanya sudah optimal:

```text
 Seq Scan on nilai  (actual time=0.011..22.244 rows=81767.00 loops=1)
   Filter: ((status AND (nilai_angka >= '80'::numeric)) OR (status IS NULL))
   Rows Removed by Filter: 155748
   Buffers: shared hit=1513
 Execution Time: 23.986 ms
```

> **Koreksi penting:** Jangan menganggap `status IS NULL` selalu ~5%. Pada dataset ini, `status` tidak ada yang `NULL` (0 baris), sehingga query didominasi oleh `nilai_angka >= 80` (~34%). Partial index baru masuk akal jika ambangnya jauh lebih selektif, misalnya `nilai_angka >= 95`.

### Soal 5 — Gabungan `AND`/`OR` serta `JOIN`

```sql
SELECT k.id_krs, k.nrp, kk.tahun, kk.semester
FROM kampus.krs k
JOIN kampus.kelas_kuliah kk ON kk.id_kelas = k.id_kelas
WHERE k.nrp = '2304321'
  AND (kk.tahun = 2025 OR kk.semester = 2);
```

**Strategi:**

1. Filter sangat selektif ada di `k.nrp = '2304321'` (hanya ~7 baris dari 250 ribu) → index `ON krs(nrp)`.
2. Setelah `k` disaring, PostgreSQL melakukan **`Nested Loop`** ke `kelas_kuliah` memakai **`kelas_kuliah_pkey`**.
3. Kondisi `(kk.tahun = 2025 OR kk.semester = 2)` cukup dicek sebagai `Filter` pada ~7 baris—tidak perlu index rumit untuk `OR` ini.

**Expected Output:**

```text
 Nested Loop  (actual time=0.044..0.073 rows=6.00 loops=1)
   Buffers: shared hit=26
   ->  Index Only Scan using idx_krs_nrp_inc on krs k
         Index Cond: (nrp = '2304321'::text)
         Heap Fetches: 2
         Buffers: shared hit=5
   ->  Index Scan using kelas_kuliah_pkey on kelas_kuliah kk
         Index Cond: (id_kelas = k.id_kelas)
         Filter: ((tahun = 2025) OR (semester = 2))
         Buffers: shared hit=21
 Execution Time: 0.094 ms
```

---

## 7. Biaya Tersembunyi Index

Setiap index harus diperbarui saat `INSERT`, `UPDATE`, dan `DELETE`:

- Satu `INSERT` ke `krs` harus menulis ke tabel **dan** ke setiap index `krs`.
- Index yang besar (GIN 12 MB, covering 9,9 MB) memperbesar WAL, cache, dan waktu `VACUUM`.
- Terlalu banyak index membuat planner punya lebih banyak pilihan, tetapi belum tentu memilih yang terbaik.
- `VACUUM` menjaga Visibility Map agar `Index Only Scan` benar-benar efisien.

**Aturan praktis:**

- Buat index untuk query yang **sering** dan **selektif**.
- Ukur dengan `EXPLAIN (ANALYZE, BUFFERS)` sebelum dan sesudah.
- Hapus index yang tidak pernah dipakai (`pg_stat_user_indexes.idx_scan = 0`).
- Untuk tabel write-heavy, pertimbangkan partial/covering index yang lebih kecil.

---

## 8. Pertanyaan Cek Pemahaman

1. Mengapa index `(nrp, tanggal_krs, id_krs)` tidak bisa dipakai efisien untuk `WHERE tanggal_krs = '2026-02-01'` saja? Jelaskan aturan **leftmost prefix**.
2. Apa perbedaan `Index Scan` dan `Index Only Scan`? Mengapa `INCLUDE` bisa mengubah `Index Scan` menjadi `Index Only Scan`, dan apa harganya?
3. Pada Soal 3, mengapa PostgreSQL memakai `BitmapOr` dan bukan satu composite index `(nrp, id_kelas)`?
4. Mengapa BRIN bisa hanya **24 kB** sedangkan B-Tree pada kolom yang sama **6.600 kB**? Dalam kondisi data seperti apa BRIN menjadi tidak berguna?
5. Kapan `Seq Scan` pada 81.767 baris (Soal 4) lebih baik daripada memaksa index? Kaitkan jawabanmu dengan selektivitas dan biaya heap.
6. Mengapa function yang dipakai di Expression Index wajib `IMMUTABLE`? Apa risiko jika kamu melanggarnya?
