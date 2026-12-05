# Bab 0 — Persiapan Laboratorium & Peta Skema Terpadu

Selamat datang di modul belajar terpadu **Basis Data Lanjut (PostgreSQL)**: **PL/pgSQL, Indexing, dan Optimasi Query**.

Modul ini menyatukan seluruh materi praktikum PL/pgSQL (Bagian 1–5), Indexing, dan Buku Ajar Optimasi Query ke dalam **satu database PostgreSQL yang sama (`bdl_uas_lab`)**. Jadi kamu cukup melakukan setup dan seeding **satu kali saja**, lalu seluruh kode PL/pgSQL, Trigger, eksperimen Index, hingga pengukuran `EXPLAIN (ANALYZE, BUFFERS)` bisa langsung dijalankan di tempat yang sama.

---

## 1. Tujuan Pembelajaran

Setelah menyelesaikan bab ini, kamu diharapkan mampu:
1. Menyiapkan database `bdl_uas_lab` lengkap dengan skema `kampus` dan data sintetis berskala cukup besar (~50.000 mahasiswa, ~250.000 KRS, ~237.000 nilai, dan 300.000 log presensi).
2. Memahami hubungan antar-tabel pada **Unified MiniSIAKAD** dan tabel pendukungnya.
3. Mengembalikan kondisi index ke keadaan awal (*baseline*) kapan pun ingin mengulang eksperimen optimasi.

---

## 2. Langkah Setup Database (1x Saja)

Pastikan **PostgreSQL 15+** (mendukung hingga PostgreSQL 18) sudah berjalan, dan kamu memiliki akses `psql`, pgAdmin, atau DBeaver.

### Langkah 1: Buat Database Baru

Jalankan perintah berikut di terminal / PowerShell dari folder utama proyek ini:

```powershell
psql -U postgres -c "CREATE DATABASE bdl_uas_lab;"
```

*(Jika memakai pgAdmin/DBeaver, buat database bernama `bdl_uas_lab` secara manual.)*

### Langkah 2: Buat Skema & Isi Data (*Seeding*)

```powershell
psql -U postgres -d bdl_uas_lab -f sql/00_init_schema.sql
psql -U postgres -d bdl_uas_lab -f sql/01_seed_data.sql
```

> **TIP:** Skrip `01_seed_data.sql` berjalan sekitar **5–15 detik** tergantung spesifikasi laptop. Di bagian akhir, skrip otomatis menjalankan `VACUUM ANALYZE;` agar statistik query planner langsung akurat dan Visibility Map siap untuk eksperimen `Index Only Scan`.

### Langkah 3: Verifikasi Lingkungan & Jumlah Data

Buka koneksi ke `bdl_uas_lab` lalu jalankan:

```sql
SET search_path TO kampus, public;

SELECT version();
SELECT current_database();

SELECT 'prodi' AS tabel, COUNT(*) AS baris FROM prodi
UNION ALL SELECT 'mahasiswa', COUNT(*) FROM mahasiswa
UNION ALL SELECT 'mata_kuliah', COUNT(*) FROM mata_kuliah
UNION ALL SELECT 'kelas_kuliah', COUNT(*) FROM kelas_kuliah
UNION ALL SELECT 'krs', COUNT(*) FROM krs
UNION ALL SELECT 'nilai', COUNT(*) FROM nilai
UNION ALL SELECT 'presensi_raw', COUNT(*) FROM presensi_raw
UNION ALL SELECT 'barang', COUNT(*) FROM barang;
```

Jika hasilnya mendekati:
- `prodi`: **10**
- `mahasiswa`: **50.004**
- `mata_kuliah`: **203**
- `kelas_kuliah`: **3.000**
- `krs`: **250.023**
- `nilai`: **~237.515**
- `presensi_raw`: **300.000**
- `barang`: **5**

berarti laboratorium PostgreSQL kamu sudah 100% siap!

---

## 3. Peta Skema Terpadu (`kampus`)

Agar tidak bingung saat membaca query di bab-bab berikutnya (atau saat menganalisis soal UAS), pahami struktur tabel berikut:

```
  prodi (id_prodi PK, kode_prodi UNIQUE, nama_prodi, jenjang)
    ▲
    │ id_prodi
  mahasiswa (nrp PK, nama, id_prodi FK, angkatan, status, ipk)
    ▲
    │ nrp
   krs (id_krs PK, nrp FK, id_kelas FK, tanggal_krs, status) ──► kelas_kuliah (id_kelas PK, kode_mk FK, tahun, semester, id_dosen)
    ▲                                                                  │
    │ id_krs                                                           ▼ kode_mk
  nilai (id_nilai PK, id_krs FK, nilai_angka, status)             mata_kuliah (kode_mk PK, nama_mk, sks)
```

### Kelompok Tabel Lainnya di Skema `kampus`

| Kelompok | Tabel | Dipakai Pada Bab |
| :--- | :--- | :--- |
| **Log & Audit** | `error_log`, `import_log`, `audit_log`, `nilai_stmt_log`, `nilai_audit_row` | Bab 2, 3, 4, 5 (Exception & Trigger) |
| **Operasional** | `deadline_krs`, `rekap_nilai_arsip` | Bab 3 (Stored Procedure) |
| **Time-Series & JSONB** | `presensi_raw(id, ts, nrp, id_kelas, device_id, status, extra jsonb, lokasi point)` | Bab 7 (GIN, GiST, BRIN) |
| **Inventaris** | `barang`, `transaksi`, `history_stok` | Bab 5 (Latihan Trigger Sinkronisasi Stok) |
| **Tipe Komposit** | `rekap_studi(nrp text, total_sks int, ipk numeric(4,2))` | Bab 2 (Composite Type) |

> **PENTING UNTUK EKSPERIMEN INDEX:** Secara sengaja, `00_init_schema.sql` **hanya memasang Primary Key** (dan `UNIQUE` pada `prodi.kode_prodi`). Kolom Foreign Key seperti `krs.nrp`, `krs.id_kelas`, dan `nilai.id_krs` **belum diberi index** di awal! Kenapa? Karena di PostgreSQL, *Foreign Key tidak otomatis membuat index pada tabel anak*. Hal ini sengaja dibuat agar di Bab 6–10 kamu bisa menyaksikan langsung `Seq Scan` yang lambat lalu membandingkannya setelah index dibuat.

---

## 4. Cara Mengulang Eksperimen (*Reset Index*)

Jika kamu sudah membuat banyak index selama praktikum dan ingin mengembalikan database ke kondisi *baseline* tanpa harus seeding ulang 300 ribu baris:

```powershell
psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql
```

Skrip ini akan menghapus semua index tambahan dan *extended statistics* buatanmu di skema `kampus`, sambil tetap menjaga Primary Key dan data utuh.

---

## 5. Peta Belajar Menuju UAS

1. **Bab 1–5 (PL/pgSQL)**: Kuasai blok anonim, cursor, exception, procedure, function (terutama `IMMUTABLE`/`STABLE`/`VOLATILE`), dan trigger.
2. **Bab 6–7 (Arsitektur & Indexing)**: Pahami cara membaca `EXPLAIN (ANALYZE, BUFFERS)` dan memilih jenis index yang tepat (`B-Tree`, `Composite`, `Partial`, `Expression`, `Covering/INCLUDE`, `GIN`, `BRIN`).
3. **Bab 8–10 (Optimasi Query & Studi Kasus)**: Pahami *SARGable*, *Keyset Pagination*, `EXISTS` vs `JOIN DISTINCT`, 3 metode `JOIN`, statistik planner, dan pola *N+1* vs *Set-Based*.
4. **Bab 11 (Persiapan UAS Tulis Tangan)**: Latih *mental trace* (menilai query optimal/belum tanpa menyentuh laptop) lewat kerangka 6 langkah dan 20+ soal latihan bergaya ujian.
