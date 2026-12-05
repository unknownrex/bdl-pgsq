# Bab 9 — Statistik, Strategi JOIN, Sort/GROUP BY, CTE, Maintenance & Optimasi PL/pgSQL

Optimasi query bukan cuma soal `WHERE` dan B-Tree. Banyak bottleneck muncul saat menggabungkan banyak tabel (`JOIN`), mengurutkan/mengagregasi ratusan ribu baris, statistik planner yang meleset, atau pemanggilan query berulang dari dalam PL/pgSQL.

---

## 1. Statistik Planner & Cardinality Estimation (`pg_stats`, `ANALYZE`, `CREATE STATISTICS`)

Planner PostgreSQL memilih rencana eksekusi berdasarkan **perkiraan jumlah baris (*cardinality estimation*)**. Jika perkiraan ini meleset jauh (misal `estimated rows=10`, tapi `actual rows=180000`), planner bisa memilih strategi yang salah fatal (misalnya memilih `Nested Loop` 180.000 kali!).

### A. Mengumpulkan & Membaca Statistik

```sql
SET search_path TO kampus, public;

ANALYZE kampus.krs;

SELECT attname, n_distinct, null_frac, correlation
FROM pg_stats
WHERE schemaname = 'kampus'
  AND tablename = 'krs'
ORDER BY attname;
```

Arti kolom penting di `pg_stats`:
- **`n_distinct`**: Perkiraan jumlah nilai unik (positif = jumlah pasti; negatif seperti `-0.5` = proporsi terhadap total baris).
- **`null_frac`**: Persentase nilai `NULL` (0.0 sampai 1.0).
- **`correlation`**: Seberapa searah urutan fisik tabel dengan urutan nilai kolom (`+1` atau `-1` berarti sangat terurut fisik, `0` berarti acak). Semakin mendekati `1` atau `-1`, `Index Scan` makin murah karena membaca halaman berdekatan; cocok juga untuk `BRIN`.

### B. Statistik Multi-Kolom (`CREATE STATISTICS`)

Secara bawaan, PostgreSQL mengasumsikan setiap kolom **independen**. Padahal di dunia nyata kolom sering berkorelasi—misalnya pada tabel `kelas_kuliah`, `kode_mk` dan `tahun` atau di `krs` antara `id_kelas` dan `status`. Untuk memperbaiki estimasi kondisi gabungan `WHERE kol1 = ... AND kol2 = ...`, buatlah *extended statistics*:

```sql
CREATE STATISTICS IF NOT EXISTS stat_krs_kelas_status (dependencies, mcv)
ON id_kelas, status
FROM kampus.krs;

ANALYZE kampus.krs;
```

---

## 2. Tiga Algoritma `JOIN` di PostgreSQL

Ketika menggabungkan dua tabel, PostgreSQL memilih salah satu dari 3 strategi fisik berikut:

| Metode JOIN | Cara Kerja Sederhana | Kapan Terbaik? | Yang Wajib Diperiksa di `EXPLAIN` |
| :--- | :--- | :--- | :--- |
| **`Nested Loop`** | Ambil 1 baris dari sisi luar (*outer*), cari pasangannya di sisi dalam (*inner*), ulangi untuk setiap baris luar. | Sisi luar **sedikit baris** (misal setelah filter selektif `nrp = '23001'`) **dan** sisi dalam punya **index** di kunci JOIN. | Periksa **`loops`** pada node anak dalam! Jika `loops=50000` tanpa index di sisi dalam, ini bencana. |
| **`Hash Join`** | Baca tabel lebih kecil (*build side*), buat tabel hash di memori (`work_mem`), lalu baca tabel besar dan cocokkan ke hash tersebut. | Menggabungkan **banyak baris** sekaligus tanpa index atau saat output JOIN besar. | Periksa **`Buckets`**, **`Batches`**, dan **`Memory Usage`**. Jika `Batches > 1`, artinya hash tumpah ke disk (kurang `work_mem`). |
| **`Merge Join`** | Menggabungkan dua input yang **keduanya sudah terurut** berdasarkan kunci JOIN (tinggal jalan paralel seperti resleting). | Input sudah terurut dari index (atau sudah perlu `ORDER BY` kunci join) pada dataset sangat besar. | Periksa apakah ada node **`Sort` tambahan** yang mahal sebelum `Merge Join`. |

### Konsep *Join Reordering* & *Predicate Pushdown*
Jangan mengira urutan tabel yang kamu tulis di `FROM a JOIN b JOIN c` pasti dieksekusi dari kiri ke kanan! Planner bebas menukar urutan join agar tabel dengan filter paling selektif (*sedikit baris*) disaring dan digabung lebih dulu (*predicate pushdown*). Fokuslah pada hasil `EXPLAIN`, bukan urutan penulisan `FROM`.

### `JOIN ... DISTINCT` vs `EXISTS` (*Semi Join*)

Jika tujuanmu **hanya mengecek keberadaan** (*"tampilkan mahasiswa yang punya minimal 1 KRS aktif"*):

```sql
-- KURANG EFISIEN: JOIN dulu semua KRS aktif (bisa menggandakan baris mahasiswa) baru di-DISTINCT!
SELECT DISTINCT m.nrp, m.nama
FROM kampus.mahasiswa m
JOIN kampus.krs k ON k.nrp = m.nrp
WHERE k.status = 'AKTIF';

-- LEBIH TEPAT SECARA SEMANTIK & SERING LEBIH CEPAT: EXISTS (Semi Join)
SELECT m.nrp, m.nama
FROM kampus.mahasiswa m
WHERE EXISTS (
    SELECT 1 FROM kampus.krs k
    WHERE k.nrp = m.nrp AND k.status = 'AKTIF'
);
```

Dengan `EXISTS`, PostgreSQL bisa memakai **Hash Semi Join** atau **Nested Loop Semi Join** yang **langsung berhenti mencari** begitu menemukan 1 kecocokan pertama per mahasiswa, tanpa perlu menumpuk ribuan duplikat lalu menyortir/menghapusnya dengan `Unique`/`HashAggregate`.

---

## 3. `Sort`, `GROUP BY`, `CTE`, dan `Parallel Query`

1. **`Sort Method: quicksort Memory: ...` vs `external merge Disk: ...`**:
   - Jika `Sort Method` bertuliskan **`external merge Disk`**, artinya data yang diurutkan melebihi batas `work_mem` sehingga PostgreSQL menulis file sementara ke disk (*sangat lambat*).
   - **Solusi:** (a) Saring baris dengan `WHERE` sebelum di-sort, (b) pakai index yang urutannya sudah sesuai `ORDER BY`, atau (c) hanya jika memang dibutuhkan dan aman di sesi khusus, naikkan `work_mem`.
2. **`HashAggregate` vs `GroupAggregate`**:
   - `HashAggregate` cepat di memori jika jumlah kelompok (`GROUP BY`) muat di `work_mem`.
   - `GroupAggregate` membutuhkan input terurut (dari `Sort` atau `Index Scan`), tetapi hemat memori untuk jumlah kelompok yang sangat besar.
3. **CTE (`WITH ... AS`) di PostgreSQL 12+**:
   - Mitos lama: *"CTE selalu jadi penghalang optimasi (materialized) sehingga lambat."*
   - **Fakta di PostgreSQL 12+:** Jika CTE tidak rekursif, tidak mengandung DML, dan hanya dipanggil sekali, planner otomatis melakukan **inlining** (menggabungkannya ke query utama layaknya subquery biasa), kecuali kamu menulis `WITH cte AS MATERIALIZED (...)`. Gunakan CTE untuk kerapian kode, dan cek `EXPLAIN` untuk memastikannya!
4. **Parallel Query (`Gather`, `Gather Merge`, `Parallel Seq Scan`)**:
   - Pada tabel besar, PostgreSQL membagi pekerjaan ke beberapa *worker*. Parallelism tidak gratis—ada biaya koordinasi proses (`Gather`).

---

## 4. Partitioning, MVCC, `VACUUM`, dan Monitoring Sistem Nyata

### A. Partitioning (`PARTITION BY RANGE`)
Jika tabel transaksi bernilai puluhan juta baris lintas tahun dan laporan 95% selalu memfilter per tahun/bulan, **Table Partitioning** memecah 1 tabel logis menjadi beberapa tabel fisik per rentang tanggal:

```sql
CREATE TABLE IF NOT EXISTS kampus.arsip_krs_partisi (
    id          bigint,
    tanggal_krs date NOT NULL,
    nrp         text NOT NULL
) PARTITION BY RANGE (tanggal_krs);

CREATE TABLE IF NOT EXISTS kampus.arsip_krs_2025
    PARTITION OF kampus.arsip_krs_partisi
    FOR VALUES FROM ('2025-01-01') TO ('2026-01-01');

CREATE TABLE IF NOT EXISTS kampus.arsip_krs_2026
    PARTITION OF kampus.arsip_krs_partisi
    FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');
```

Saat kamu melakukan query `WHERE tanggal_krs >= '2026-02-01' AND tanggal_krs < '2026-03-01'`, PostgreSQL melakukan **Partition Pruning**—partisi 2025 **tidak disentuh sama sekali**!

### B. MVCC, `VACUUM`, dan Bloat
Karena PostgreSQL memakai **MVCC**, perintah `UPDATE` dan `DELETE` tidak langsung menghapus data lama dari disk; baris lama hanya ditandai mati (*dead tuple*) agar transaksi lain yang masih berjalan tetap konsisten.
- **`VACUUM`**: Membersihkan *dead tuple* agar ruangnya bisa dipakai ulang dan memperbarui **Visibility Map** (syarat agar `Index Only Scan` punya `Heap Fetches: 0`!).
- **`ANALYZE`**: Memperbarui statistik distribusi data untuk planner.
- Jika tabel sering di-`UPDATE`/`DELETE` dan jarang di-`VACUUM`, muncul **table/index bloat** (ukuran file membengkak padahal baris aktifnya sedikit), sehingga `Seq Scan` ikut melambat.

### C. Menemukan Query Lambat di Sistem Nyata (`pg_stat_statements` & `pg_stat_activity`)
- **`pg_stat_statements`**: Mencatat query mana yang paling sering dipanggil (`calls`) dan total waktu eksekusinya (`total_exec_time`). *Ingat:* Query 4 ms yang dipanggil 100.000 kali (total 400 detik!) sering jauh lebih kritis daripada query 2 detik yang cuma dipanggil 1 kali sehari.
- **`pg_stat_activity`**: Melihat query yang **sedang berjalan saat ini**, terutama untuk membedakan apakah query lambat karena I/O/CPU atau karena **menunggu lock** (`wait_event_type = 'Lock'`) dari transaksi lain yang belum `COMMIT`.

---

## 5. Optimasi Query di Dalam PL/pgSQL

Kesalahan paling umum saat menulis PL/pgSQL adalah menyembunyikan ribuan query kecil di dalam perulangan (*N+1 Query Pattern*):

```sql
-- TIDAK OPTIMAL (Pola N+1 di dalam PL/pgSQL):
-- Melakukan 50.000 kali SELECT COUNT(*) di dalam LOOP!
DO $$
DECLARE
    r record;
    v_cnt int;
BEGIN
    FOR r IN SELECT nrp FROM kampus.mahasiswa LIMIT 500 LOOP
        SELECT COUNT(*) INTO v_cnt FROM kampus.krs WHERE nrp = r.nrp;
        -- proses v_cnt...
    END LOOP;
END $$;
```

**Solusi Set-Based:** Gabungkan ke dalam satu query `GROUP BY` sebelum atau di dalam `FOR`:

```sql
-- OPTIMAL (Set-Based):
SELECT m.nrp, m.nama, COUNT(k.id_krs) AS total_krs
FROM kampus.mahasiswa m
LEFT JOIN kampus.krs k ON k.nrp = m.nrp
GROUP BY m.nrp, m.nama
LIMIT 500;
```

Dan selalu ingat aturan Bab 4:
1. Beri label **`IMMUTABLE`** pada fungsi komputasi murni agar bisa di-*inline*/diindeks, **`STABLE`** untuk fungsi read-only `SELECT`, dan **`VOLATILE`** hanya jika wajib (DML / `now()` / `random()`).
2. Jangan menaruh fungsi `VOLATILE` di sisi kiri `WHERE` pada tabel besar!

---

## 6. Cara Membuktikan Optimasi Secara Ilmiah

1. **Pastikan kesetaraan hasil**: Hitung `COUNT(*)` dan cek sampel isi baris sebelum vs sesudah rewrite. Optimasi tidak sah jika hasilnya berbeda!
2. **Ubah 1 hal pada satu waktu**: Jangan menambah 5 index + mengubah `work_mem` + menulis ulang SQL bersamaan lalu bingung mana yang berjasa.
3. **Jalankan beberapa kali (*warm-up*)**: Run ke-1 sering kena *cold cache* (`shared read` tinggi), run ke-2 s.d. ke-5 sudah *warm cache* (`shared hit`). Bandingkan **median** dari beberapa eksekusi yang sebanding.
4. **Catat biaya samping**: Selalu cek ukuran index baru (`pg_size_pretty(pg_relation_size('...'))`) dan dampaknya pada `INSERT`/`UPDATE`.
