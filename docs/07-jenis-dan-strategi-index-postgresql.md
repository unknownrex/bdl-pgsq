# Bab 7 — Jenis & Strategi Index PostgreSQL (B-Tree, Hash, GIN, GiST, BRIN & Desain Lanjut)

Bayangkan kamu mencari satu kata di dalam buku tebal 1.000 halaman. Tanpa daftar indeks di belakang buku, kamu harus membuka halaman 1 sampai 1.000 satu per satu (*Sequential Scan*). Dengan daftar indeks, kamu langsung melompat ke halaman yang tepat.

Namun ingat: **indeks membuat buku lebih tebal dan setiap kali ada revisi isi buku, daftar indeks di belakang harus ikut diperbarui!** Prinsip yang sama persis berlaku di database.

---

## 1. Lima Jenis Index Utama di PostgreSQL

Banyak materi umum (seperti presentasi konsep DBMS) membahas B-Tree, Hash, Bitmap, dan Full-Text secara umum. Di **PostgreSQL**, ekosistem tipe index-nya jauh lebih spesifik dan kaya:

| Tipe Index | Struktur & Cara Kerja | Cocok Untuk Operator / Tipe Data | Catatan Penting PostgreSQL |
| :--- | :--- | :--- | :--- |
| **`B-Tree`** *(Default)* | Pohon seimbang (*balanced tree*) yang menyimpan kunci **secara terurut**. Kompleksitas pencarian $O(\log n)$. | `=`, `<`, `<=`, `>`, `>=`, `BETWEEN`, `IN`, `IS NULL`, `ORDER BY`, `LIKE 'abc%'` *(dengan `text_pattern_ops`)* | Pilihan utama untuk Primary Key, Foreign Key, filter rentang, dan pengurutan. |
| **`Hash`** | Mengubah nilai kunci lewat fungsi hash menjadi lokasi bucket. | **Hanya** `=` (exact match). | Tidak mendukung `<`, `>`, `BETWEEN`, maupun `ORDER BY`. Sejak PG 10 sudah crash-safe (WAL-logged), tapi B-Tree hampir selalu sudah cukup cepat. |
| **`GIN`** *(Generalized Inverted Index)* | Memetakan setiap elemen/token ke daftar baris yang memilikinya (seperti indeks kata di mesin pencari). | `jsonb` (`@>`, `?`), `array` (`@>`), Full-Text `tsvector` (`@@`), dan **Trigram `pg_trgm`** (`ILIKE '%kata%'`). | Sangat cepat untuk baca konten majemuk/substring, tetapi lebih mahal saat `INSERT`/`UPDATE`. |
| **`GiST`** *(Generalized Search Tree)* | Pohon pencarian seimbang yang fleksibel untuk tipe data berdimensi/rentang. | Data spasial (`point`, `PostGIS`), tipe `range` (`&&`, `@>`), pencarian terdekat (KNN `<->`). | Ideal untuk koordinat `lokasi` pada `presensi_raw`. |
| **`BRIN`** *(Block Range Index)* | Hanya menyimpan nilai **minimum & maksimum** untuk setiap kelompok blok fisik berurutan (default 128 halaman, atau bisa diatur misal `pages_per_range = 64`). | Tabel **sangat besar** (jutaan baris) yang datanya **tersimpan terurut secara fisik** (misal kolom timestamp log `ts` pada tabel *append-only*). | **Ukurannya ratusan/ribuan kali lebih kecil** dari B-Tree! Tapi tidak berguna jika data diacak/sering di-update acak. |

> **Catatan Tentang "Bitmap Index" (PPTX vs PostgreSQL):**
> Pada Oracle atau slide teori data warehouse, ada tipe index fisik bernama *Bitmap Index* untuk kolom kardinalitas rendah (misal jenis kelamin). **PostgreSQL tidak memiliki tipe index fisik `USING bitmap`**. Sebagai gantinya, PostgreSQL dapat membangun *bitmap sementara di memori* secara dinamis dari B-Tree/GIN saat runtime menggunakan operator **`Bitmap Index Scan` + `Bitmap Heap Scan`** (termasuk menggabungkan beberapa index dengan `BitmapAnd` / `BitmapOr` pada kondisi `AND` / `OR`!).

---

## 2. Empat Pola Desain Index Lanjut

### A. Composite Index (Multi-Kolom) & Aturan Urutan Kolom

Satu index bisa berisi lebih dari satu kolom, misalnya `ON krs (nrp, tanggal_krs DESC, id_krs DESC)`.
**Urutan kolom di Composite Index SANGAT menentukan!** Gunakan aturan **ESR (*Equality → Sort → Range*)** atau minimal **Equality di depan, Range/Order By di belakang**:

- Jika index dibuat pada **`(A, B)`**:
  - Query `WHERE A = 1 AND B = 2` → **Bisa pakai index penuh**.
  - Query `WHERE A = 1` → **Bisa pakai index** (*Leftmost Prefix*).
  - Query `WHERE A = 1 AND B > 10` → **Bisa pakai index** untuk kedua kondisi!
  - Query `WHERE A > 10 AND B = 1` → Kolom pertama sudah *range*, sehingga `B = 1` tidak bisa menyempitkan pohon dengan efisien!
  - Query `WHERE B = 2` (tanpa `A`) → **Umumnya mengabaikan index `(A, B)`** (kecuali kasus khusus skip scan yang sangat jarang).

### B. Covering Index (`INCLUDE`)

Jika query hanya mengambil 2–3 kolom kecil:

```sql
SELECT id_krs, tanggal_krs FROM krs WHERE nrp = '23001';
```

Dengan index biasa `(nrp)`, PostgreSQL tetap harus melompat ke tabel utama (*heap*) untuk mengambil `id_krs` dan `tanggal_krs`. Dengan **`INCLUDE`**:

```sql
CREATE INDEX IF NOT EXISTS idx_krs_nrp_inc ON kampus.krs(nrp) INCLUDE (id_krs, tanggal_krs);
```

Kolom di dalam `INCLUDE` disimpan sebagai *payload* di daun B-Tree sehingga query berpeluang mendapat **`Index Only Scan`**! Jangan memasukkan kolom `text` panjang ke `INCLUDE` karena akan membengkakkan ukuran index.

### C. Partial Index (`WHERE ...`)

Jika aplikasi paling sering mencari sebagian kecil data—misalnya hanya `status = 'BATAL'` (~10% dari tabel `krs`)—buatlah index khusus baris tersebut:

```sql
CREATE INDEX IF NOT EXISTS idx_krs_batal_nrp ON kampus.krs(nrp) WHERE status = 'BATAL';
```

Keuntungannya: ukuran index 10x lebih kecil, muat di RAM, dan operasi `INSERT` untuk KRS `AKTIF` **tidak perlu mengupdate index ini sama sekali**!
*Syarat mutlak:* Query harus menyertakan predikat yang jelas memenuhi kondisi partial index (misal `WHERE nrp = '23001' AND status = 'BATAL'`).

> **Jebakan Selektivitas:** Pada dataset kita, `status = 'AKTIF'` mencakup **90% data**. Membuat partial index `WHERE status = 'AKTIF'` hampir tidak mengecilkan ukuran index dibanding index penuh! Sebaliknya, partial index `WHERE status = 'BATAL'` (10%) jauh lebih masuk akal.

### D. Expression Index (Index Atas Fungsi/Ekspresi)

Jika aplikasi sering mencari `WHERE lower(nama) = 'budi santoso'`, index biasa pada `(nama)` **tidak akan terpakai** karena isi index menyimpan huruf kapital asli. Solusinya buat index atas ekspresi yang **sama persis**:

```sql
CREATE INDEX IF NOT EXISTS idx_mhs_lower_nama ON kampus.mahasiswa (lower(nama));
```

*(Ingat Bab 4: fungsi di dalam Expression Index wajib bersifat **`IMMUTABLE`**!)*

---

## 3. Trade-Off Index (Kapan Index Merugikan?)

Setiap index punya harga yang harus dibayar:
1. **Memperlambat Write (`INSERT`, `UPDATE`, `DELETE`)**: Setiap baris baru harus dimasukkan ke tabel + ke **semua** index terkait. (Kecuali *HOT Update* di PostgreSQL jika kolom yang di-update tidak diindeks).
2. **Menambah Ukuran Disk & RAM**: Index besar memenuhi *shared buffers*.
3. **Beban `VACUUM` & Maintenance**: Terlalu banyak index mubazir memperlambat `AUTOVACUUM`.

---

## 4. Hands-On Lengkap: Baseline vs Optimasi (`A1–A5` → `B1–B6`)

Jalankan `psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql` terlebih dahulu agar mulai dari baseline bersih!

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

Catat **Execution Time**, **Plan** (semuanya masih `Seq Scan`!), dan **Buffers (`shared hit/read`)**.

### Langkah 2: Terapkan Index Tepat Sasaran (`B1–B6`) & Ukur Ulang

```sql
-- B1: B-Tree dasar untuk FK & filter umum
CREATE INDEX IF NOT EXISTS idx_krs_nrp     ON kampus.krs(nrp);
CREATE INDEX IF NOT EXISTS idx_krs_idkelas ON kampus.krs(id_kelas);
CREATE INDEX IF NOT EXISTS idx_nilai_idkrs ON kampus.nilai(id_krs);
CREATE INDEX IF NOT EXISTS idx_kelas_mk_thsms ON kampus.kelas_kuliah(kode_mk, tahun, semester);
ANALYZE kampus.krs; ANALYZE kampus.nilai; ANALYZE kampus.kelas_kuliah;

-- Uji ulang A1 & A2! (Perhatikan perubahan Seq Scan -> Index Scan / Bitmap Heap Scan)
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM krs WHERE nrp = '23001';

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs WHERE id_kelas = 101;

-- B2: Covering Index untuk A1 (Index Only Scan)
CREATE INDEX IF NOT EXISTS idx_krs_nrp_inc ON kampus.krs(nrp) INCLUDE (id_kelas, id_krs);
VACUUM ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM krs WHERE nrp = '23001';

-- B3: Partial Index untuk data minoritas (status = 'BATAL' ~10%)
CREATE INDEX IF NOT EXISTS idx_krs_batal_nrp ON kampus.krs(nrp) WHERE status = 'BATAL';
ANALYZE kampus.krs;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, id_kelas FROM krs WHERE nrp = '23001' AND status = 'BATAL';

-- B4: Trigram GIN untuk A3 (ILIKE '%moko%' dengan wildcard di depan!)
CREATE INDEX IF NOT EXISTS idx_mhs_nama_trgm
ON kampus.mahasiswa USING gin (nama gin_trgm_ops);
ANALYZE kampus.mahasiswa;

EXPLAIN (ANALYZE, BUFFERS)
SELECT nrp, nama FROM mahasiswa WHERE nama ILIKE '%moko%';
-- Amati: B-Tree biasa tidak bisa menangani '%moko%', tapi GIN Trigram langsung Bitmap Index Scan!

-- B5: BRIN untuk A4 (tabel time-series terurut ts)
CREATE INDEX IF NOT EXISTS idx_pr_brin_ts
ON kampus.presensi_raw USING brin (ts) WITH (pages_per_range = 64);
ANALYZE kampus.presensi_raw;

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM presensi_raw
WHERE ts BETWEEN now() - interval '7 days' AND now();

-- Cek ukuran BRIN vs B-Tree (luar biasa hemat!)
SELECT pg_size_pretty(pg_relation_size('kampus.idx_pr_brin_ts')) AS ukuran_brin;

-- B6: GIN untuk JSONB pada A5
CREATE INDEX IF NOT EXISTS idx_pr_extra_gin
ON kampus.presensi_raw USING gin (extra);
ANALYZE kampus.presensi_raw;

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM presensi_raw
WHERE extra @> '{"ip":"10.0.1.10"}';
```

---

## 5. Latihan Strategi Index pada Kondisi `AND`, `OR`, dan `JOIN`

Ini adalah topik klasik dari modul indexing (`praktikum_pgsql_index_3.pdf` & `index.pptx`). Mari kita analisis 5 pola soal:

### Soal 1 — `WHERE` Tunggal
```sql
SELECT nrp, nama FROM kampus.mahasiswa WHERE id_prodi = 7;
```
- **Analisis:** Ada 10 prodi dengan distribusi merata (~10% = 5.000 baris untuk `id_prodi = 7`).
- **Strategi:** Buat index B-Tree `ON mahasiswa(id_prodi) INCLUDE (nrp, nama)`. Jika mengambil ~10% baris, planner biasanya memilih **`Bitmap Heap Scan`** (atau `Index Only Scan` jika visibility map bersih). *Catatan kritis:* jika 1 prodi ternyata mencakup 70% mahasiswa, `Seq Scan` justru bisa menang!

### Soal 2 — `WHERE` dengan Operator `AND`
```sql
SELECT id_kelas, kode_mk FROM kampus.kelas_kuliah WHERE tahun = 2025 AND semester = 2;
```
- **Strategi:** Composite index `ON kelas_kuliah(tahun, semester) INCLUDE (id_kelas, kode_mk)`.
- **Catatan:** Karena `kelas_kuliah` hanya punya 3.000 baris (~500 baris cocok, ~16% tabel), amati `EXPLAIN` apakah planner memilih `Bitmap Heap Scan` atau `Seq Scan` (pada tabel kecil, `Seq Scan` sangat wajar).

### Soal 3 — `WHERE` dengan Operator `OR`
```sql
SELECT id_krs, id_kelas FROM kampus.krs WHERE nrp = '2304321' OR id_kelas = 101;
```
- **Mengapa Composite `(nrp, id_kelas)` TIDAK cukup?** Karena syarat `OR id_kelas = 101` tetap harus mencari `id_kelas = 101` tanpa tahu `nrp`-nya!
- **Strategi:** Dua index terpisah: `ON krs(nrp)` dan `ON krs(id_kelas)`. PostgreSQL akan memakai **`BitmapOr`** (menggabungkan hasil bitmap `idx_krs_nrp` dan `idx_krs_idkelas`), lalu `Bitmap Heap Scan`.

### Soal 4 — Gabungan `AND` dan `OR`
```sql
SELECT id_nilai, id_krs
FROM kampus.nilai
WHERE (status = true AND nilai_angka >= 80) OR status IS NULL;
```
- **Analisis:** Hati-hati! Berapa persen baris yang `nilai_angka >= 80`? Sekitar ~34% tabel (terlalu besar untuk Index Scan biasa!). Ditambah `status IS NULL` (~5% tabel).
- **Strategi cerdas:** Jika query ini memang sering mencari mahasiswa nilai tinggi **atau** belum dinilai, evaluasi selektivitasnya dengan `EXPLAIN (ANALYZE, BUFFERS)`. Jika `nilai_angka >= 95` (sangat selektif) baru efektif memakai **Partial Index** `ON nilai(id_krs) WHERE (status = true AND nilai_angka >= 95) OR status IS NULL;`! Jika proporsi hasil >30%, `Seq Scan` sering kali sudah optimal!

### Soal 5 — Gabungan `AND`/`OR` serta `JOIN`
```sql
SELECT k.id_krs, k.nrp, kk.tahun, kk.semester
FROM kampus.krs k
JOIN kampus.kelas_kuliah kk ON kk.id_kelas = k.id_kelas
WHERE k.nrp = '2304321'
  AND (kk.tahun = 2025 OR kk.semester = 2);
```
- **Strategi:**
  1. Filter sangat selektif ada di `k.nrp = '2304321'` (hanya ~2–5 baris dari 250 ribu!) → Wajib index **`ON krs(nrp)`** (atau `(nrp, id_kelas)`).
  2. Setelah `k` disaring jadi 2 baris, PostgreSQL akan melakukan **`Nested Loop`** ke `kelas_kuliah` menggunakan **`kelas_kuliah_pkey` (`id_kelas`)** yang sudah ada Primary Key!
  3. Kondisi `(kk.tahun = 2025 OR kk.semester = 2)` tinggal dicek sebagai filter pada 2 baris `kelas_kuliah` yang ditemukan—**tidak perlu** membuat index rumit di `kelas_kuliah` untuk `OR` ini!
  - *Pelajaran UAS:* Selalu cek **sisi mana yang menyaring paling kecil lebih dulu** (`k.nrp = '2304321'`), baru lihat bagaimana JOIN ke tabel pasangannya bekerja!
