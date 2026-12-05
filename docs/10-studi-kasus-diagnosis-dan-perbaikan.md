# Bab 10 — 12 Studi Kasus Optimasi: Query Awal → Diagnosa → Perbaikan

Bab ini menerapkan semua konsep Bab 6–9 ke dalam **12 studi kasus nyata** pada skema `kampus` (`bdl_uas_lab`). Biasakan membaca alurnya: **Query Awal → Masalah/Gejala di Plan → Diagnosa Penyebab → Solusi (Rewrite/Index) → Verifikasi & Catatan Kritis**.

> **Saran Praktik:** Sebelum menjalankan bab ini, jalankan `psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql` agar kamu menyaksikan sendiri transisi dari kondisi baseline.

---

## Kasus 1 — Pencarian KRS Satu Mahasiswa (`nrp`) Lambat

- **Query Awal:**
  ```sql
  SELECT id_krs, nrp, tanggal_krs FROM kampus.krs WHERE nrp = '12345';
  ```
- **Diagnosa:** Tabel `krs` memiliki ~250.000 baris, sedangkan satu mahasiswa hanya punya ~4–6 baris (selektivitas sangat tinggi). Karena Foreign Key `krs.nrp` tidak otomatis dibuatkan index, PostgreSQL melakukan **`Seq Scan` / `Parallel Seq Scan`** dan membuang ~250.000 baris (`Rows Removed by Filter`).
- **Perbaikan:**
  ```sql
  CREATE INDEX IF NOT EXISTS idx_krs_nrp ON kampus.krs(nrp);
  ANALYZE kampus.krs;
  ```
- **Hasil yang Diharapkan:** Plan berubah menjadi **`Index Scan`** (atau `Index Only Scan` jika ditambah `INCLUDE (id_krs, tanggal_krs)`). `Buffers` turun dari ribuan blok menjadi hanya beberapa blok saja.

---

## Kasus 2 — Filter Tanggal Memakai Fungsi `EXTRACT`

- **Query Awal:**
  ```sql
  SELECT COUNT(*) FROM kampus.krs
  WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
    AND EXTRACT(MONTH FROM tanggal_krs) = 2;
  ```
- **Diagnosa:** Kondisi bersifat **Non-SARGable** karena kolom `tanggal_krs` dibungkus fungsi `EXTRACT(...)`. Meskipun ada index pada `tanggal_krs`, planner tetap melakukan `Seq Scan` + `Filter`.
- **Perbaikan (Rewrite SARGable + Index):**
  ```sql
  CREATE INDEX IF NOT EXISTS idx_krs_tanggal ON kampus.krs(tanggal_krs);
  ANALYZE kampus.krs;

  SELECT COUNT(*) FROM kampus.krs
  WHERE tanggal_krs >= DATE '2026-02-01'
    AND tanggal_krs <  DATE '2026-03-01';
  ```
- **Catatan Kritis:** Jika kolom bertipe `timestamptz`, sesuaikan batas tanggal dengan zona waktu bisnis yang diinginkan.

---

## Kasus 3 — `ORDER BY` Terbaru dengan `LIMIT 10` Masih Memunculkan `Sort`

- **Query Awal:**
  ```sql
  SELECT id_krs, tanggal_krs, id_kelas
  FROM kampus.krs
  WHERE nrp = '12345'
  ORDER BY tanggal_krs DESC, id_krs DESC
  LIMIT 10;
  ```
- **Diagnosa:** Jika hanya ada index `(nrp)`, PostgreSQL mengambil semua baris milik mahasiswa lalu menjalankan node **`Sort`** di memori (atau disk jika baris sangat banyak).
- **Perbaikan (Composite Index Sesuai `WHERE` + `ORDER BY`):**
  ```sql
  CREATE INDEX IF NOT EXISTS idx_krs_nrp_tgl_id
  ON kampus.krs (nrp, tanggal_krs DESC, id_krs DESC);
  ANALYZE kampus.krs;
  ```
- **Catatan Kritis:** Pada dataset uji satu mahasiswa hanya punya ~6 KRS sehingga waktu Sort sangat kecil, namun pada tabel log transaksi di mana 1 user bisa punya 100.000 baris, menghilangkan node `Sort` ini berdampak besar!

---

## Kasus 4 — Pencarian Nama Case-Insensitive `lower(nama)`

- **Query Awal:**
  ```sql
  SELECT nrp, nama FROM kampus.mahasiswa WHERE lower(nama) = 'mahasiswa 12345';
  ```
- **Diagnosa:** Indeks B-Tree biasa pada `(nama)` tidak cocok dengan ekspresi `lower(nama)`.
- **Perbaikan (Expression Index):**
  ```sql
  CREATE INDEX IF NOT EXISTS idx_mhs_lower_nama ON kampus.mahasiswa (lower(nama));
  ANALYZE kampus.mahasiswa;
  ```
- **Catatan Kritis:** Expression index `lower(nama)` cocok untuk operator `=` dan prefix `LIKE 'budi%'` (dengan `text_pattern_ops`), **tetapi TIDAK menyelesaikan `ILIKE '%moko%'`** (wildcard di depan). Untuk wildcard di depan, pakai **GIN Trigram** (`USING gin (nama gin_trgm_ops)`).

---

## Kasus 5 — `JOIN ... DISTINCT` Hanya untuk Mengecek Keberadaan

- **Query Awal:**
  ```sql
  SELECT DISTINCT m.nrp, m.nama
  FROM kampus.mahasiswa m
  JOIN kampus.krs k ON k.nrp = m.nrp
  WHERE k.status = 'AKTIF';
  ```
- **Diagnosa:** Melakukan `JOIN` menghasilkan ~225.000 pasangan baris sementara sebelum dideduplikasi oleh `HashAggregate` / `Unique`.
- **Perbaikan (Rewrite ke `EXISTS` / Semi Join):**
  ```sql
  SELECT m.nrp, m.nama
  FROM kampus.mahasiswa m
  WHERE EXISTS (
      SELECT 1 FROM kampus.krs k
      WHERE k.nrp = m.nrp AND k.status = 'AKTIF'
  );
  ```
- **Catatan Kritis:** Kedua query **hanya setara** karena `SELECT` hanya mengambil kolom dari `mahasiswa`, `nrp` unik (Primary Key), dan tujuan bisnis hanya mengecek *"punya minimal 1 KRS aktif"*.

---

## Kasus 6 — Jebakan Partial Index pada Data Mayoritas (`status = 'AKTIF'`)

- **Query Awal:**
  ```sql
  SELECT id_krs, tanggal_krs FROM kampus.krs
  WHERE nrp = '12345' AND status = 'AKTIF';
  ```
- **Pertanyaan Diagnosis:** Apakah membuat `CREATE INDEX ... ON krs(nrp) WHERE status = 'AKTIF'` menguntungkan?
- **Analisis:** Pada dataset kita, **~90% baris berstatus `AKTIF`** dan hanya ~10% `BATAL`. Partial index untuk `AKTIF` ukurannya hampir sama besar dengan index penuh `(nrp)`, sehingga penghematannya nyaris nol! Sebaliknya, jika aplikasi sering mencari baris yang **`BATAL`** (hanya 10%), partial index `WHERE status = 'BATAL'` barulah sangat menghemat ruang dan biaya tulis!
- **Pelajaran UAS:** Jangan hafal *"partial index selalu bagus"*; selalu cek **berapa persen proporsi datanya**!

---

## Kasus 7 — Mengagregasi KRS Sebelum `JOIN`

- **Query Awal:**
  ```sql
  SELECT p.nama_prodi, COUNT(*) AS total_krs_aktif
  FROM kampus.krs k
  JOIN kampus.mahasiswa m ON m.nrp = k.nrp
  JOIN kampus.prodi p     ON p.id_prodi = m.id_prodi
  WHERE k.status = 'AKTIF'
  GROUP BY p.nama_prodi;
  ```
- **Kandidat Perbaikan (Pre-agregasi di CTE sebelum JOIN):**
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
- **Analisis:** Jika 1 mahasiswa punya 100 baris di tabel fakta, menyusutkan 5 juta baris menjadi 50 ribu baris *sebelum* `JOIN` bisa memotong biaya `Hash Join` secara drastis. Namun jika 1 mahasiswa hanya punya 5 baris (seperti di lab kita), `HashAggregate` awal bisa jadi sebanding atau sedikit berbeda—selalu buktikan dengan `EXPLAIN (ANALYZE, BUFFERS)`! *(Dan hindari teknik ini pada `LEFT JOIN` dengan `COUNT(*)` karena semantiknya bisa berubah!)*

---

## Kasus 8 — Pagination Halaman ke-10.001 (`OFFSET 200000`)

- **Query Awal:**
  ```sql
  SELECT id_krs, nrp, id_kelas FROM kampus.krs ORDER BY id_krs LIMIT 20 OFFSET 200000;
  ```
- **Diagnosa:** Meskipun `id_krs` Primary Key, `OFFSET 200000` memaksa executor membaca dan membuang 200.000 baris sebelum mengirim 20 baris.
- **Perbaikan (Keyset Pagination):**
  ```sql
  -- Menggunakan id_krs terakhir dari halaman sebelumnya
  SELECT id_krs, nrp, id_kelas FROM kampus.krs
  WHERE id_krs > 200000
  ORDER BY id_krs
  LIMIT 20;
  ```
- **Hasil:** Dari scan 200.020 entri menjadi hanya membaca **20 entri** langsung via `Index Cond: (id_krs > 200000)`.

---

## Kasus 9 — `HAVING` vs `WHERE` (Kebenaran Semantik Sebelum Kinerja)

- **Query Awal (Bermasalah Semantik & Kinerja):**
  Operator ingin jumlah KRS per kelas untuk bulan Februari 2026 dengan minimal 100 peserta, tapi lupa memfilter tanggal sebelum `GROUP BY` (atau memfilter `tanggal_krs` di `HAVING` setelah mengelompokkan berdasarkan tanggal!):
  ```sql
  SELECT id_kelas, COUNT(*)
  FROM kampus.krs
  GROUP BY id_kelas, tanggal_krs
  HAVING tanggal_krs >= DATE '2026-02-01' AND tanggal_krs < DATE '2026-03-01'
     AND COUNT(*) >= 100;
  ```
- **Diagnosa:** Memfilter kolom non-agregat di `HAVING` memaksa database mengelompokkan **seluruh 250.000 baris** dari semua tahun lebih dulu baru membuangnya! Bahkan pada versi di atas, menambah `tanggal_krs` ke `GROUP BY` membuat makna laporan per kelas rusak (terpecah per hari).
- **Perbaikan:** Pindahkan penyaringan baris mentah ke **`WHERE`** sebelum `GROUP BY`, biarkan `HAVING` hanya untuk kondisi hasil agregasi (`COUNT(*) >= 100`):
  ```sql
  SELECT id_kelas, COUNT(*)
  FROM kampus.krs
  WHERE tanggal_krs >= DATE '2026-02-01'
    AND tanggal_krs <  DATE '2026-03-01'
  GROUP BY id_kelas
  HAVING COUNT(*) >= 100;
  ```

---

## Kasus 10 — CTE untuk Keterbacaan vs Kecepatan

- **Pertanyaan:** Apakah mengubah `WHERE` biasa menjadi `WITH krs_feb AS (...) SELECT ... FROM krs_feb JOIN mahasiswa ...` membuat query lebih lambat?
- **Jawaban:** Di PostgreSQL 12+, umumnya **tidak**! Planner dapat melakukan *inlining* CTE sehingga menghasilkan *physical plan*, `Buffers`, dan `Execution Time` yang identik. Jika kamu ingin menguji perbedaannya pada dataset besar, coba bandingkan `WITH krs_feb AS MATERIALIZED (...)` vs `NOT MATERIALIZED (...)`.

---

## Kasus 11 — Kondisi `OR` Lintas Kolom & Kombinasi `AND`/`OR` (Dari Modul Index)

- **Query Awal:**
  ```sql
  SELECT id_krs, id_kelas FROM kampus.krs
  WHERE nrp = '2304321' OR id_kelas = 101;
  ```
- **Diagnosa:** Jika kamu hanya membuat **1 composite index** `(nrp, id_kelas)`, query dengan `OR` **tetap tidak bisa memakai index tersebut untuk kondisi `id_kelas = 101`** sehingga jatuh ke `Seq Scan`!
- **Perbaikan:** Sediakan **2 index terpisah** pada masing-masing kolom:
  ```sql
  CREATE INDEX IF NOT EXISTS idx_krs_nrp     ON kampus.krs(nrp);
  CREATE INDEX IF NOT EXISTS idx_krs_idkelas ON kampus.krs(id_kelas);
  ```
  PostgreSQL akan menjalankan **`BitmapOr`** (menggabungkan 2 `Bitmap Index Scan`), lalu 1 `Bitmap Heap Scan`. *(Alternatif lain bila kedua sisi kompleks: `UNION` dari dua query terpisah yang masing-masing memakai index-nya.)*

---

## Kasus 12 — Query Berulang (N+1) di Dalam PL/pgSQL

- **Pola Awal (Buruk):** Memanggil fungsi `hitung_ipk(m.nrp)` di dalam `SELECT m.nrp, m.nama, hitung_ipk(m.nrp) FROM mahasiswa m;` untuk 50.000 mahasiswa.
- **Diagnosa:** Meskipun `EXPLAIN` utama hanya menampilkan `Seq Scan on mahasiswa`, di balik layar fungsi `hitung_ipk` melakukan **50.000 kali query `JOIN` berulang** ke `krs`, `nilai`, `kelas_kuliah`, dan `mata_kuliah`.
- **Perbaikan:** Tulis ulang menjadi **1 query set-based** menggunakan `LEFT JOIN` + `GROUP BY m.nrp, m.nama` (seperti di Bab 4 bagian 4).
