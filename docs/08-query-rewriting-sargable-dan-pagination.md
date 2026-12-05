# Bab 8 — Query Rewriting: SARGable, `SELECT *`, `ORDER BY`, dan Pagination

Sering kali sebuah query berjalan lambat **bukan karena kurang index**, melainkan karena **cara penulisan SQL-nya membuat index yang sudah ada tidak bisa dipakai oleh optimizer**!

Bab ini membahas teknik menulis ulang query (*query rewriting*) tanpa mengubah hasil bisnisnya—salah satu materi favorit dalam soal **UAS identifikasi query**.

---

## 1. Prinsip SARGable (*Search ARGument-able*)

**SARGable** artinya kondisi di klausa `WHERE` (atau `JOIN ON`) ditulis sedemikian rupa sehingga database **bisa memanfaatkan index secara langsung** (*Index Cond*), bukan membungkus kolom dengan fungsi atau ekspresi yang memaksa database menghitung ulang untuk seluruh baris (*Filter*).

### Pola 1: Membungkus Kolom Tanggal dengan `EXTRACT` / `DATE_PART` / `TO_CHAR`

Misalkan sudah ada index B-Tree pada `krs(tanggal_krs)`, dan kita ingin menghitung jumlah KRS pada bulan Februari 2026:

```sql
-- TIDAK OPTIMAL (Non-SARGable):
-- Fungsi EXTRACT() membungkus kolom tanggal_krs -> Index B-Tree DIABAIKAN!
SELECT COUNT(*)
FROM kampus.krs
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2;
```

**Mengapa tidak optimal?** Pohon B-Tree menyimpan nilai `tanggal_krs` utuh (`'2026-02-10'`), bukan hasil `EXTRACT(YEAR...)`. Planner terpaksa membaca seluruh baris, menghitung `EXTRACT` untuk tiap baris, lalu menyaringnya (`Seq Scan` + `Filter`).

**Perbaikan (SARGable — Rentang Inklusif–Eksklusif):**

```sql
-- OPTIMAL (SARGable):
-- Kolom tanggal_krs dibiarkan "polos" di sisi kiri!
SELECT COUNT(*)
FROM kampus.krs
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01';
```

> **TIP:** Selalu pakai `>= awal` dan `< awal_bulan_berikutnya` (bukan `BETWEEN '2026-02-01' AND '2026-02-28'`). Alasannya dua: (1) tidak perlu pusing tahun kabisat (28 vs 29 Februari), dan (2) jika kolom bertipe `timestamptz`, `< '2026-03-01'` otomatis mencakup hingga jam `23:59:59.999999` di hari terakhir Februari! (Bila pakai `timestamptz`, tetap perhatikan zona waktu).

### Pola 2: Operasi Matematika atau Fungsi pada Kolom Terindeks

| Bentuk Non-SARGable (Buruk) | Bentuk SARGable (Optimal) | Alasan |
| :--- | :--- | :--- |
| `WHERE sks + 1 > 3` | `WHERE sks > 2` | Pindahkan operasi aritmetika ke sisi konstanta. |
| `WHERE COALESCE(status, 'AKTIF') = 'AKTIF'` | `WHERE status = 'AKTIF' OR status IS NULL` | `COALESCE` membungkus kolom sehingga memblokir index biasa. |
| `WHERE upper(kode_mk) = 'MK0001'` | Simpan data terstandar + `WHERE kode_mk = 'MK0001'` *(atau buat Expression Index `ON (upper(kode_mk))`)* | Kolom terbungkus fungsi tidak cocok dengan B-Tree biasa. |
| `WHERE nrp LIKE '%001'` *(wildcard di depan)* | B-Tree biasa gagal; gunakan `pg_trgm` GIN atau balik kebutuhan bisnisnya menjadi prefix `'23001%'` | B-Tree terurut dari kiri ke kanan, tidak bisa lompat jika awalannya `%`. |

---

## 2. Hindari `SELECT *` Bila Tidak Diperlukan

```sql
-- KURANG OPTIMAL:
SELECT * FROM kampus.krs WHERE nrp = '23001';

-- LEBIH BAIK (Pilih kolom yang benar-benar dipakai aplikasi):
SELECT id_krs, id_kelas, tanggal_krs FROM kampus.krs WHERE nrp = '23001';
```

**Tiga kerugian `SELECT *`:**
1. **Menutup peluang `Index Only Scan`**: Jika hanya butuh `id_krs` dan `tanggal_krs` yang sudah ada di Covering Index `(nrp) INCLUDE (id_krs, tanggal_krs)`, `SELECT *` memaksa PostgreSQL tetap membaca tabel utama (*heap*) untuk mengambil kolom `status` dan lainnya.
2. **Boros Memori, Sort/Hash Buffer & Network I/O**: Kolom teks besar ikut dipindahkan ke buffer `Sort`/`Hash` dan dikirim ke aplikasi.
3. **Rentan perubahan skema**: Penambahan kolom baru di tabel langsung mengubah output aplikasi.

---

## 3. Menghilangkan `Sort` pada `ORDER BY ... LIMIT`

Perhatikan query menampilkan 10 KRS terbaru untuk satu mahasiswa:

```sql
SELECT id_krs, tanggal_krs, id_kelas
FROM kampus.krs
WHERE nrp = '12345'
ORDER BY tanggal_krs DESC, id_krs DESC
LIMIT 10;
```

Jika hanya ada index `ON krs(nrp)`, PostgreSQL harus:
1. Mengambil **semua** baris milik `'12345'`,
2. Memasukkan ke node **`Sort`** (jika satu user punya 50.000 transaksi/log, node `Sort` ini mahal!),
3. Baru memotong `LIMIT 10`.

Jika query ini sering dijalankan di aplikasi dan satu user bisa memiliki ribuan baris, buatlah **Composite Index yang mengikuti kondisi `WHERE` lalu `ORDER BY`**:

```sql
CREATE INDEX IF NOT EXISTS idx_krs_nrp_tgl_id
ON kampus.krs (nrp, tanggal_krs DESC, id_krs DESC);
```

Dengan index ini, PostgreSQL langsung mengambil 10 entri teratas yang **sudah terurut** dari index dan langsung berhenti (*top-N stop*) tanpa node `Sort` sama sekali! *(Ingat: arah `ASC`/`DESC` pada multi-kolom harus konsisten dengan `ORDER BY`, atau seragam terbalik untuk `Backward Index Scan`.)*

---

## 4. `OFFSET` Besar vs Keyset Pagination

Untuk fitur halaman (*pagination*) di aplikasi web, cara paling umum ditulis programmer adalah `LIMIT ... OFFSET ...`:

```sql
-- TIDAK OPTIMAL untuk halaman jauh (misal halaman ke-10.001):
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
ORDER BY id_krs
LIMIT 20 OFFSET 200000;
```

**Mengapa lambat?** Meskipun `id_krs` adalah Primary Key yang terindeks, untuk memberikan 20 baris setelah offset `200.000`, PostgreSQL tetap harus **membaca dan membuang 200.000 baris pertama**! Makin besar nomor halaman, makin lambat (*linear $O(\text{offset})$*).

**Solusi: Keyset Pagination (*Cursor-based Pagination*)**

Gunakan nilai kunci terakhir dari halaman sebelumnya sebagai titik mulai pencarian:

```sql
-- OPTIMAL (Konstan cepat di halaman ke berapa pun!):
-- Misal id_krs terakhir di halaman sebelumnya adalah 200000
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, id_kelas
FROM kampus.krs
WHERE id_krs > 200000
ORDER BY id_krs
LIMIT 20;
```

| Perbandingan | `OFFSET` Pagination | Keyset Pagination (`WHERE id_krs > ...`) |
| :--- | :--- | :--- |
| **Kompleksitas Halaman ke-10.000** | Harus scan & buang 200.000 baris | Langsung lompat di B-Tree ke `200001`, hanya baca **20 baris**! |
| **Stabilitas saat ada `INSERT`/`DELETE`** | Baris bisa geser/duplikat antar-halaman | **Stabil**, tidak ada duplikat meski ada baris baru masuk |
| **Keterbatasan** | Bisa langsung lompat ke "Halaman 500" | Cocok untuk tombol *Next/Prev* & *Infinite Scroll*, butuh key terakhir |

> **Catatan Penting (Kesetaraan Semantik):** Jika ada baris dengan `id_krs <= 200000` yang pernah dihapus, hasil `OFFSET 200000` belum tentu persis sama dengan `WHERE id_krs > 200000`! Saat optimasi di dunia nyata maupun UAS, jelaskan perbedaan mekanisme navigasi ini.

---

## 5. Hands-On Verifikasi di `bdl_uas_lab`

Jalankan kedua eksperimen berikut untuk melihat sendiri perbedaannya di `EXPLAIN (ANALYZE, BUFFERS)`:

```sql
SET search_path TO kampus, public;

-- Eksperimen 1: EXTRACT vs Rentang Tanggal
CREATE INDEX IF NOT EXISTS idx_krs_tanggal ON kampus.krs(tanggal_krs);
ANALYZE kampus.krs;

-- Sebelum (Non-SARGable -> Seq Scan + Filter EXTRACT)
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs
WHERE EXTRACT(YEAR FROM tanggal_krs) = 2026
  AND EXTRACT(MONTH FROM tanggal_krs) = 2;

-- Sesudah (SARGable -> Index Only Scan / Bitmap Index Scan!)
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM krs
WHERE tanggal_krs >= DATE '2026-02-01'
  AND tanggal_krs <  DATE '2026-03-01';

-- Eksperimen 2: OFFSET besar vs Keyset Pagination
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, id_kelas FROM krs ORDER BY id_krs LIMIT 20 OFFSET 200000;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id_krs, nrp, id_kelas FROM krs WHERE id_krs > 200000 ORDER BY id_krs LIMIT 20;
```
