# Bab 2 — Tipe Komposit, Cursor Eksplisit, dan Exception Handling

Di Bab 1 kita sudah memakai `FOR r IN SELECT ... LOOP` yang mudah untuk meloop hasil query. Pada bab ini kita membedah tiga konsep inti PL/pgSQL berikutnya secara mendalam—bukan hanya sintaksnya, tetapi **untuk apa, cara membuatnya, dan cara kerjanya di balik layar**:
1. **Tipe Data Komposit (`CREATE TYPE`)**
2. **Cursor Eksplisit (`DECLARE → OPEN → FETCH → CLOSE`)**
3. **Exception Handling & Diagnostic (`SQLSTATE`, `GET STACKED DIAGNOSTICS`)**

---

## 1. Tipe Data Komposit (`CREATE TYPE`)

### Untuk Apa?
Bayangkan kamu ingin menyimpan satu paket data hasil ringkasan studi mahasiswa: `(nrp, total_sks, ipk)`. Kalau cuma 1 variabel kamu butuh `v_nrp`, `v_total_sks`, `v_ipk` secara terpisah. Dengan **Composite Type**, ketiga field itu dibungkus menjadi **satu tipe data baru** (mirip `struct` di C atau `class` sederhana tanpa method) yang bisa dipakai ulang sebagai tipe variabel maupun tipe kembalian `FUNCTION`.

### Cara Membuat & Cara Pakai

**1. Membuat tipe komposit (sebagai objek permanen di schema):**
```sql
-- Di database bdl_uas_lab, tipe ini sudah dibuat oleh 00_init_schema.sql.
-- Blok DO ini mengecek dulu agar tidak error jika tipe sudah ada.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_type t
        JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'kampus' AND t.typname = 'rekap_studi'
    ) THEN
        CREATE TYPE kampus.rekap_studi AS (
            nrp         text,
            total_sks   int,
            ipk         numeric(4,2)
        );
    END IF;
END $$;
```

**2. Cara memakai di dalam PL/pgSQL:**
- Deklarasikan variabel bertipe komposit tersebut: `v_out rekap_studi;`
- Isi field-nya memakai tanda titik: `v_out.nrp := '23001';`
- Baca field-nya memakai tanda titik: `RAISE NOTICE '%', v_out.ipk;`

### Bedanya `%ROWTYPE`, `RECORD`, dan `CREATE TYPE`?
- **`tabel%ROWTYPE`**: Terikat pada **tabel yang sudah ada** (tidak bisa menambah/mengurangi kolom).
- **`RECORD`**: Fleksibel di dalam satu blok, tapi **tidak bisa** dipakai sebagai tipe kembalian spesifik seperti `RETURNS rekap_studi`.
- **`CREATE TYPE`**: Struktur buatan sendiri yang permanen di database dan bisa dipakai lintas fungsi/blok.

---

## 2. Cursor Eksplisit (`DECLARE → OPEN → FETCH → CLOSE`)

### Untuk Apa Cursor Itu?
Saat kamu menjalankan query `SELECT`, database mengembalikan sekumpulan baris sekaligus (*result set*). **Cursor** adalah **"penunjuk baris" (*pointer*)** yang memungkinkan program PL/pgSQL **menelusuri hasil query tersebut secara manual, satu baris per langkah**, sambil membawa status apakah masih ada baris berikutnya atau sudah habis.

**Kapan butuh Cursor Eksplisit (padahal ada `FOR r IN SELECT`)?**
1. Saat kamu ingin **mengecek baris pertama lebih dulu** (`FETCH` 1x di awal): jika kosong langsung lempar error khusus, jika ada lanjutkan loop.
2. Saat kamu ingin **mendeklarasikan query sekali** di `DECLARE` dengan parameter (`CURSOR(p_nrp text)`), lalu membukanya dengan nilai parameter berbeda.
3. Saat memproses data jutaan baris secara bertahap (ambil beberapa baris, proses, ambil lagi) agar RAM tidak langsung penuh.

> **WARNING (Kapan JANGAN Pakai Cursor):** Jangan memakai cursor untuk menjumlahkan angka atau meng-update tabel satu per satu jika pekerjaan itu bisa dilakukan oleh **1 query Set-Based** (`SELECT SUM(...)` atau `UPDATE ... FROM`). Cursor memproses **baris demi baris (*row-by-row*)** yang jauh lebih lambat dibanding set-based SQL!

### Anatomi Sintaks & Cara Membuat Cursor

Ada dua gaya penulisan cursor di PostgreSQL:

#### Gaya 1: Bound Cursor (Query langsung ditulis di `DECLARE`) — *Paling umum*
```text
DECLARE
    nama_cursor CURSOR [(param1 tipe1, ...)] FOR
        SELECT ... WHERE kolom = param1;
BEGIN
    OPEN nama_cursor [(nilai_param1, ...)];   -- 1. Jalankan query & posisikan pointer
    LOOP
        FETCH nama_cursor INTO var1, var2;    -- 2. Tarik 1 baris ke variabel
        EXIT WHEN NOT FOUND;                  -- 3. Berhenti jika baris habis
        -- ... proses var1, var2 ...
    END LOOP;
    CLOSE nama_cursor;                        -- 4. Bebaskan memori cursor
END;
```

#### Gaya 2: `REFCURSOR` (Cursor bebas — query ditulis saat `OPEN`)
```text
DECLARE
    c_data REFCURSOR;
BEGIN
    OPEN c_data FOR SELECT ...;               -- Query ditentukan saat OPEN
    FETCH c_data INTO ...;
    CLOSE c_data;
END;
```

### Cara Kerja di Balik Layar (Langkah demi Langkah)

Bayangkan query mengembalikan 4 baris mata kuliah milik NRP `'23001'`:

```text
  [Sebelum Baris 1]  <── Posisi pointer tepat setelah OPEN c_nilai('23001')
         │
         ├── FETCH #1 ──► Ambil Baris 1 (MK0102), FOUND = true, pointer maju
         ├── FETCH #2 ──► Ambil Baris 2 (MK0103), FOUND = true, pointer maju
         ├── FETCH #3 ──► Ambil Baris 3 (MK0104), FOUND = true, pointer maju
         ├── FETCH #4 ──► Ambil Baris 4 (MK101),  FOUND = true, pointer maju
         └── FETCH #5 ──► Baris habis! NOT FOUND = true -> EXIT LOOP!
```

1. **`OPEN`**: PostgreSQL mengeksekusi query cursor (atau menyiapkan rencana eksekusinya) dan menaruh pointer **tepat sebelum baris pertama** (belum ada data yang masuk ke variabel!).
2. **`FETCH ... INTO ...`**: Menarik **1 baris** pada posisi saat ini ke variabel tujuan, lalu memajukan pointer ke baris berikutnya.
   - Jika berhasil mendapat baris: variabel sistem `FOUND` bernilai `true` (`NOT FOUND` bernilai `false`).
   - Jika baris sudah habis: `FOUND` bernilai `false` (`NOT FOUND` bernilai `true`) → inilah sinyal untuk keluar dengan `EXIT WHEN NOT FOUND;`.
3. **`CLOSE`**: Menutup cursor dan melepas memori kerja di server. *(Di PostgreSQL, cursor otomatis tertutup saat transaksi berakhir, tapi menutupnya secara eksplisit adalah praktik wajib yang rapi.)*

### Contoh Lengkap + Bedah Query + Expected Output

```sql
SET search_path TO kampus, public;

DO $$
DECLARE
    -- Parameterized Cursor: query dikunci di DECLARE, nilai p_nrp dikirim saat OPEN
    c_nilai CURSOR (p_nrp text) FOR
        SELECT mk.kode_mk, mk.nama_mk, mk.sks, n.nilai_angka
        FROM krs k
        JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
        JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
        JOIN nilai n         ON n.id_krs = k.id_krs
        WHERE k.nrp = p_nrp
          AND n.nilai_angka IS NOT NULL
        ORDER BY mk.kode_mk;

    v_kode  text;
    v_nama  text;
    v_sks   int;
    v_nilai numeric(5,2);
    v_total int := 0;
BEGIN
    OPEN c_nilai('23001');
    LOOP
        FETCH c_nilai INTO v_kode, v_nama, v_sks, v_nilai;
        EXIT WHEN NOT FOUND;

        v_total := v_total + v_sks;
        RAISE NOTICE '[%] % | SKS=% | Nilai=%', v_kode, v_nama, v_sks, v_nilai;
    END LOOP;
    CLOSE c_nilai;

    RAISE NOTICE 'Total SKS NRP 23001 = %', v_total;
END $$;
```

**Bedah Query di dalam Cursor:**
- `FROM krs k JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas`: Menghubungkan KRS mahasiswa ke tabel kelas untuk tahu kelas itu mengajarkan `kode_mk` apa.
- `JOIN mata_kuliah mk ON mk.kode_mk = kk.kode_mk`: Dari `kode_mk`, kita mengambil `nama_mk` dan `sks`.
- `JOIN nilai n ON n.id_krs = k.id_krs`: Mengambil angka nilai berdasarkan `id_krs`.
- `FETCH c_nilai INTO v_kode, v_nama, v_sks, v_nilai;`: **Urutan dan jumlah variabel setelah `INTO` harus persis sama** dengan urutan kolom di `SELECT` (`kode_mk, nama_mk, sks, nilai_angka`).

**Expected Output:**
```text
NOTICE:  [MK0102] Pemrograman PL/pgSQL | SKS=2 | Nilai=74.00
NOTICE:  [MK0103] Mata Kuliah 103 | SKS=3 | Nilai=50.00
NOTICE:  [MK0104] Mata Kuliah 104 | SKS=4 | Nilai=87.00
NOTICE:  [MK101] Pemrograman Basis Data | SKS=3 | Nilai=98.00
NOTICE:  Total SKS NRP 23001 = 12
DO
```

---

## 3. Exception Handling Mendalam

### Untuk Apa & Cara Kerjanya
Saat sebuah baris perintah di dalam blok `BEGIN` memicu error, PostgreSQL:
1. **Menghentikan eksekusi** sisa baris di blok `BEGIN` tersebut.
2. **Membatalkan (*rollback*)** perubahan DML apa pun yang sempat dilakukan di dalam blok `BEGIN` itu saja (menggunakan mekanisme *subtransaction/savepoint* internal).
3. Melompat mencari kondisi `WHEN ... THEN` yang cocok di bagian **`EXCEPTION`**.

### A. Daftar Exception Bawaan yang Sering Dipakai

| Nama Kondisi | Kode `SQLSTATE` | Kapan Terjadi? |
| :--- | :---: | :--- |
| `no_data_found` | `P0002` | `SELECT ... INTO STRICT` menghasilkan 0 baris. |
| `too_many_rows` | `P0003` | `SELECT ... INTO STRICT` menghasilkan >1 baris. |
| `unique_violation` | `23505` | `INSERT`/`UPDATE` melanggar `PRIMARY KEY` atau `UNIQUE`. |
| `foreign_key_violation` | `23503` | `INSERT`/`UPDATE` merujuk nilai induk yang tidak ada (atau `DELETE` induk yang masih dipakai). |
| `division_by_zero` | `22012` | Pembagian dengan angka `0`. |
| `OTHERS` | *(semua)* | Menangkap error lain apa pun (taruh paling bawah sebagai jaring pengaman). |

### B. `INTO STRICT` vs `no_data_found`

```sql
DO $$
DECLARE
    r_mhs mahasiswa%ROWTYPE;
    v_nrp text := '99999';
BEGIN
    SELECT * INTO STRICT r_mhs
    FROM mahasiswa
    WHERE nrp = v_nrp;

    RAISE NOTICE 'Nama mahasiswa: %', r_mhs.nama;
EXCEPTION
    WHEN no_data_found THEN
        RAISE NOTICE 'Validasi gagal: NRP % tidak ditemukan.', v_nrp;
END $$;
```

> **Jebakan Klasik:** Jika kamu menulis `SELECT * INTO r_mhs` **tanpa `STRICT`**, saat NRP `'99999'` tidak ada, `no_data_found` **TIDAK akan pernah terpanggil**! Program tetap lanjut ke `RAISE NOTICE` dan mencetak `Nama mahasiswa: <NULL>`.

**Expected Output:**
```text
NOTICE:  Validasi gagal: NRP 99999 tidak ditemukan.
DO
```

### C. Mencatat Detail Error (`GET STACKED DIAGNOSTICS`)

Saat error tertangkap di blok `EXCEPTION`, PostgreSQL menyediakan perintah `GET STACKED DIAGNOSTICS` untuk mengekstrak kode error (`RETURNED_SQLSTATE`), pesan utama (`MESSAGE_TEXT`), dan detail penyebab (`PG_EXCEPTION_DETAIL`) agar bisa disimpan ke tabel `error_log`.

```sql
DO $$
DECLARE
    v_state  text;
    v_msg    text;
    v_detail text;
BEGIN
    -- Sengaja insert ke id_krs yang tidak ada -> memicu FK violation (23503)
    INSERT INTO nilai(id_krs, nilai_angka, status)
    VALUES (999999999, 80, true);
EXCEPTION
    WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS
            v_state  = RETURNED_SQLSTATE,
            v_msg    = MESSAGE_TEXT,
            v_detail = PG_EXCEPTION_DETAIL;

        INSERT INTO error_log(err_state, err_msg, detail)
        VALUES (v_state, v_msg, v_detail);

        RAISE NOTICE 'Error dicatat ke error_log | state=% | msg=%', v_state, v_msg;
END $$;

SELECT err_state, err_msg FROM error_log ORDER BY id DESC LIMIT 1;
```

**Expected Output:**
```text
NOTICE:  Error dicatat ke error_log | state=23503 | msg=insert or update on table "nilai" violates foreign key constraint "nilai_id_krs_fkey"
DO
 err_state |                                      err_msg
-----------+------------------------------------------------------------------------------------
     23503 | insert or update on table "nilai" violates foreign key constraint "nilai_id_krs_fkey"
```

### D. Membuat Exception Kustom (`RAISE EXCEPTION USING ERRCODE = ...`)

Untuk aturan bisnis buatan sendiri (misal *"Prodi tidak ditemukan"* atau *"Mahasiswa belum punya nilai"*), kita bisa melempar error secara sengaja:

```text
RAISE EXCEPTION USING
    ERRCODE = 'P3001',
    MESSAGE = 'Pesan errornya';
```
*(Gunakan 5 karakter huruf/angka diawali huruf `'P'`, misal `'P3001'`, agar tidak bentrok dengan kode bawaan PostgreSQL.)*

```sql
DO $$
DECLARE
    e_invalid_prodi CONSTANT text := 'P3001';
    v_id_prodi      int := 999;
    v_affected      int := 0;
BEGIN
    UPDATE prodi SET nama_prodi = nama_prodi WHERE id_prodi = v_id_prodi;
    GET DIAGNOSTICS v_affected := ROW_COUNT;

    IF v_affected = 0 THEN
        RAISE EXCEPTION USING
            ERRCODE = e_invalid_prodi,
            MESSAGE = format('Prodi dengan ID %s tidak ditemukan', v_id_prodi);
    END IF;
EXCEPTION
    WHEN SQLSTATE 'P3001' THEN
        RAISE NOTICE 'Tertangkap custom exception [P3001]: %', SQLERRM;
END $$;
```

**Expected Output:**
```text
NOTICE:  Tertangkap custom exception [P3001]: Prodi dengan ID 999 tidak ditemukan
DO
```

---

## 4. Hands-On Latihan — Rekap Studi (Komposit + Cursor + Custom Exception)

**Tugas:**
1. Gunakan tipe komposit `rekap_studi(nrp, total_sks, ipk)`.
2. Buka cursor berparameter `c_n(x text)` dan lakukan **`FETCH` pertama**.
3. Jika hasil `FETCH` pertama kosong (`NOT FOUND`), **tutup cursor** lalu lempar custom exception `SQLSTATE 'P3201'`.
4. Jika ada data, loop `FETCH` selanjutnya untuk mengakumulasi `total_sks` dan bobot nilai `v_wsum`, lalu hitung IPK skala 0..4: `ROUND((4 * v_wsum) / (100 * total_sks), 2)`.

```sql
DO $$
DECLARE
    p_nrp   text := '23001'; -- Coba ubah jadi '99999' untuk memicu P3201
    v_out   rekap_studi;
    v_mk    text;
    v_sks   int;
    v_n     numeric(5,2);
    v_wsum  numeric := 0;

    c_n CURSOR (x text) FOR
        SELECT mk.kode_mk, mk.sks, n.nilai_angka
        FROM krs k
        JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
        JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
        JOIN nilai n         ON n.id_krs = k.id_krs
        WHERE k.nrp = x
          AND n.nilai_angka IS NOT NULL
        ORDER BY mk.kode_mk;
BEGIN
    v_out.nrp := p_nrp;
    v_out.total_sks := 0;

    OPEN c_n(p_nrp);
    FETCH c_n INTO v_mk, v_sks, v_n;

    IF NOT FOUND THEN
        CLOSE c_n;
        RAISE EXCEPTION USING
            ERRCODE = 'P3201',
            MESSAGE = format('Belum ada nilai untuk NRP %s', p_nrp);
    END IF;

    -- Perhatikan posisi FETCH di dalam loop:
    -- Baris pertama sudah ada di (v_mk, v_sks, v_n), jadi diproses dulu di awal loop!
    LOOP
        v_out.total_sks := v_out.total_sks + v_sks;
        v_wsum := v_wsum + (v_n * v_sks);

        FETCH c_n INTO v_mk, v_sks, v_n;
        EXIT WHEN NOT FOUND;
    END LOOP;
    CLOSE c_n;

    v_out.ipk := ROUND((4 * v_wsum) / (100 * v_out.total_sks), 2);
    RAISE NOTICE 'Rekap Studi -> NRP: %, Total SKS: %, IPK: %',
        v_out.nrp, v_out.total_sks, v_out.ipk;

EXCEPTION
    WHEN SQLSTATE 'P3201' THEN
        RAISE NOTICE 'Info Akademik: %', SQLERRM;
END $$;
```

**Expected Output:**
- Untuk `p_nrp := '23001'`:
  ```text
  NOTICE:  Rekap Studi -> NRP: 23001, Total SKS: 12, IPK: 3.13
  DO
  ```
- Jika `p_nrp := '99999'`:
  ```text
  NOTICE:  Info Akademik: Belum ada nilai untuk NRP 99999
  DO
  ```

### Pertanyaan Cek Pemahaman
1. Mengapa di latihan di atas `FETCH c_n INTO ...` ditaruh di **akhir** badan `LOOP` (berbeda dengan contoh bagian 2 yang menaruh `FETCH` di **awal** badan `LOOP`)? Apa yang terjadi jika kamu menaruh `FETCH` di awal padahal sebelum `LOOP` sudah ada `FETCH` pertama?
2. Jika suatu saat kita tidak perlu melempar error khusus saat data kosong dan hanya ingin menampilkan IPK seluruh 50.000 mahasiswa, manakah yang lebih cepat: Cursor baris-per-baris atau query `GROUP BY` set-based? Jelaskan alasannya!
