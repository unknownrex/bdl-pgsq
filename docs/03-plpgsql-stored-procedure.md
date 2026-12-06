# Bab 3 — Stored Procedure: Parameter, Transaksi, dan Keamanan

Setelah memahami blok anonim (`DO $$`), sekarang kita membungkus logika ke dalam objek tersimpan permanen di database: **`PROCEDURE`**.

Di PostgreSQL (sejak versi 11+), `PROCEDURE` berbeda dari `FUNCTION`:

- **`PROCEDURE`** cocok untuk **aksi / orkestrasi DML** (mengubah data, memproses batch, menulis log), tidak mengembalikan nilai langsung dengan `RETURN nilai`, dan dipanggil memakai **`CALL nama_procedure(...)`**.
- **`FUNCTION`** cocok untuk **komputasi / mengembalikan nilai atau tabel** (`SELECT nama_function(...)`), dan **tidak boleh** melakukan `COMMIT`/`ROLLBACK` di dalamnya.

> **Analoginya:** `FUNCTION` seperti kalkulator — kamu bertanya, ia menjawab. `PROCEDURE` seperti petugas loket — kamu memberi instruksi, ia melakukan rangkaian tindakan, dan kadang melaporkan hasil lewat parameter `OUT`.

---

## 1. Anatomi `CREATE PROCEDURE` dan Cara Memanggilnya

### Untuk Apa?

Procedure dipakai ketika pekerjaanmu berupa **tindakan**, bukan sekadar perhitungan:

- Menandai kelulusan banyak nilai sekaligus.
- Mengimpor KRS massal dan mencatat baris yang gagal.
- Menutup semester dan mengarsipkan rekap nilai.
- Menulis audit log dengan hak akses khusus.

Procedure juga satu-satunya objek PL/pgSQL yang boleh mengatur transaksi (`COMMIT`/`ROLLBACK`) di tengah proses, sehingga cocok untuk batch besar.

### Anatomi Sintaks & Cara Membuatnya

```text
CREATE OR REPLACE PROCEDURE nama_procedure (
    [IN]  parameter1 tipe [DEFAULT nilai_default],
    [OUT] parameter2 tipe,
    [INOUT] parameter3 tipe [DEFAULT nilai_default]
)
LANGUAGE plpgsql
[SECURITY INVOKER | SECURITY DEFINER]
[SET search_path = skema1, skema2]
AS $$
DECLARE
    -- variabel lokal (opsional)
BEGIN
    -- perintah SQL dan logika prosedural
END;
$$;

-- Memanggil procedure (wajib CALL, bukan SELECT)
CALL nama_procedure(nilai_argumen1, ...);
```

Arti bagian penting:

- **`CREATE OR REPLACE PROCEDURE`**: membuat procedure baru, atau mengganti procedure dengan nama dan tipe parameter yang sama.
- **`IN`**: parameter masukan (default jika mode tidak ditulis).
- **`OUT`**: parameter keluaran; nilainya dikembalikan sebagai kolom saat `CALL`.
- **`INOUT`**: bisa dibaca dan ditulis; nilai awal diberikan pemanggil, nilai akhir dikembalikan.
- **`DEFAULT`**: nilai cadangan jika pemanggil tidak mengirim argumen.
- **`LANGUAGE plpgsql`**: wajib untuk procedure yang ditulis dengan sintaks PL/pgSQL.
- **`SECURITY DEFINER`**: procedure berjalan dengan hak pemiliknya, bukan hak pemanggil (dibahas di bagian 5).
- **`SET search_path`**: mengunci skema pencarian agar aman dari pembajakan objek.
- **`CALL`**: satu-satunya cara memanggil procedure. `SELECT procedure(...)` akan error.

### Cara Kerja di Balik Layar

Saat `CALL set_lulus(1)` dieksekusi, PostgreSQL melakukan kira-kira urutan berikut:

1. **Resolusi nama dan overloading** — PostgreSQL mencari procedure bernama `set_lulus` yang cocok dengan jumlah dan tipe argumen.
2. **Binding parameter** — nilai `1` dimasukkan ke parameter `IN p_id_krs`.
3. **Eksekusi badan procedure** — seluruh perintah di dalam `BEGIN ... END` dijalankan **di dalam transaksi pemanggil**. Procedure tidak membuka transaksi baru sendiri kecuali kamu menulis `COMMIT`/`ROLLBACK`.
4. **Pengembalian hasil** — jika ada parameter `OUT`/`INOUT`, PostgreSQL mengembalikan **satu baris** berisi nilai parameter tersebut. Jika tidak ada, psql hanya menampilkan `CALL`.
5. **Error** — jika terjadi error yang tidak ditangani, seluruh perubahan di dalam procedure dibatalkan (kecuali ada `COMMIT` sebelumnya).

> **Penting:** `CALL` bukan ekspresi. Ia tidak bisa dipakai di dalam `SELECT`, `WHERE`, atau `JOIN`. Itulah sebabnya procedure tidak cocok untuk menggantikan function yang dipakai di query.

### Contoh & Bedah Baris-demi-Baris

**Konteks:** BAAK ingin menandai status kelulusan (`status = true/false`) pada satu entri nilai berdasarkan `id_krs` (lulus jika `nilai_angka >= 60`).

```sql
SET search_path TO kampus, public;

CREATE OR REPLACE PROCEDURE set_lulus(IN p_id_krs bigint)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE nilai
    SET status = (nilai_angka >= 60)
    WHERE id_krs = p_id_krs;
END;
$$;

-- Demonstrasi: buat status sengaja salah dulu, lalu perbaiki dengan procedure.
BEGIN;
UPDATE nilai SET status = false WHERE id_krs = 1;
SELECT id_krs, nilai_angka, status FROM nilai WHERE id_krs = 1;

CALL set_lulus(1);
SELECT id_krs, nilai_angka, status FROM nilai WHERE id_krs = 1;
ROLLBACK;
```

**Bedah:**

- `CREATE OR REPLACE PROCEDURE set_lulus(IN p_id_krs bigint)`: membuat procedure dengan satu parameter masukan bertipe `bigint`.
- `LANGUAGE plpgsql`: menentukan bahasa badan procedure.
- `AS $$ ... $$`: *dollar quoting* agar isi kode tidak bentrok dengan tanda kutip SQL di dalamnya.
- `UPDATE nilai SET status = (nilai_angka >= 60)`: ekspresi pembanding menghasilkan `boolean`; jika `nilai_angka` bernilai `77.00`, hasilnya `true`.
- `WHERE id_krs = p_id_krs`: hanya mengubah baris milik KRS yang diminta.
- `BEGIN; ... ROLLBACK;`: membungkus demonstrasi agar data asli tidak berubah permanen. Ini juga membuktikan procedure berjalan di transaksi pemanggil.

**Expected Output:**

```text
UPDATE 1
 id_krs | nilai_angka | status
--------+-------------+--------
      1 |       77.00 | f
(1 row)

CALL
 id_krs | nilai_angka | status
--------+-------------+--------
      1 |       77.00 | t
(1 row)

ROLLBACK
```

Jika kamu mencoba memanggilnya dengan `SELECT`, PostgreSQL menolak:

```text
ERROR:  set_lulus(integer) is a procedure
LINE 1: SELECT set_lulus(1);
HINT:  To call a procedure, use CALL.
```

---

## 2. Parameter: `DEFAULT`, Named Argument (`=>`), `OUT`, dan `INOUT`

### Untuk Apa?

Parameter membuat procedure fleksibel tanpa harus menulis banyak versi. `DEFAULT` memberi nilai cadangan, *named argument* membuat pemanggilan lebih terbaca, dan `OUT`/`INOUT` membuat procedure bisa “melaporkan” hasil tanpa mengubah dirinya menjadi function.

### Aturan Mode Parameter

| Mode | Arah Nilai | Wajib Diisi Pemanggil? | Muncul di Hasil `CALL`? | Contoh Penggunaan |
| :--- | :--- | :---: | :---: | :--- |
| **`IN`** | Pemanggil → procedure | Ya (kecuali punya `DEFAULT`) | Tidak | `p_id_kelas bigint` |
| **`OUT`** | Procedure → pemanggil | Tidak | **Ya** | `OUT p_total int` |
| **`INOUT`** | Pemanggil ↔ procedure | Ya (boleh `NULL`) | **Ya** | `INOUT p_total int DEFAULT 0` |
| **`DEFAULT`** | Nilai cadangan untuk `IN`/`INOUT` | Tidak | Mengikuti mode | `p_hari int DEFAULT 7` |

Aturan tambahan:

- Setelah parameter pertama yang punya `DEFAULT`, parameter **berikutnya** juga harus punya `DEFAULT` (kecuali parameter `OUT`).
- *Named argument* memakai `=>`, misalnya `CALL set_deadline(p_hari => 14, p_id_kelas => 101)`. Urutannya boleh dibalik.
- Nama parameter sebaiknya diberi awalan `p_` agar tidak bentrok dengan nama kolom di dalam query.

### A. `DEFAULT` + Upsert `ON CONFLICT ... DO UPDATE`

**Konteks:** Menentukan batas waktu pengisian KRS untuk satu kelas. Jika kelas itu sudah punya deadline, perbarui barisnya; jika belum, buat baru.

```sql
CREATE OR REPLACE PROCEDURE set_deadline(
    IN p_id_kelas bigint,
    IN p_hari     int DEFAULT 7
)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO deadline_krs(id_kelas, due_at, creator)
    VALUES (p_id_kelas, now() + make_interval(days => p_hari), current_user)
    ON CONFLICT (id_kelas) DO UPDATE
    SET due_at  = EXCLUDED.due_at,
        creator = EXCLUDED.creator;
END;
$$;
```

**Bedah `ON CONFLICT ... DO UPDATE` (Upsert):**

- `INSERT INTO deadline_krs(...) VALUES (...)`: mencoba memasukkan baris baru.
- `ON CONFLICT (id_kelas)`: jika terjadi bentrok pada kolom `id_kelas` (harus punya `PRIMARY KEY` atau `UNIQUE`), jangan gagal; lanjutkan ke aksi berikutnya.
- `DO UPDATE`: ubah baris lama, bukan membiarkannya.
- `EXCLUDED`: “baris bayangan” yang **gagal di-insert**. Jadi `EXCLUDED.due_at` adalah nilai `due_at` yang tadi kamu coba masukkan. Ini pengganti `VALUES(due_at)` yang tidak bisa ditulis langsung di klausa `DO UPDATE`.
- `now() + make_interval(days => p_hari)`: menambah `p_hari` hari ke waktu sekarang. `make_interval` memakai *named argument* juga.
- `current_user`: user database yang sedang aktif.

**Kenapa tidak `SELECT ... IF FOUND THEN UPDATE ELSE INSERT`?** Pola manual itu punya *race condition*: dua transaksi bisa sama-sama melihat “belum ada”, lalu sama-sama mencoba `INSERT`. Salah satu akan gagal. `ON CONFLICT` menyerahkan penanganan bentrok ke PostgreSQL secara atomik.

**Demonstrasi dan Expected Output:**

```sql
BEGIN;
CALL set_deadline(101);                 -- memakai DEFAULT 7 hari
SELECT id_kelas, creator,
       (due_at::date - CURRENT_DATE) AS selisih_hari
FROM deadline_krs WHERE id_kelas = 101;

CALL set_deadline(p_hari => 14, p_id_kelas => 101);  -- named argument
SELECT id_kelas, creator,
       (due_at::date - CURRENT_DATE) AS selisih_hari
FROM deadline_krs WHERE id_kelas = 101;
ROLLBACK;
```

```text
CALL
 id_kelas | creator  | selisih_hari
----------+----------+--------------
      101 | postgres |            7
(1 row)

CALL
 id_kelas | creator  | selisih_hari
----------+----------+--------------
      101 | postgres |           14
(1 row)

ROLLBACK
```

> **Catatan:** `due_at` adalah `timestamptz` yang bergantung pada waktu eksekusi. Karena itu Expected Output menampilkan **selisih hari**, bukan timestamp mentah, agar bisa dicocokkan kapan pun.

### B. `INOUT` untuk Mengembalikan Ringkasan

`PROCEDURE` tidak punya `RETURNS`, tetapi parameter `INOUT` bisa mengembalikan nilai. Saat `CALL`, PostgreSQL menampilkan satu baris hasil berisi parameter `OUT`/`INOUT`.

```sql
CREATE OR REPLACE PROCEDURE recalc_ipk(
    IN    p_nrp       text,
    INOUT p_total_sks int DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_wsum numeric := 0;
BEGIN
    SELECT
        COALESCE(SUM(mk.sks), 0),
        COALESCE(SUM(mk.sks * n.nilai_angka), 0)
    INTO p_total_sks, v_wsum
    FROM krs k
    JOIN nilai n         ON n.id_krs = k.id_krs
    JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    WHERE k.nrp = p_nrp
      AND n.nilai_angka IS NOT NULL;

    UPDATE mahasiswa
    SET ipk = CASE
                  WHEN p_total_sks > 0
                      THEN ROUND((4 * v_wsum) / (100 * p_total_sks), 2)
                  ELSE NULL
              END
    WHERE nrp = p_nrp;
END;
$$;
```

**Bedah:**

- `INOUT p_total_sks int DEFAULT 0`: nilai awal `0` dipakai jika pemanggil mengirim `NULL`? **Tidak.** `DEFAULT` hanya berlaku jika argumen **tidak dikirim**. Jika pemanggil mengirim `NULL`, parameternya tetap `NULL`. Karena itu contoh memanggil `CALL recalc_ipk('23003', NULL)` dan di dalam procedure `SELECT ... INTO p_total_sks` mengganti `NULL` dengan hasil agregat.
- `SELECT ... INTO p_total_sks, v_wsum`: dua kolom hasil dimasukkan berurutan ke dua variabel. `COALESCE(..., 0)` mencegah `NULL` saat mahasiswa belum punya nilai.
- `ROUND((4 * v_wsum) / (100 * p_total_sks), 2)`: rumus IPK skala 4. Jika `p_total_sks = 0`, bagian `CASE` mengembalikan `NULL` agar tidak terjadi pembagian nol.
- `UPDATE mahasiswa SET ipk = ... WHERE nrp = p_nrp`: menyimpan hasil perhitungan ke kolom `ipk`.

**Demonstrasi dan Expected Output:**

```sql
BEGIN;
CALL recalc_ipk('23003', NULL);
SELECT nrp, ipk FROM mahasiswa WHERE nrp = '23003';
ROLLBACK;
```

```text
 p_total_sks
-------------
           3
(1 row)

CALL
  nrp  | ipk
-------+------
 23003 | 3.04
(1 row)

ROLLBACK
```

> **Tips menghindari ambiguitas:** Di dalam procedure, nama parameter bisa bentrok dengan nama kolom. Awalan `p_` (dan variabel lokal `v_`) membuat maksud kode jelas. Jika terpaksa, PostgreSQL menyediakan `#variable_conflict use_column`/`use_variable`, tetapi menamai variabel dengan rapi jauh lebih mudah dibaca.

---

## 3. Orkestrasi DML Batch + Penanganan Gagal per Baris

### Untuk Apa?

Saat mengimpor data massal, satu baris bermasalah tidak boleh menggagalkan seluruh batch. Kita ingin:

- Baris valid tetap masuk.
- Baris gagal dicatat ke tabel log (`import_log`) beserta `SQLSTATE` dan pesannya.
- Proses lanjut ke baris berikutnya.

### Anatomi: Loop + Sub-blok `EXCEPTION`

```text
FOREACH variabel IN ARRAY array_parameter LOOP
    BEGIN
        -- perintah yang mungkin gagal
    EXCEPTION
        WHEN kondisi_error THEN
            -- catat error, lalu lanjut
    END;
END LOOP;
```

Setiap `BEGIN ... EXCEPTION ... END` di dalam loop adalah **subtransaksi** (secara internal memakai *savepoint*). Jika terjadi error, hanya perubahan di sub-blok itu yang dibatalkan; iterasi sebelumnya yang sudah sukses tetap ada.

### Persiapan: Unique Constraint untuk Menguji Duplikat

Procedure batch ingin menangkap pelanggaran unik `(nrp, id_kelas)`. Karena itu constraint-nya harus ada:

```sql
ALTER TABLE kampus.krs
    DROP CONSTRAINT IF EXISTS uq_krs_nrp_kelas;
ALTER TABLE kampus.krs
    ADD CONSTRAINT uq_krs_nrp_kelas UNIQUE (nrp, id_kelas);
```

`UNIQUE` otomatis membuat B-Tree unik pada `(nrp, id_kelas)`. Index ini juga bisa mempercepat pencarian pasangan KRS. Saat mengulang eksperimen indexing, `sql/02_reset_indexes.sql` akan menghapus constraint ini.

### Procedure Batch

```sql
CREATE OR REPLACE PROCEDURE daftar_krs_batch(
    IN p_id_kelas   bigint,
    IN p_daftar_nrp text[]
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_nrp text;
BEGIN
    FOREACH v_nrp IN ARRAY p_daftar_nrp LOOP
        BEGIN
            INSERT INTO krs(nrp, id_kelas, tanggal_krs, status)
            VALUES (v_nrp, p_id_kelas, CURRENT_DATE, 'AKTIF');
        EXCEPTION
            WHEN unique_violation OR foreign_key_violation THEN
                INSERT INTO import_log(nrp, id_kelas, err_state, err_msg)
                VALUES (v_nrp, p_id_kelas, SQLSTATE, SQLERRM);
        END;
    END LOOP;
END;
$$;
```

**Bedah:**

- `FOREACH v_nrp IN ARRAY p_daftar_nrp`: mengambil satu elemen array per iterasi.
- `INSERT INTO krs(...)`: mencoba mendaftarkan mahasiswa ke kelas.
- `EXCEPTION WHEN unique_violation OR foreign_key_violation`: menangkap dua jenis error yang paling mungkin terjadi saat impor.
- `SQLSTATE`: kode error lima karakter, misalnya `23505` (unique violation) atau `23503` (foreign key violation).
- `SQLERRM`: pesan error yang bisa dibaca manusia.
- `INSERT INTO import_log(...)`: mencatat kegagalan. Karena berada di blok `EXCEPTION`, insert log ini **tidak ikut dibatalkan** oleh error sebelumnya.
- Jika `INSERT` berhasil, tidak ada log yang ditulis; loop lanjut.

### Demonstrasi dan Expected Output

```sql
BEGIN;
TRUNCATE kampus.import_log RESTART IDENTITY;

CALL daftar_krs_batch(101, ARRAY['23001', '99999', '2300010']);

SELECT nrp, id_kelas, err_state, err_msg
FROM import_log
ORDER BY id;

SELECT COUNT(*) AS total_import_log FROM import_log;
ROLLBACK;
```

```text
CALL
  nrp  | id_kelas | err_state |                                    err_msg
-------+----------+-----------+--------------------------------------------------------------------------------
 23001 |      101 | 23505     | duplicate key value violates unique constraint "uq_krs_nrp_kelas"
 99999 |      101 | 23503     | insert or update on table "krs" violates foreign key constraint "krs_nrp_fkey"
(2 rows)

 total_import_log
------------------
                2
(1 row)
```

**Mengapa hanya 2 error dari 3 NRP?**

- `'23001'` **sudah** terdaftar di kelas 101 → `unique_violation` (`23505`).
- `'99999'` **tidak ada** di tabel `mahasiswa` → `foreign_key_violation` (`23503`).
- `'2300010'` **ada** di `mahasiswa` dan belum terdaftar di kelas 101 → insert berhasil, sehingga tidak masuk `import_log`.

> **Prasyarat output:** Dua error di atas muncul karena constraint `uq_krs_nrp_kelas` dari bagian “Persiapan” sudah aktif. Jika constraint belum dibuat, `'23001'` akan ikut ter-insert dan hanya `'99999'` yang tercatat.

> **Peringatan performa:** Setiap iterasi dengan blok `EXCEPTION` membuat subtransaksi. Untuk 100 baris masih aman; untuk 100.000 baris, biaya transaksi ID (*XID*) dan savepoint bisa sangat mahal. Untuk batch raksasa, gunakan pendekatan set-based:

```sql
-- Alternatif set-based: validasi dulu, lalu insert sekaligus.
INSERT INTO krs(nrp, id_kelas, tanggal_krs, status)
SELECT v.nrp, 101, CURRENT_DATE, 'AKTIF'
FROM unnest(ARRAY['23001','99999','2300010']) AS v(nrp)
WHERE EXISTS (SELECT 1 FROM mahasiswa m WHERE m.nrp = v.nrp)
ON CONFLICT (nrp, id_kelas) DO NOTHING;
```

Dengan cara ini, satu statement menangani semua baris; baris yang tidak punya induk otomatis tersaring oleh `WHERE EXISTS`, dan duplikat diabaikan oleh `ON CONFLICT ... DO NOTHING`.

---

## 4. Kontrol Transaksi pada `PROCEDURE`

### Untuk Apa?

Batch besar kadang perlu menyimpan progres per 1.000 baris agar tidak kehilangan semuanya jika proses di tengah gagal. Hanya `PROCEDURE` (bukan `FUNCTION`) yang boleh menjalankan `COMMIT`/`ROLLBACK` di tengah badan kode.

### Aturan Emas

| Konteks Pemanggilan | Boleh `COMMIT`/`ROLLBACK` di dalam Procedure? | Alasan |
| :--- | :---: | :--- |
| Dipanggil langsung tanpa `BEGIN` eksplisit | **Boleh** | Setiap statement punya transaksi implisit sendiri; procedure boleh menutupnya. |
| Dipanggil di dalam `BEGIN; ... COMMIT;` pemanggil | **Tidak** | Transaksi dikendalikan pemanggil. PostgreSQL melempar `invalid transaction termination`. |
| Berada di dalam blok `BEGIN ... EXCEPTION ... END` | **Tidak** | Subtransaksi/savepoint tidak boleh di-`COMMIT` di tengah blok penanganan error. |
| Di dalam `FUNCTION` | **Tidak pernah** | Function harus komposabel di dalam query; transaksi dikelola pemanggil. |

### Bukti Error

```sql
BEGIN;
CREATE OR REPLACE PROCEDURE demo_commit()
LANGUAGE plpgsql
AS $$
BEGIN
    COMMIT;
END;
$$;

CALL demo_commit();
ROLLBACK;
```

```text
CREATE PROCEDURE
ERROR:  invalid transaction termination
CONTEXT:  PL/pgSQL function demo_commit() line 3 at COMMIT
ROLLBACK
```

### Contoh Aman: `close_semester` Set-Based

**Konteks:** Mengarsipkan rekap nilai satu semester ke `rekap_nilai_arsip`. Proses ini **tidak** memakai loop; satu `INSERT ... SELECT ... GROUP BY` sudah cukup.

```sql
CREATE OR REPLACE PROCEDURE close_semester(
    IN p_tahun    int,
    IN p_semester int
)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO rekap_nilai_arsip(tahun, semester, nrp, total_sks, ipk)
    SELECT
        kk.tahun,
        kk.semester,
        k.nrp,
        COALESCE(SUM(mk.sks), 0) AS total_sks,
        ROUND((4 * SUM(mk.sks * n.nilai_angka))
              / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk
    FROM kelas_kuliah kk
    JOIN krs k           ON k.id_kelas = kk.id_kelas
    JOIN nilai n         ON n.id_krs = k.id_krs
    JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
    WHERE kk.tahun = p_tahun
      AND kk.semester = p_semester
      AND n.nilai_angka IS NOT NULL
    GROUP BY kk.tahun, kk.semester, k.nrp;
END;
$$;
```

**Bedah query:**

- `JOIN kelas_kuliah kk`: menentukan kelas yang termasuk tahun/semester yang diminta.
- `JOIN krs k`: mengambil mahasiswa yang mengambil kelas tersebut.
- `JOIN nilai n`: hanya KRS yang sudah punya nilai.
- `JOIN mata_kuliah mk`: mengambil bobot `sks` untuk menghitung IPK.
- `SUM(mk.sks)`: total SKS semester itu.
- `SUM(mk.sks * n.nilai_angka)`: jumlah SKS tertimbang nilai.
- `ROUND((4 * ...) / (100 * ...), 2)`: IPK skala 4.
- `NULLIF(100 * SUM(mk.sks), 0)`: mencegah pembagian nol jika total SKS 0.
- `GROUP BY kk.tahun, kk.semester, k.nrp`: satu baris rekap per mahasiswa per semester.

> **Catatan kritis:** Versi lama contoh ini memakai `MAX(m.ipk)` (IPK keseluruhan yang tersimpan di tabel `mahasiswa`). Itu keliru untuk arsip semester: IPK semester seharusnya dihitung dari nilai semester tersebut. Versi di atas menghitung langsung dari `nilai`, sehingga tidak bergantung pada kolom `ipk` yang mungkin belum diperbarui. Jika kamu masih memakai versi lama, contoh `23001` akan menampilkan `3.13` (IPK keseluruhan), bukan `3.92` (IPK semester 2025/1).

**Demonstrasi dan Expected Output:**

```sql
BEGIN;
TRUNCATE kampus.rekap_nilai_arsip RESTART IDENTITY;
CALL close_semester(2025, 1);

SELECT COUNT(*) AS total_arsip FROM rekap_nilai_arsip;
SELECT tahun, semester, nrp, total_sks, ipk
FROM rekap_nilai_arsip
WHERE nrp = '23001';
ROLLBACK;
```

```text
CALL
 total_arsip
-------------
       31052
(1 row)

 tahun | semester |  nrp  | total_sks | ipk
-------+----------+-------+-----------+------
  2025 |        1 | 23001 |         3 | 3.92
(1 row)

ROLLBACK
```

> **Idempotensi:** `rekap_nilai_arsip` tidak punya constraint unik `(tahun, semester, nrp)`. Memanggil `close_semester(2025,1)` dua kali akan menggandakan 31.052 baris. Untuk produksi, tambahkan `UNIQUE (tahun, semester, nrp)` lalu gunakan `ON CONFLICT ... DO UPDATE`, atau hapus dulu arsip semester tersebut sebelum mengisi ulang.

---

## 5. Keamanan: `SECURITY DEFINER` vs `SECURITY INVOKER`

### Untuk Apa?

Secara default, procedure/function berjalan sebagai **`SECURITY INVOKER`**: memakai hak akses user yang memanggil. Kadang user biasa tidak boleh mengakses langsung tabel `audit_log`, tetapi aplikasi tetap harus bisa mencatat log melalui procedure khusus.

**`SECURITY DEFINER`** membuat procedure berjalan dengan hak akses **pemilik** procedure. Pemanggil cukup punya izin `EXECUTE` pada procedure, tanpa perlu izin langsung ke tabel.

### Cara Kerja di Balik Layar

- `session_user`: user yang login ke database.
- `current_user`: user efektif yang dipakai untuk mengecek izin. Pada `SECURITY DEFINER`, `current_user` berubah menjadi pemilik procedure.
- `SET search_path = kampus, pg_temp`: mengunci urutan pencarian skema. Tanpa ini, penyerang bisa membuat tabel/function palsu di skema yang lebih awal di `search_path` dan membajak eksekusi.
- Letakkan `pg_temp` di **akhir**. Jika `pg_temp` berada di depan, objek sementara milik penyerang bisa “menutupi” objek asli.

### Contoh Aman

```sql
CREATE OR REPLACE PROCEDURE tulis_log(p_text text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kampus, pg_temp
AS $$
BEGIN
    INSERT INTO kampus.audit_log(msg) VALUES (p_text);
END;
$$;

GRANT USAGE ON SCHEMA kampus TO admin_role;
GRANT INSERT, SELECT ON kampus.audit_log TO admin_role;
GRANT USAGE, SELECT ON SEQUENCE kampus.audit_log_id_seq TO admin_role;
ALTER PROCEDURE tulis_log(text) OWNER TO admin_role;
REVOKE ALL ON kampus.audit_log FROM PUBLIC;

CALL tulis_log('Pengujian audit keamanan');
SELECT msg FROM audit_log ORDER BY id DESC LIMIT 1;
```

**Expected Output:**

```text
CALL
           msg
--------------------------
 Pengujian audit keamanan
(1 row)
```

**Bedah:**

- `SECURITY DEFINER`: procedure berjalan sebagai `admin_role` (pemiliknya).
- `SET search_path = kampus, pg_temp`: memastikan `audit_log` selalu mengarah ke `kampus.audit_log`, bukan tabel lain di skema yang bisa ditanam penyerang.
- `GRANT INSERT, SELECT ON kampus.audit_log TO admin_role`: memberi hak kepada pemilik procedure untuk menulis dan membaca log.
- `GRANT USAGE, SELECT ON SEQUENCE ...`: memberi hak memakai sequence `id` (diperlukan untuk `INSERT` ke kolom `serial`/`bigserial`).
- `ALTER PROCEDURE ... OWNER TO admin_role`: mengalihkan kepemilikan agar `SECURITY DEFINER` memakai hak `admin_role`.
- `REVOKE ALL ON kampus.audit_log FROM PUBLIC`: menutup akses langsung dari user umum.

> **Peringatan:** Jika `admin_role` belum ada atau kamu tidak punya hak `CREATEROLE`, bagian `ALTER ... OWNER` bisa gagal. `sql/00_init_schema.sql` sudah mencoba membuat role ini; jika gagal, ia hanya memberi `NOTICE` dan melewatinya. Untuk latihan, jalankan sebagai `postgres` atau sesuaikan nama role.

---

## 6. Bedah Query Procedure Penting

### A. `drop_krs_safely` — Hapus dengan Laporan

```sql
CREATE OR REPLACE PROCEDURE drop_krs_safely(
    IN p_id_kelas bigint,
    IN p_nrp      text
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_deleted int;
BEGIN
    DELETE FROM nilai n
    USING krs k
    WHERE n.id_krs = k.id_krs
      AND k.id_kelas = p_id_kelas
      AND k.nrp = p_nrp;

    DELETE FROM krs
    WHERE id_kelas = p_id_kelas
      AND nrp = p_nrp;

    GET DIAGNOSTICS v_deleted := ROW_COUNT;

    IF v_deleted = 0 THEN
        RAISE NOTICE 'Tidak ada KRS ditemukan untuk NRP % di kelas %.',
            p_nrp, p_id_kelas;
    ELSE
        RAISE NOTICE 'Berhasil menghapus % entri KRS untuk NRP % di kelas %.',
            v_deleted, p_nrp, p_id_kelas;
    END IF;
END;
$$;
```

**Bedah:**

- `DELETE FROM nilai n USING krs k`: menghapus nilai milik KRS tersebut. Sebenarnya `nilai.id_krs` sudah `ON DELETE CASCADE`, jadi langkah ini opsional; namun menuliskannya eksplisit membuat alur mudah dipahami.
- `DELETE FROM krs ...`: menghapus entri KRS.
- `GET DIAGNOSTICS v_deleted := ROW_COUNT`: mengambil jumlah baris yang terhapus oleh **perintah terakhir** (yaitu `DELETE FROM krs`), bukan total kedua `DELETE`.
- `IF v_deleted = 0`: memberi pesan informatif jika tidak ada yang terhapus. Tanpa ini, user tidak tahu apakah operasi berhasil.

**Demonstrasi dan Expected Output:**

```sql
BEGIN;
CALL drop_krs_safely(101, '23003');  -- ada
CALL drop_krs_safely(101, '99999');  -- tidak ada
ROLLBACK;
```

```text
NOTICE:  Berhasil menghapus 1 entri KRS untuk NRP 23003 di kelas 101.
CALL
NOTICE:  Tidak ada KRS ditemukan untuk NRP 99999 di kelas 101.
CALL
ROLLBACK
```

### B. `recalc_ipk_all` — Update Massal Set-Based

```sql
CREATE OR REPLACE PROCEDURE recalc_ipk_all()
LANGUAGE plpgsql
AS $$
DECLARE
    v_updated int;
BEGIN
    UPDATE mahasiswa m
    SET ipk = sub.ipk_baru
    FROM (
        SELECT
            k.nrp,
            ROUND((4 * SUM(mk.sks * n.nilai_angka))
                  / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk_baru
        FROM krs k
        JOIN nilai n         ON n.id_krs = k.id_krs
        JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
        JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
        WHERE n.nilai_angka IS NOT NULL
        GROUP BY k.nrp
    ) sub
    WHERE m.nrp = sub.nrp;

    GET DIAGNOSTICS v_updated := ROW_COUNT;
    RAISE NOTICE 'IPK berhasil diperbarui untuk % mahasiswa (set-based).', v_updated;
END;
$$;
```

**Bedah:**

- Subquery `sub` menghitung IPK baru per `nrp` dalam **satu kali** pemrosesan set.
- `UPDATE mahasiswa m SET ipk = sub.ipk_baru FROM sub WHERE m.nrp = sub.nrp`: mencocokkan hasil agregat ke tabel tujuan.
- `GET DIAGNOSTICS v_updated := ROW_COUNT`: jumlah mahasiswa yang benar-benar diperbarui.
- Ini **bukan** loop `FOR r IN SELECT ... CALL recalc_ipk(...)`, yang akan menjalankan 50.000 query terpisah.

**Expected Output:**

```text
NOTICE:  IPK berhasil diperbarui untuk 47504 mahasiswa (set-based).
CALL
```

> **Catatan:** Jumlah 47.504 berasal dari data seed saat ini (mahasiswa yang punya minimal satu nilai). Jumlah bisa berbeda jika data berubah.

---

## 7. Hands-On Latihan

Kerjakan latihan berikut pada database `bdl_uas_lab`. Gunakan `BEGIN; ... ROLLBACK;` saat mencoba agar data tidak permanen berubah.

1. **`drop_krs_safely(p_id_kelas bigint, p_nrp text)`**
   Hapus KRS milik `p_nrp` pada `p_id_kelas`. Jika tidak ada baris terhapus (`ROW_COUNT = 0`), tampilkan `RAISE NOTICE`. Jika ada, tampilkan jumlah baris yang terhapus.

2. **`recalc_ipk_all()` (wajib set-based!)**
   Hitung ulang dan perbarui kolom `ipk` untuk seluruh mahasiswa yang punya nilai. Jangan memakai loop yang memanggil `recalc_ipk` per mahasiswa.

3. **`arsipkan_lulus(p_angkatan int)`**
   Salin mahasiswa berstatus `'LULUS'` pada angkatan tertentu ke tabel `audit_log(msg)` dalam satu perintah `INSERT INTO ... SELECT ...` (tanpa cursor/loop).

### Solusi Referensi

```sql
-- 1. drop_krs_safely
CREATE OR REPLACE PROCEDURE drop_krs_safely(
    IN p_id_kelas bigint,
    IN p_nrp      text
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_deleted int;
BEGIN
    DELETE FROM nilai n
    USING krs k
    WHERE n.id_krs = k.id_krs
      AND k.id_kelas = p_id_kelas
      AND k.nrp = p_nrp;

    DELETE FROM krs
    WHERE id_kelas = p_id_kelas
      AND nrp = p_nrp;

    GET DIAGNOSTICS v_deleted := ROW_COUNT;

    IF v_deleted = 0 THEN
        RAISE NOTICE 'Tidak ada KRS ditemukan untuk NRP % di kelas %.',
            p_nrp, p_id_kelas;
    ELSE
        RAISE NOTICE 'Berhasil menghapus % entri KRS untuk NRP % di kelas %.',
            v_deleted, p_nrp, p_id_kelas;
    END IF;
END;
$$;

-- 2. recalc_ipk_all (set-based)
CREATE OR REPLACE PROCEDURE recalc_ipk_all()
LANGUAGE plpgsql
AS $$
DECLARE
    v_updated int;
BEGIN
    UPDATE mahasiswa m
    SET ipk = sub.ipk_baru
    FROM (
        SELECT
            k.nrp,
            ROUND((4 * SUM(mk.sks * n.nilai_angka))
                  / NULLIF(100 * SUM(mk.sks), 0), 2) AS ipk_baru
        FROM krs k
        JOIN nilai n         ON n.id_krs = k.id_krs
        JOIN kelas_kuliah kk ON kk.id_kelas = k.id_kelas
        JOIN mata_kuliah mk  ON mk.kode_mk = kk.kode_mk
        WHERE n.nilai_angka IS NOT NULL
        GROUP BY k.nrp
    ) sub
    WHERE m.nrp = sub.nrp;

    GET DIAGNOSTICS v_updated := ROW_COUNT;
    RAISE NOTICE 'IPK berhasil diperbarui untuk % mahasiswa (set-based).', v_updated;
END;
$$;

-- 3. arsipkan_lulus
CREATE OR REPLACE PROCEDURE arsipkan_lulus(p_angkatan int)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO audit_log(msg)
    SELECT format('LULUS: %s | %s | angkatan %s',
                  m.nrp, m.nama, m.angkatan)
    FROM mahasiswa m
    WHERE m.status = 'LULUS'
      AND m.angkatan = p_angkatan;
END;
$$;
```

### Pertanyaan Cek Pemahaman

1. Mengapa `SELECT set_lulus(1)` gagal, sedangkan `CALL set_lulus(1)` berhasil? Apa perbedaan mendasar antara procedure dan function dilihat dari cara pemanggilannya?
2. Apa yang terjadi jika sebuah procedure yang berisi `COMMIT;` dipanggil di dalam `BEGIN; ... ROLLBACK;` milik pemanggil? Sebutkan pesan error-nya dan jelaskan alasannya.
3. Mengapa blok `BEGIN ... EXCEPTION ... END` di dalam loop batch bisa memperlambat impor 100.000 baris? Jelaskan kaitannya dengan *subtransaction* dan *XID*.
4. Pada `SECURITY DEFINER`, mengapa `SET search_path = kampus, pg_temp` wajib ditulis? Apa yang bisa terjadi jika `pg_temp` diletakkan di urutan pertama?
5. Apa bedanya `GET DIAGNOSTICS v := ROW_COUNT` setelah dua perintah `DELETE` berturut-turut? Baris mana yang dihitung?
