# Bab 11 — Panduan & Bank Soal Persiapan UAS (Mode Tulis Tangan)

Saat UAS tulis tangan, kamu tidak punya laptop atau `psql` untuk menjalankan `EXPLAIN (ANALYZE, BUFFERS)`. Sebagai gantinya, dosen akan memberikan **sebuah query SQL** (sering disertai struktur tabel, perkiraan jumlah baris, dan daftar index yang tersedia), lalu bertanya:

> *"Identifikasi apakah query tersebut sudah teroptimasi atau belum! Jika sudah, jelaskan alasannya. Jika belum, jelaskan masalahnya dan bagaimana cara mengoptimasinya!"*

Bab ini melatih **"mata optimizer"** di kepalamu agar bisa menjawab soal seperti itu secara sistematis, tajam, dan meyakinkan di atas kertas ujian.

---

## 1. Kerangka 6 Langkah Menilai Query Tanpa Komputer

Setiap melihat soal query di kertas ujian, periksa berurutan dari langkah 1 sampai 6:

1. **Cek Skala Tabel & Selektivitas Data**
   - Berapa baris isi tabelnya? (Tabel kecil ratusan baris seperti `prodi`/`mata_kuliah` → `Seq Scan` sudah optimal!).
   - Berapa persen data yang lolos kondisi `WHERE`? (Jika `status = 'AKTIF'` mencakup 90% baris → B-Tree biasa tidak berguna, `Seq Scan` wajar; jangan asal menyarankan index!).
2. **Cek SARGability pada `WHERE` dan `JOIN ON`**
   - Apakah ada kolom tabel yang **dibungkus fungsi** (`EXTRACT(...)`, `lower(...)`, `COALESCE(...)`) atau **operasi aritmetika** (`sks * 2 > 4`)?
   - Apakah ada **`LIKE '%kata%'`** (wildcard di depan)?
3. **Cek Kesesuaian Index yang Tersedia**
   - Apakah kolom Foreign Key di `JOIN` / `WHERE` sudah punya index? (Ingat: di PostgreSQL, **PK otomatis berindeks, FK TIDAK!**).
   - Jika memakai **Composite Index `(A, B)`**: apakah urutan kolomnya sudah tepat (**Equality → Sort → Range**, dan apakah kondisi query memakai kolom paling kiri)?
   - Jika memakai **`OR`** lintas kolom: apakah masing-masing kolom punya index terpisah (untuk `BitmapOr`)?
   - Apakah query butuh **`Covering Index (INCLUDE)`** untuk `Index Only Scan` atau **`Partial Index`** untuk minoritas data?
4. **Cek Kolom Output, Duplikasi & Pengurutan (`SELECT`, `DISTINCT`, `ORDER BY`, `LIMIT/OFFSET`)**
   - Apakah memakai `SELECT *` padahal hanya butuh 2 kolom?
   - Apakah memakai `JOIN ... DISTINCT` hanya untuk cek keberadaan (bisa diganti `EXISTS`)?
   - Apakah `ORDER BY ... LIMIT` memicu `Sort` besar karena tidak sejalan dengan index?
   - Apakah memakai `OFFSET` besar (bisa diganti *Keyset Pagination*)?
5. **Cek Struktur Agregasi, Subquery & `HAVING`**
   - Apakah ada syarat non-agregat yang ditaruh di `HAVING` padahal seharusnya di `WHERE`?
   - Apakah `GROUP BY` dilakukan sesudah `JOIN` tabel besar padahal bisa diagregasi lebih dulu (atau sebaliknya)?
6. **Cek Unsur PL/pgSQL (Jika Ada Fungsi/Loop)**
   - Apakah ada pemanggilan fungsi PL/pgSQL di `SELECT`/`WHERE` yang melakukan query di dalamnya (**N+1 Query**)?
   - Apakah fungsi murni lupa diberi **`IMMUTABLE`** (atau fungsi baca tabel dibiarkan `VOLATILE`)?
   - Apakah di procedure/trigger ada loop baris-demi-baris padahal bisa **Set-Based SQL**?

---

## 2. Template Menulis Jawaban UAS yang Rapi & Berbobot

Gunakan struktur 4 poin berikut agar dosen langsung melihat bahwa kamu paham konsepnya:

### Jika Query BELUM Teroptimasi:
1. **Status:** *Belum teroptimasi.*
2. **Analisis Masalah (Bottleneck):** Sebutkan secara spesifik apa yang terjadi di PostgreSQL (misal: *"Kondisi `EXTRACT(YEAR FROM tanggal_krs) = 2026` bersifat non-SARGable sehingga index B-Tree pada `tanggal_krs` tidak dapat dipakai dan planner terpaksa melakukan `Seq Scan` pada 250.000 baris"*).
3. **Solusi Optimasi (SQL Rewrite dan/atau Index):** Tuliskan SQL perbaikan dan/atau `CREATE INDEX ...` lengkap.
4. **Alasan & Trade-off:** Jelaskan mengapa solusi berhasil (misal: *"`Seq Scan` berubah menjadi `Index Scan` / `Index Only Scan`, jumlah blok yang dibaca turun drastis"*), serta catat biaya sampingnya (misal: *"penambahan index menambah ukuran disk dan sedikit memperlambat `INSERT/UPDATE`"*).

### Jika Query SUDAH Teroptimasi (Jebakan Ujian!):
1. **Status:** *Sudah teroptimasi (dalam konteks data saat ini).*
2. **Alasan Teknis:** Jelaskan *access path* yang dipilih dan mengapa tidak perlu diubah (misal: *"Kondisi `WHERE nrp = '23001'` sudah SARGable, kolom `nrp` merupakan `PRIMARY KEY` pada tabel `mahasiswa` yang otomatis memiliki B-Tree unique index, dan `SELECT` hanya mengambil kolom yang dibutuhkan—tidak perlu menambah index baru karena justru membebani operasi tulis"*).

---

## 3. Daftar 15 Red Flag Query (Langsung Terlihat di Kertas)

| No | Pola Red Flag di SQL | Masalah Utama | Arah Perbaikan |
| :---: | :--- | :--- | :--- |
| 1 | `WHERE EXTRACT(YEAR FROM tgl) = 2026` | Non-SARGable (fungsi di kolom) | `WHERE tgl >= '2026-01-01' AND tgl < '2027-01-01'` |
| 2 | `WHERE lower(nama) = 'budi'` *(hanya ada B-Tree `nama`)* | B-Tree biasa terabaikan | Buat Expression Index `ON tbl(lower(nama))` |
| 3 | `WHERE nama ILIKE '%moko%'` | Wildcard di depan gagal pakai B-Tree | Gunakan `GIN` Trigram (`pg_trgm` / `gin_trgm_ops`) |
| 4 | `WHERE sks * 2 >= 6` | Aritmetika di sisi kolom | `WHERE sks >= 3` |
| 5 | `WHERE COALESCE(status, 'X') = 'X'` | Fungsi membungkus kolom | `WHERE status = 'X' OR status IS NULL` |
| 6 | `WHERE kol_fk = ...` *(tanpa index FK)* | FK tidak otomatis berindeks di PG | `CREATE INDEX ON anak(kol_fk)` |
| 7 | `WHERE A = 1 AND B > 5` *(index-nya `(B, A)`)* | Urutan kolom composite terbalik | Ubah urutan index menjadi `(A, B)` |
| 8 | `WHERE A = 1 OR B = 2` *(index-nya `(A, B)`)* | `OR` gagal memakai index gabungan | Buat 2 index terpisah `(A)` dan `(B)` → `BitmapOr` |
| 9 | `SELECT * FROM ...` *(hanya perlu 2 kolom)* | Halangi `Index Only Scan`, boros I/O | Tulis kolom eksplisit + `INCLUDE` bila perlu |
| 10 | `SELECT DISTINCT a.* FROM a JOIN b ...` | Duplikasi baris sebelum `Unique/Sort` | Ganti ke `WHERE EXISTS (SELECT 1 FROM b ...)` |
| 11 | `ORDER BY id LIMIT 20 OFFSET 200000` | Baca & buang 200.000 baris | Keyset Pagination: `WHERE id > last_id LIMIT 20` |
| 12 | `GROUP BY a, b HAVING b = 'X'` | Filter non-agregat setelah grouping | Pindahkan `b = 'X'` ke `WHERE` |
| 13 | `WHERE status = 'AKTIF'` *(90% isi tabel)* | Selektivitas sangat rendah | Jangan paksa B-Tree/Partial Index; `Seq Scan` wajar |
| 14 | `SELECT m.nrp, fn_hitung_ipk(m.nrp) FROM mhs` | Pola **N+1 Query** di PL/pgSQL | Ubah ke 1 query Set-Based (`LEFT JOIN` + `GROUP BY`) |
| 15 | `CREATE FUNCTION f(x)...` tanpa `IMMUTABLE` | Default `VOLATILE` hambat optimizer/index | Tambahkan `IMMUTABLE` (murni) atau `STABLE` (read-only) |

---

## 4. Bank Soal Latihan UAS (20 Soal + Pembahasan Lengkap)

**Asumsi Skema Referensi Soal (kecuali disebutkan lain pada soal):**
- `prodi(id_prodi PK, kode_prodi UNIQUE, nama_prodi, jenjang)` — **10 baris**
- `mahasiswa(nrp PK, nama, id_prodi FK, angkatan, status, ipk)` — **50.000 baris**
- `mata_kuliah(kode_mk PK, nama_mk, sks)` — **200 baris**
- `kelas_kuliah(id_kelas PK, kode_mk FK, tahun, semester, id_dosen)` — **3.000 baris**
- `krs(id_krs PK, nrp FK, id_kelas FK, tanggal_krs, status)` — **250.000 baris** (`status`: 90% `'AKTIF'`, 10% `'BATAL'`)
- `nilai(id_nilai PK, id_krs FK, nilai_angka, status)` — **240.000 baris**
- `presensi_raw(id PK, ts, nrp, id_kelas, device_id, status, extra jsonb)` — **300.000 baris** (terurut `ts`)

---

### Bagian A — Identifikasi Query: Sudah Optimal atau Belum? (10 Soal)

#### Soal A1
**Index yang ada:** hanya PK masing-masing tabel.
```sql
SELECT m.nrp, m.nama, p.nama_prodi
FROM kampus.mahasiswa m
JOIN kampus.prodi p ON p.id_prodi = m.id_prodi
WHERE m.nrp = '23001';
```
> **Pembahasan:**
> - **Status:** **Sudah teroptimasi.**
> - **Alasan:** Kondisi filter `m.nrp = '23001'` SARGable dan langsung memakai `PRIMARY KEY` (`mahasiswa_pkey`) yang berupa B-Tree unik (1 baris ditemukan). Untuk JOIN ke `prodi`, `p.id_prodi` juga merupakan `PRIMARY KEY` (`prodi_pkey`) dan tabel `prodi` hanya 10 baris. Kolom `SELECT` sudah eksplisit (bukan `SELECT *`). Tidak perlu menambah index apa pun!

#### Soal A2
**Index yang ada:** hanya PK.
```sql
SELECT k.id_krs, k.tanggal_krs, kk.kode_mk
FROM kampus.krs k
JOIN kampus.kelas_kuliah kk ON kk.id_kelas = k.id_kelas
WHERE k.nrp = '23001';
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi.**
> - **Masalah:** Di PostgreSQL, Foreign Key `krs(nrp)` **tidak otomatis memiliki index**. Pada 250.000 baris `krs`, query ini memicu **`Seq Scan`** pada `krs` dan membuang ~249.996 baris hanya untuk mencari 4–5 baris milik `'23001'`.
> - **Optimasi:** Buat index B-Tree pada `krs(nrp)` (bahkan lebih baik Covering Index):
>   ```sql
>   CREATE INDEX idx_krs_nrp_inc ON kampus.krs(nrp) INCLUDE (id_krs, id_kelas, tanggal_krs);
>   ```
>   Setelah ada index, `krs` diakses lewat `Index Only Scan` / `Index Scan`, lalu digabung via `Nested Loop` dengan `kelas_kuliah_pkey(id_kelas)`.

#### Soal A3
**Index yang ada:** `idx_krs_tgl ON krs(tanggal_krs)`.
```sql
SELECT COUNT(*)
FROM kampus.krs
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2;
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi.**
> - **Masalah:** Walaupun `idx_krs_tgl` sudah ada, pemakaian fungsi `EXTRACT(...)` pada kolom `tanggal_krs` membuat kondisi menjadi **non-SARGable**. Index B-Tree tidak dapat dipakai dan PostgreSQL melakukan `Seq Scan`.
> - **Optimasi (Rewrite SARGable):**
>   ```sql
>   SELECT COUNT(*)
>   FROM kampus.krs
>   WHERE tanggal_krs >= DATE '2026-02-01'
>     AND tanggal_krs <  DATE '2026-03-01';
>   ```
>   Sekarang kondisi memakai batas rentang inklusif–eksklusif pada kolom asli sehingga planner bisa memakai `idx_krs_tgl` (`Index Only Scan` / `Bitmap Index Scan`).

#### Soal A4
**Index yang ada:** `idx_krs_status ON krs(status)`.
```sql
SELECT id_krs, nrp FROM kampus.krs WHERE status = 'AKTIF';
```
> **Pembahasan:**
> - **Status:** **Query sudah wajar / index `idx_krs_status` justru mubazir.**
> - **Alasan:** Sekitar **90% baris** di `krs` berstatus `'AKTIF'`. Mengambil 90% isi tabel melalui index jauh lebih mahal (banyak random I/O antara index dan heap) daripada membaca seluruh tabel berurutan (`Seq Scan`). Planner kemungkinan besar **mengabaikan** `idx_krs_status` dan tetap memilih `Seq Scan`—dan pilihan `Seq Scan` itu **sudah optimal**. Sebaiknya `idx_krs_status` dihapus atau diganti *Partial Index* `WHERE status = 'BATAL'` jika yang sering dicari justru yang 10%.

#### Soal A5
**Index yang ada:** `idx_krs_tgl_nrp ON krs(tanggal_krs, nrp)`.
```sql
SELECT id_krs, tanggal_krs, id_kelas
FROM kampus.krs
WHERE nrp = '12345'
ORDER BY tanggal_krs DESC, id_krs DESC
LIMIT 10;
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi (urutan kolom Composite Index salah!).**
> - **Masalah:** Index saat ini diawali `tanggal_krs` lalu `nrp`. Karena query memfilter `nrp = '12345'` tanpa syarat `tanggal_krs` di `WHERE`, prinsip *Leftmost Prefix* B-Tree membuat `idx_krs_tgl_nrp` tidak efisien / diabaikan! Selain itu belum mendukung urutan `id_krs DESC`.
> - **Optimasi:** Buat Composite Index mengikuti pola **Equality → Sort**:
>   ```sql
>   CREATE INDEX idx_krs_nrp_tgl_id ON kampus.krs(nrp, tanggal_krs DESC, id_krs DESC);
>   ```
>   Dengan index ini, PostgreSQL langsung mencari `nrp = '12345'` dan membaca 10 baris teratas yang sudah terurut tanpa operator `Sort`.

#### Soal A6
**Index yang ada:** PK masing-masing + `idx_krs_nrp ON krs(nrp)`.
```sql
SELECT DISTINCT m.nrp, m.nama
FROM kampus.mahasiswa m
JOIN kampus.krs k ON k.nrp = m.nrp
WHERE k.status = 'AKTIF';
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi (berpotensi boros duplikasi & deduplikasi).**
> - **Masalah:** `JOIN` membentuk ratusan ribu pasangan `(mahasiswa, krs)` terlebih dahulu lalu membuang duplikatnya dengan `DISTINCT` (`HashAggregate`/`Unique`).
> - **Optimasi:** Karena `SELECT` hanya butuh kolom `mahasiswa` dan tujuannya hanya mengecek keberadaan minimal 1 KRS aktif, ubah menjadi **`EXISTS`** (*Semi Join*):
>   ```sql
>   SELECT m.nrp, m.nama
>   FROM kampus.mahasiswa m
>   WHERE EXISTS (
>       SELECT 1 FROM kampus.krs k
>       WHERE k.nrp = m.nrp AND k.status = 'AKTIF'
>   );
>   ```
>   Planner dapat berhenti per mahasiswa begitu menemukan 1 KRS aktif pertama. *(Catatan: perlu diverifikasi dengan `EXPLAIN ANALYZE` apakah Semi Join lebih cepat pada proporsi data 90% aktif.)*

#### Soal A7
**Index yang ada:** PK `id_krs`.
```sql
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
ORDER BY id_krs
LIMIT 20 OFFSET 200000;
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi untuk halaman besar.**
> - **Masalah:** Meskipun `id_krs` terindeks PK, `OFFSET 200000` memaksa PostgreSQL menelusuri dan membuang 200.000 baris pertama sebelum mengembalikan 20 baris.
> - **Optimasi:** Gunakan **Keyset Pagination** dengan menyimpan `id_krs` terakhir halaman sebelumnya (misal `last_id = 200000`):
>   ```sql
>   SELECT id_krs, nrp, id_kelas
>   FROM kampus.krs
>   WHERE id_krs > 200000
>   ORDER BY id_krs
>   LIMIT 20;
>   ```
>   *(Catat perbedaan semantik: keyset stabil jika ada insert/delete, tapi tidak bisa lompat langsung ke nomor halaman acak tanpa kunci.)*

#### Soal A8
**Index yang ada:** `idx_mhs_nama ON mahasiswa(nama)` dan `idx_mhs_lower ON mahasiswa(lower(nama))`.
```sql
SELECT nrp, nama FROM kampus.mahasiswa WHERE nama ILIKE '%moko%';
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi.**
> - **Masalah:** Pencarian substring dengan wildcard di depan (`%moko%`) dan case-insensitive (`ILIKE`) **tidak bisa** menggunakan B-Tree biasa `(nama)` maupun Expression Index `(lower(nama))`! Keduanya hanya bekerja untuk `=` atau prefix `'moko%'`. Akibatnya query melakukan `Seq Scan`.
> - **Optimasi:** Aktifkan ekstensi `pg_trgm` dan buat **GIN Trigram Index**:
>   ```sql
>   CREATE EXTENSION IF NOT EXISTS pg_trgm;
>   CREATE INDEX idx_mhs_nama_trgm ON kampus.mahasiswa USING gin (nama gin_trgm_ops);
>   ```

#### Soal A9
**Index yang ada:** `idx_krs_nrp_kelas ON krs(nrp, id_kelas)`.
```sql
SELECT id_krs, id_kelas FROM kampus.krs
WHERE nrp = '2304321' OR id_kelas = 101;
```
> **Pembahasan:**
> - **Status:** **Belum teroptimasi.**
> - **Masalah:** Karena memakai operator **`OR`**, kondisi `id_kelas = 101` tidak dapat memanfaatkan composite index `(nrp, id_kelas)` (kolom kedua tidak bisa dicari efisien tanpa mengetahui kolom pertama `nrp`). Akibatnya query jatuh ke `Seq Scan`.
> - **Optimasi:** Buat **dua index terpisah** pada masing-masing kolom:
>   ```sql
>   CREATE INDEX idx_krs_nrp     ON kampus.krs(nrp);
>   CREATE INDEX idx_krs_idkelas ON kampus.krs(id_kelas);
>   ```
>   PostgreSQL akan menggabungkan keduanya menggunakan **`BitmapOr`** + `Bitmap Heap Scan`.

#### Soal A10
**Index yang ada:** PK masing-masing + index semua FK.
```sql
SELECT m.nrp, m.nama, hitung_ipk(m.nrp) AS ipk
FROM kampus.mahasiswa m
WHERE m.angkatan = 2023;
```
*(Diketahui `hitung_ipk` adalah fungsi PL/pgSQL yang melakukan `SELECT ... FROM krs JOIN nilai ... WHERE nrp = p_nrp`.)*
> **Pembahasan:**
> - **Status:** **Belum teroptimasi (terjadi pola N+1 Query).**
> - **Masalah:** Jika ada 10.000 mahasiswa angkatan 2023, fungsi `hitung_ipk(m.nrp)` akan dijalankan **10.000 kali berturut-turut** di dalam executor (*context switching* + 10.000 kali query JOIN berulang ke `krs` dan `nilai`).
> - **Optimasi:** Hilangkan pemanggilan fungsi per baris dan tulis ulang menjadi **1 query Set-Based SQL**:
>   ```sql
>   SELECT m.nrp, m.nama,
>          ROUND((4 * SUM(mk.sks * n.nilai_angka)) / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk
>   FROM kampus.mahasiswa m
>   LEFT JOIN kampus.krs k           ON k.nrp = m.nrp
>   LEFT JOIN kampus.nilai n         ON n.id_krs = k.id_krs AND n.nilai_angka IS NOT NULL
>   LEFT JOIN kampus.kelas_kuliah kk ON kk.id_kelas = k.id_kelas
>   LEFT JOIN kampus.mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
>   WHERE m.angkatan = 2023
>   GROUP BY m.nrp, m.nama;
>   ```
>   *(Serta buat index `ON mahasiswa(angkatan)` jika angkatan selektif, dan index pada FK `krs(nrp)`, `nilai(id_krs)`.)*

---

### Bagian B — Membaca Potongan Output `EXPLAIN (ANALYZE, BUFFERS)` (5 Soal)

#### Soal B1
```text
Nested Loop  (cost=0.85..85400.00 rows=50000 width=48) (actual time=0.05..4200.00 rows=50000 loops=1)
  ->  Seq Scan on mahasiswa m  (cost=0.00..900.00 rows=50000 width=24) (actual time=0.01..15.00 rows=50000 loops=1)
  ->  Index Scan using idx_krs_nrp on krs k  (cost=0.42..1.68 rows=5 width=24) (actual time=0.02..0.08 rows=5 loops=50000)
        Index Cond: (nrp = m.nrp)
```
**Pertanyaan:** Berapa total baris yang dihasilkan oleh node `Index Scan`? Mengapa query ini tetap lambat padahal sudah memakai `Index Scan`?
> **Pembahasan:**
> - Total baris dari `Index Scan` = `rows × loops` = `5 × 50.000 = 250.000` baris!
> - Walaupun `Index Scan` per eksekusinya cepat (`0.08 ms`), node ini diulang **50.000 kali** (`loops=50000`) karena seluruh tabel `mahasiswa` ikut di-JOIN. Untuk menggabungkan hampir seluruh isi dua tabel besar, **`Hash Join`** umumnya jauh lebih cepat daripada `Nested Loop`! (Juga cek apakah query memang perlu mengambil seluruh 50.000 mahasiswa atau sebenarnya kurang `WHERE`.)

#### Soal B2
```text
Index Only Scan using idx_krs_nrp_inc on krs  (cost=0.42..28.50 rows=5 width=12) (actual time=0.03..0.25 rows=5 loops=1)
  Index Cond: (nrp = '23001'::text)
  Heap Fetches: 5
  Buffers: shared hit=9
```
**Pertanyaan:** Mengapa masih ada `Heap Fetches: 5` padahal sudah memakai `Index Only Scan`? Bagaimana cara menurunkannya menjadi `0`?
> **Pembahasan:**
> - Karena halaman tabel (*heap*) tempat ke-5 baris tersebut berada belum ditandai **all-visible** pada **Visibility Map** (biasanya akibat `INSERT`/`UPDATE` baru yang belum dibersihkan), sehingga PostgreSQL tetap harus mengecek visibilitas MVCC ke tabel utama.
> - **Solusi:** Jalankan **`VACUUM kampus.krs;`** (atau biarkan *autovacuum* berjalan).

#### Soal B3
```text
Sort  (cost=32000.00..32625.00 rows=250000 width=32) (actual time=310.00..490.00 rows=250000 loops=1)
  Sort Key: tanggal_krs DESC
  Sort Method: external merge  Disk: 9600kB
  Buffers: shared hit=2084, temp read=1200 written=1202
  ->  Seq Scan on krs  (cost=0.00..4584.00 rows=250000 width=32) ...
```
**Pertanyaan:** Apa arti `Sort Method: external merge Disk: 9600kB` dan `temp read/written`? Sebutkan 2 cara mengatasinya!
> **Pembahasan:**
> - Artinya data yang disortir (250.000 baris) tidak muat di memori `work_mem`, sehingga PostgreSQL menulis file sementara ke disk (~9,6 MB). Operasi disk jauh lebih lambat dari RAM.
> - **Cara mengatasi:** (1) Persempit baris sebelum sorting dengan `WHERE` atau `LIMIT` yang didukung **index sesuai urutan `Sort Key`** (`tanggal_krs DESC`), (2) buang kolom tidak perlu (`SELECT` eksplisit) agar ukuran per baris (`width`) menyusut, atau (3) tingkatkan `work_mem` secara hati-hati bila memang sering butuh sort besar di memori.

#### Soal B4
```text
Seq Scan on krs  (cost=0.00..4584.00 rows=10 width=16) (actual time=0.02..38.50 rows=180000 loops=1)
  Filter: (id_kelas = 101 AND status = 'AKTIF')
```
**Pertanyaan:** Apa masalah serius yang terlihat dari perbandingan `rows` di atas, dan bagaimana memperbaikinya?
> **Pembahasan:**
> - Terjadi **kesalahan estimasi kardinalitas ekstrem**: planner memperkirakan hanya **`10` baris**, padahal realitanya **`180.000` baris**! Akibat estimasi keliru ini, node induk di atasnya (misal `JOIN`) bisa memilih strategi buruk (misal `Nested Loop`).
> - **Penyebab & Solusi:** Statistik tabel usang (jalankan **`ANALYZE kampus.krs;`**) atau terdapat korelasi kuat antara `id_kelas` dan `status` (buat **`CREATE STATISTICS ... ON id_kelas, status FROM kampus.krs;`** lalu `ANALYZE`).

#### Soal B5
**Pertanyaan:** Pada sebuah tabel `presensi_raw` berisi 300.000 baris yang terurut waktu (`ts`), mengapa untuk filter `WHERE ts BETWEEN now() - interval '7 days' AND now()` tipe index **`BRIN`** sering lebih disarankan daripada `B-Tree`?
> **Pembahasan:**
> - Karena data terurut secara fisik mengikuti `ts`, **BRIN** hanya menyimpan nilai *min-max* per kelompok blok halaman (*block range*), sehingga ukuran index-nya **ribuan kali lebih kecil** daripada B-Tree dan biaya pemeliharaan saat `INSERT` hampir nol, namun tetap bisa langsung melompati blok-blok lama yang berada di luar rentang 7 hari terakhir. *(Catatan: jika data `ts` sering di-update acak sehingga tidak lagi terurut fisik, efektivitas BRIN turun drastis.)*

---

### Bagian C — Latihan Tulis Tangan Kode PL/pgSQL (5 Soal)

1. **Blok Anonim + `INTO STRICT` + `EXCEPTION`:**
   Tulislah blok `DO $$` yang mencari `nama` dan `ipk` mahasiswa untuk `v_nrp := '23001'` memakai `SELECT ... INTO STRICT`, lalu tangani kondisi `NO_DATA_FOUND` dan tampilkan pesan error ramah.
2. **Function dengan Volatilitas Tepat:**
   Tulislah fungsi `kategori_sks(p_total_sks int)` yang mengembalikan `'Beban Penuh'` jika `>= 20`, `'Normal'` jika `>= 12`, dan `'Ringan'` selainnya. Tentukan apakah fungsinya `IMMUTABLE`, `STABLE`, atau `VOLATILE`, dan jelaskan alasannya! *(Jawaban: **`IMMUTABLE`**, karena hanya bergantung pada parameter input `p_total_sks`, tidak membaca/mengubah tabel.)*
3. **Stored Procedure Set-Based:**
   Tulislah procedure `arsipkan_lulus(p_angkatan int)` yang memindahkan/menyalin mahasiswa berstatus `'LULUS'` pada angkatan tertentu ke tabel `audit_log(msg)` dalam satu perintah `INSERT INTO ... SELECT ...` (tanpa cursor/loop!).
4. **Trigger `BEFORE INSERT OR UPDATE`:**
   Tulislah fungsi trigger pada tabel `krs` yang otomatis memaksa `NEW.status := upper(NEW.status)` sebelum disimpan ke tabel, dan jelaskan apa nilai balik wajibnya (`RETURN NEW;`).
5. **Menangkap `SQLSTATE` Kustom:**
   Tulislah potongan kode di dalam procedure yang memeriksa `ROW_COUNT` setelah `UPDATE`; jika `0`, lempar custom exception `ERRCODE = 'P4001'` dengan `MESSAGE = 'Data tidak ditemukan'` dan tangkap pada blok `EXCEPTION`.

---

## 5. Glosarium Cepat Hafalan UAS

- **Execution Plan**: Pohon operator fisik yang dipilih PostgreSQL untuk menjalankan query.
- **Planner / Optimizer**: Komponen yang memilih plan dengan perkiraan biaya (*cost*) terendah berdasarkan statistik.
- **SARGable**: Kondisi `WHERE`/`JOIN` yang memungkinkan kolom langsung dibandingkan melalui index (tidak terbungkus fungsi/aritmetika).
- **Selectivity**: Proporsi baris yang lolos filter dibanding total baris tabel (makin kecil persentasenya = selektivitas tinggi → makin cocok pakai index).
- **Cardinality**: Jumlah baris hasil pada sebuah node/tahap eksekusi.
- **Index Cond vs Filter**: `Index Cond` menyaring di pohon index sebelum baca baris; `Filter` memeriksa baris setelah diambil (menyebabkan `Rows Removed by Filter`).
- **Heap Fetches**: Jumlah akses ke tabel utama (*heap*) saat `Index Only Scan` karena halaman belum *all-visible* di Visibility Map.
- **Loops**: Berapa kali suatu node dijalankan ulang (total baris = `rows × loops`).
- **Partition Pruning**: Kemampuan planner melewati partisi tabel yang tidak cocok dengan filter `WHERE`.
- **N+1 Query**: Anti-pattern menjalankan query kecil berulang kali di dalam loop aplikasi/PL/pgSQL untuk setiap baris hasil query utama.
