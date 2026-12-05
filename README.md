# Modul PostgreSQL — PL/pgSQL, Indexing & Optimasi Query

Catatan dan modul belajar mandiri untuk **Basis Data Lanjut (PostgreSQL)**, disusun dari dasar PL/pgSQL hingga strategi indexing, optimasi query, dan persiapan **UAS tulis tangan**.

## Isi Materi

- **Bagian I — Setup Lab:** Skema terpadu `kampus` dan seeding data (`00`).
- **Bagian II — PL/pgSQL:** Blok anonim, variabel, cursor, exception, stored procedure, function & volatilitas, serta trigger (`01`–`05`).
- **Bagian III–IV — Indexing & Optimasi Query:** Cara membaca `EXPLAIN (ANALYZE, BUFFERS)`, strategi index (`B-Tree`, `GIN`, `GiST`, `BRIN`, `Composite`, `Partial`, `Expression`, `INCLUDE`), query *SARGable*, *Keyset Pagination*, algoritma `JOIN`, statistik, dan 12 studi kasus (`06`–`10`).
- **Bagian V — Persiapan UAS:** Kerangka analisis query tanpa komputer, daftar 15 *red flag*, dan 20+ latihan soal beserta pembahasan (`11`).

## Struktur Folder

- `docs/` — 12 file materi dalam format Markdown (`00` s.d. `11`).
- `sql/` — Skrip inisialisasi skema (`00_init_schema.sql`), seeding data (`01_seed_data.sql`), dan reset index (`02_reset_indexes.sql`).
- `web/` — Web statis pembaca modul (daftar isi, pencarian, *dark/light mode*, pelacak progres).

## Menjalankan Praktikum di PostgreSQL (1x Setup)

```powershell
psql -U postgres -c "CREATE DATABASE bdl_uas_lab;"
psql -U postgres -d bdl_uas_lab -f sql/00_init_schema.sql
psql -U postgres -d bdl_uas_lab -f sql/01_seed_data.sql
```

Untuk mengembalikan index ke kondisi awal sebelum mengulang eksperimen:

```powershell
psql -U postgres -d bdl_uas_lab -f sql/02_reset_indexes.sql
```

## Membaca Modul Secara Lokal

- Jalankan `.\start-web.ps1` di PowerShell, atau
- Buka langsung file `web/index.html` di browser.
