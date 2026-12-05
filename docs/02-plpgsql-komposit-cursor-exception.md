# Bab 2 — Tipe Komposit, Cursor Eksplisit, dan Exception Handling

Di Bab 1 kita memakai `FOR ... IN SELECT` yang nyaman untuk iterasi biasa. Pada bab ini kita mempelajari tiga senjata penting PL/pgSQL berikutnya:
1. **Tipe Data Komposit (`CREATE TYPE`)** untuk membungkus beberapa kolom menjadi satu struktur data.
2. **Cursor Eksplisit (`OPEN → FETCH → CLOSE`)** untuk mengontrol pembacaan baris satu per satu secara manual.
3. **Exception Handling & Diagnostic** untuk menangkap error bawaan maupun membuat error bisnis sendiri (`SQLSTATE` kustom).

---

## 1. Tipe Data Komposit (`%TYPE`, `%ROWTYPE`, `CREATE TYPE`)

Ada tiga cara membuat variabel bertipe struktur di PostgreSQL:

| Cara | Bentuk | Kapan Dipakai? |
| :--- | :--- | :--- |
| **`tabel%ROWTYPE`** | Ikut struktur 1 tabel penuh | Saat menarik 1 baris utuh dari tabel (`SELECT * INTO r_mhs FROM mahasiswa ...`) |
| **`RECORD`** | Struktur bebas mengikuti hasil query | Untuk penampung sementara di dalam `LOOP` / `SELECT INTO` |
| **`CREATE TYPE`** | Tipe komposit permanen buatan kita | Saat ingin tipe terstruktur yang konsisten dipakai ulang di banyak blok, fungsi, atau sebagai tipe kembalian |

Pada `00_init_schema.sql`, tipe komposit berikut sudah dibuat (jika belum ada, buat dengan `CREATE TYPE`):

```sql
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

Kamu bisa langsung mendeklarasikan variabel bertipe `rekap_studi` di blok PL/pgSQL dan mengisi propertinya satu per satu (`v_out.nrp := ...;`).

---

## 2. Cursor Eksplisit (`DECLARE → OPEN → FETCH → CLOSE`)

Sebenarnya `FOR r IN SELECT ... LOOP` di Bab 1 sudah menggunakan cursor secara **implisit** (PostgreSQL otomatis membuka, mengambil baris, dan menutupnya). Lalu kapan kita memakai **Cursor Eksplisit**?
- Saat ingin mengecek apakah baris pertama **kosong atau tidak** sebelum masuk loop (misalnya melempar exception jika kosong).
- Saat ingin memisahkan deklarasi query di `DECLARE` dengan parameter berbeda saat `OPEN`.
- Saat memproses dataset raksasa bertahap (`FETCH 100 FROM ...`) agar tidak menumpuk di memori sekaligus.

### Pola Dasar `REFCURSOR` vs Parameterized `CURSOR`

```sql
SET search_path TO kampus, public;

-- Contoh: Parameterized Cursor
DO $$
DECLARE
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
    OPEN c_nilai('23001'); -- Buka cursor dengan argumen NRP
    LOOP
        FETCH c_nilai INTO v_kode, v_nama, v_sks, v_nilai;
        EXIT WHEN NOT FOUND; -- Keluar jika baris sudah habis

        v_total := v_total + v_sks;
        RAISE NOTICE '[%] % | SKS=% | Nilai=%', v_kode, v_nama, v_sks, v_nilai;
    END LOOP;
    CLOSE c_nilai; -- Selalu tutup cursor setelah selesai

    RAISE NOTICE 'Total SKS NRP 23001 = %', v_total;
END $$;
```

> **Catatan Performa (Anti-Pattern Cursor):** Jangan memakai cursor untuk menjumlahkan atau meng-update baris satu per satu jika pekerjaan itu bisa diselesaikan dengan satu query `SUM()` atau `UPDATE ... FROM`. Cursor memaksa eksekusi berjalan **baris demi baris (*row-by-row*)**, yang jauh lebih lambat dibanding **set-based SQL**!

---

## 3. Exception Handling Mendalam

Ketika sebuah perintah gagal di dalam blok `BEGIN`, PostgreSQL membatalkan seluruh perubahan di blok `BEGIN` tersebut (melalui mekanisme *savepoint* internal) lalu melompat ke bagian `EXCEPTION`.

### A. Menangkap Error Bawaan (`no_data_found`, `foreign_key_violation`)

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

> **Jebakan Klasik:** Pada PostgreSQL, `SELECT * INTO r_mhs` **tanpa `STRICT`** **TIDAK** memicu `no_data_found` bila hasilnya kosong (hanya mengisi `r_mhs` dengan `NULL` dan `FOUND = false`). Wajib tambahkan **`INTO STRICT`** jika ingin `no_data_found` terpicu!

### B. Mengambil Detail Error (`GET STACKED DIAGNOSTICS`) & Logging

Saat mengimpor data dan terkena `foreign_key_violation` (`23503`) atau `unique_violation` (`23505`), kita bisa mencatat kode dan pesan error ke tabel `error_log` agar tim data bisa memeriksanya.

```sql
DO $$
DECLARE
    v_state  text;
    v_msg    text;
    v_detail text;
BEGIN
    -- Sengaja insert nilai untuk id_krs yang tidak ada -> memicu FK violation (23503)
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

SELECT * FROM error_log ORDER BY id DESC LIMIT 3;
```

### C. Exception Kustom (`SQLSTATE` Buatan Sendiri)

Untuk aturan bisnis aplikasi (misalnya *"mahasiswa belum punya nilai"* atau *"prodi tidak ditemukan"*), kita bisa melempar error buatan memakai `RAISE EXCEPTION USING ERRCODE = ...`. Gunakan kode 5 karakter yang diawali huruf `P` (misalnya `'P3001'`, `'P3201'`) agar tidak bentrok dengan kode bawaan PostgreSQL.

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

---

## 4. Hands-On Latihan — Rekap Studi (Komposit + Cursor + Custom Exception)

**Tugas:**
1. Gunakan tipe komposit `kampus.rekap_studi(nrp, total_sks, ipk)`.
2. Siapkan blok anonim dengan input `p_nrp` (coba dengan `'23001'` lalu coba lagi dengan `'99999'`), variabel `v_out rekap_studi`, dan cursor berparameter `c_n(x text)`.
3. Buka cursor dan lakukan **`FETCH` pertama**. Jika kosong (`NOT FOUND`), tutup cursor lalu lempar exception kustom `SQLSTATE 'P3201'` dengan pesan `'Belum ada nilai...'`.
4. Jika ada data, lanjutkan loop `FETCH` baris per baris untuk menghitung `total_sks` dan bobot nilai `v_wsum := v_wsum + (v_n * v_sks)`.
5. Hitung IPK skala 0..4: `ROUND(4 * v_wsum / (100 * v_out.total_sks), 2)`.
6. Tangkap `'P3201'` di blok `EXCEPTION` dan tampilkan pesan yang ramah.

### Solusi Referensi

```sql
DO $$
DECLARE
    p_nrp   text := '23001'; -- Ubah jadi '99999' untuk menguji error P3201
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

    -- Proses baris pertama dan seterusnya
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
