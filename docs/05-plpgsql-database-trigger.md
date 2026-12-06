# Bab 5 — Database Trigger: Row, Statement, Transition Tables & Audit

**Trigger** adalah fungsi khusus (`RETURNS trigger`) yang otomatis dijalankan oleh PostgreSQL ketika sebuah tabel mengalami peristiwa DML (`INSERT`, `UPDATE`, `DELETE`, atau `TRUNCATE`).

Trigger sangat berguna, tetapi seperti pisau bermata dua: kalau dipakai sembarangan untuk hal yang sebenarnya bisa ditangani oleh `CHECK` atau `FOREIGN KEY`, performa operasi tulis (*write*) akan melambat dan perilaku database jadi sulit dilacak (*hidden side-effect*).

---

## 1. Anatomi Trigger: Dua Langkah yang Sering Tertukar

### Untuk Apa?

Trigger dipakai saat aturan bisnis tidak cukup dinyatakan dengan constraint biasa:

- Menormalisasi nilai sebelum disimpan (`BEFORE ROW`).
- Mencatat audit siapa mengubah apa (`AFTER ROW`).
- Menghitung rekap per statement (`AFTER STATEMENT`).
- Menyinkronkan stok antar tabel (`BEFORE/AFTER ROW`).

### Langkah 1: Membuat Fungsi Trigger

Fungsi trigger **bukan** function biasa. Ia wajib `RETURNS trigger` dan mengembalikan nilai tertentu.

```text
CREATE OR REPLACE FUNCTION nama_fungsi_trigger()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- Gunakan NEW / OLD / TG_OP sesuai event
    RETURN NEW;  -- atau OLD / NULL, tergantung timing & event
END;
$$;
```

Variabel khusus di dalam fungsi trigger:

| Variabel | Arti |
| :--- | :--- |
| **`NEW`** | Baris baru (tersedia pada `INSERT`/`UPDATE`). Pada `DELETE`, `NEW` tidak tersedia. |
| **`OLD`** | Baris lama (tersedia pada `UPDATE`/`DELETE`). Pada `INSERT`, `OLD` tidak tersedia. |
| **`TG_OP`** | Nama event: `'INSERT'`, `'UPDATE'`, `'DELETE'`, atau `'TRUNCATE'`. |
| **`TG_TABLE_NAME`** | Nama tabel yang memicu trigger. |
| **`TG_WHEN`** | `'BEFORE'`, `'AFTER'`, atau `'INSTEAD OF'`. |
| **`TG_LEVEL`** | `'ROW'` atau `'STATEMENT'`. |

### Langkah 2: Menempelkan Trigger ke Tabel

```text
CREATE TRIGGER nama_trigger
{BEFORE | AFTER | INSTEAD OF} {INSERT | UPDATE | DELETE | TRUNCATE}
ON nama_tabel
[REFERENCING {OLD TABLE AS ... | NEW TABLE AS ...}]
FOR EACH {ROW | STATEMENT}
[WHEN (kondisi)]
EXECUTE FUNCTION nama_fungsi_trigger();
```

Arti bagian penting:

- **`BEFORE`**: jalan sebelum baris ditulis. Bisa mengubah `NEW` atau membatalkan operasi dengan `RETURN NULL`.
- **`AFTER`**: jalan setelah baris ditulis dan constraint lolos. Cocok untuk audit dan sinkronisasi.
- **`INSTEAD OF`**: khusus `VIEW`, agar view bisa menerima DML.
- **`FOR EACH ROW`**: satu eksekusi per baris; `NEW`/`OLD` tersedia.
- **`FOR EACH STATEMENT`**: satu eksekusi per perintah SQL, berapa pun barisnya; `NEW`/`OLD` tidak tersedia, tetapi transition table bisa dipakai.
- **`WHEN (kondisi)`**: trigger hanya jalan jika kondisi benar. Contoh: `WHEN (OLD.nilai_angka IS DISTINCT FROM NEW.nilai_angka)`.
- **`REFERENCING`**: memberi nama transition table untuk `AFTER ... FOR EACH STATEMENT`.
- **`EXECUTE FUNCTION`**: memanggil fungsi trigger yang sudah dibuat.

### Jebakan: Dua Langkah, Bukan Satu

Pemula sering menulis:

```sql
-- SALAH: CREATE TRIGGER tidak bisa langsung berisi badan PL/pgSQL
CREATE TRIGGER trg_contoh
BEFORE INSERT ON nilai
FOR EACH ROW
BEGIN
    NEW.status := true;
END;
```

Yang benar: buat fungsi `RETURNS trigger` dulu, lalu `CREATE TRIGGER ... EXECUTE FUNCTION ...`.

---

## 2. Mental Model: Urutan Firing dan Aturan `RETURN`

### Urutan Eksekusi

Untuk satu perintah `UPDATE` pada tabel dengan trigger `BEFORE ROW` dan `AFTER ROW`:

```text
1. BEFORE STATEMENT trigger (jika ada)
2. Untuk setiap baris:
   a. BEFORE ROW trigger  -> boleh mengubah NEW
   b. Constraint diperiksa (CHECK, UNIQUE, FOREIGN KEY, ...)
   c. Baris ditulis ke tabel (heap)
   d. AFTER ROW trigger   -> tidak boleh membatalkan baris
3. AFTER STATEMENT trigger (jika ada)
```

Implikasi penting:

- Pada `BEFORE ROW`, `NEW` masih bisa diubah. Jika `RETURN NULL`, baris **dibatalkan** tanpa error.
- Pada `AFTER ROW`, baris sudah tersimpan. `RETURN NULL` tidak membatalkan apa pun; nilai balik diabaikan.
- Jika constraint gagal setelah `BEFORE` trigger mengubah data, seluruh statement di-rollback, termasuk perubahan yang dilakukan trigger.
- Beberapa trigger untuk event yang sama dijalankan **berdasarkan nama secara alfabetis**, kecuali diatur dengan `FOLLOWS`/`PRECEDES` (PostgreSQL 14+).

### Aturan Nilai Balik — Wajib Hafal

| Timing & Event | Nilai Balik Wajib | Efek Jika `RETURN NULL` |
| :--- | :--- | :--- |
| `BEFORE ... FOR EACH ROW` (`INSERT` / `UPDATE`) | **`RETURN NEW;`** | Baris batal dimasukkan/diubah, tanpa error. |
| `BEFORE ... FOR EACH ROW` (`DELETE`) | **`RETURN OLD;`** | Baris batal dihapus. |
| `AFTER` (ROW maupun STATEMENT) & `BEFORE STATEMENT` | **`RETURN NULL;`** | Nilai balik diabaikan (konvensi `RETURN NULL`). |
| `INSTEAD OF` pada VIEW | **`RETURN NEW;`** (untuk INSERT/UPDATE) atau `RETURN OLD;` (DELETE) | View tidak melakukan operasi default. |

> **Jebakan klasik:** Pada `BEFORE UPDATE FOR EACH ROW`, jika kamu menulis `RETURN OLD;` atau `RETURN NULL;`, perubahan `UPDATE` akan **dibatalkan secara diam-diam**. Tidak ada error, tetapi data tidak berubah.

### Aturan Transition Table (Sering Keluar di UAS)

Transition table (`REFERENCING OLD TABLE AS ... NEW TABLE AS ...`) hanya berlaku untuk:

- **`AFTER` trigger**, bukan `BEFORE`.
- **`FOR EACH STATEMENT`**, bukan `FOR EACH ROW`.
- **Satu event per trigger**; tidak boleh `AFTER INSERT OR UPDATE` jika memakai `REFERENCING`.

Mari buktikan lewat error asli. Buat dulu fungsi trigger dummy agar error yang muncul benar-benar berasal dari aturan transition table, bukan karena fungsi belum ada:

```sql
-- Fungsi dummy: cukup mengembalikan NULL
CREATE OR REPLACE FUNCTION demo_trigger_fn()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN NULL;
END;
$$;

-- 1) BEFORE + transition table
CREATE TRIGGER coba_before_stmt
BEFORE UPDATE ON nilai
REFERENCING OLD TABLE AS old_rows
FOR EACH STATEMENT
EXECUTE FUNCTION demo_trigger_fn();

-- 2) ROW + transition table
CREATE TRIGGER coba_row_ref
REFERENCING NEW TABLE AS new_rows
FOR EACH ROW
EXECUTE FUNCTION demo_trigger_fn();

-- 3) Beberapa event + transition table
CREATE TRIGGER coba_multi
AFTER INSERT OR UPDATE ON nilai
REFERENCING NEW TABLE AS new_rows
FOR EACH STATEMENT
EXECUTE FUNCTION demo_trigger_fn();

-- Bersihkan fungsi dummy (ketiga trigger gagal dibuat)
DROP FUNCTION demo_trigger_fn();
```

**Expected Output:**

```text
CREATE FUNCTION
ERROR:  transition table name can only be specified for an AFTER trigger

ERROR:  syntax error at or near "REFERENCING"
LINE 1: CREATE TRIGGER coba_row_ref REFERENCING NEW TABLE AS new_row...
                                       ^

ERROR:  transition tables cannot be specified for triggers with more than one event
DROP FUNCTION
```

**Mengapa?**

- `BEFORE` belum tentu semua baris lolos constraint, jadi PostgreSQL tidak menyediakan transition table yang “setengah jadi”.
- `FOR EACH ROW` sudah punya `NEW`/`OLD` per baris; transition table hanya masuk akal untuk level statement.
- Transition table berisi **seluruh baris** yang terpengaruh satu statement. Jika beberapa event digabung, bentuk tabelnya berbeda-beda, sehingga PostgreSQL melarangnya.

---

## 3. Tiga Trigger pada Tabel `nilai`

Di `00_init_schema.sql`, kita sudah menyiapkan `nilai_stmt_log` (log per statement) dan `nilai_audit_row` (audit per baris). Mari buat tiga jenis trigger pada tabel `nilai`.

### A. `BEFORE ROW`: Normalisasi & Kolom Turunan

**Tujuan:** Menjaga `nilai_angka` di rentang `[0..100]` dan mengisi `status` otomatis (`>= 60` → `true`).

```sql
SET search_path TO kampus, public;

CREATE OR REPLACE FUNCTION trg_nilai_normalize()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.nilai_angka IS NOT NULL THEN
        IF NEW.nilai_angka < 0   THEN NEW.nilai_angka := 0;   END IF;
        IF NEW.nilai_angka > 100 THEN NEW.nilai_angka := 100; END IF;
        NEW.status := (NEW.nilai_angka >= 60);
    ELSE
        NEW.status := NULL;
    END IF;

    RETURN NEW; -- WAJIB pada BEFORE INSERT/UPDATE ROW
END;
$$;

DROP TRIGGER IF EXISTS bfr_row_nilai_normalize ON kampus.nilai;
CREATE TRIGGER bfr_row_nilai_normalize
BEFORE INSERT OR UPDATE ON kampus.nilai
FOR EACH ROW
EXECUTE FUNCTION trg_nilai_normalize();
```

**Bedah:**

- `NEW.nilai_angka` adalah nilai yang **akan** disimpan. Mengubahnya di `BEFORE` berarti nilai yang tersimpan sudah ternormalisasi.
- Dua `IF` menangani nilai di bawah 0 dan di atas 100.
- `NEW.status := (NEW.nilai_angka >= 60)`: kolom turunan dihitung otomatis; aplikasi tidak perlu mengirim `status`.
- `RETURN NEW`: meneruskan baris yang sudah dinormalisasi ke tahap constraint dan penulisan.

### B. `AFTER STATEMENT` + Transition Tables: Rekap Jumlah Baris

**Tujuan:** Setiap `INSERT`/`UPDATE`/`DELETE` pada `nilai`, catat berapa baris yang berubah dalam satu statement ke `nilai_stmt_log`.

```sql
CREATE OR REPLACE FUNCTION trg_nilai_stmt_rekap()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_count int;
BEGIN
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        SELECT COUNT(*) INTO v_count FROM new_rows;
    ELSIF TG_OP = 'DELETE' THEN
        SELECT COUNT(*) INTO v_count FROM old_rows;
    END IF;

    INSERT INTO kampus.nilai_stmt_log(op, row_count)
    VALUES (TG_OP, COALESCE(v_count, 0));

    RETURN NULL; -- AFTER trigger mengabaikan return value
END;
$$;

DROP TRIGGER IF EXISTS aft_stmt_nilai_ins ON kampus.nilai;
DROP TRIGGER IF EXISTS aft_stmt_nilai_upd ON kampus.nilai;
DROP TRIGGER IF EXISTS aft_stmt_nilai_del ON kampus.nilai;

-- Satu event per trigger karena memakai transition table
CREATE TRIGGER aft_stmt_nilai_ins
AFTER INSERT ON kampus.nilai
REFERENCING NEW TABLE AS new_rows
FOR EACH STATEMENT
EXECUTE FUNCTION trg_nilai_stmt_rekap();

CREATE TRIGGER aft_stmt_nilai_upd
AFTER UPDATE ON kampus.nilai
REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
FOR EACH STATEMENT
EXECUTE FUNCTION trg_nilai_stmt_rekap();

CREATE TRIGGER aft_stmt_nilai_del
AFTER DELETE ON kampus.nilai
REFERENCING OLD TABLE AS old_rows
FOR EACH STATEMENT
EXECUTE FUNCTION trg_nilai_stmt_rekap();
```

**Bedah:**

- `new_rows` dan `old_rows` adalah **transition table** yang hanya ada karena `REFERENCING`.
- `SELECT COUNT(*) FROM new_rows`: menghitung baris yang baru masuk/diubah.
- `TG_OP` menentukan tabel mana yang harus dibaca.
- `INSERT INTO nilai_stmt_log`: menulis satu baris rekap per statement, bukan per baris.
- `RETURN NULL`: pada `AFTER`, nilai balik tidak dipakai.

### C. `AFTER ROW`: Audit Perubahan Nilai (`OLD` → `NEW`)

```sql
CREATE OR REPLACE FUNCTION trg_nilai_audit_row()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO kampus.nilai_audit_row(op, id_nilai, old_angka, new_angka, who)
        VALUES ('INSERT', NEW.id_nilai, NULL, NEW.nilai_angka, session_user);
    ELSIF TG_OP = 'UPDATE' THEN
        IF NEW.nilai_angka IS DISTINCT FROM OLD.nilai_angka THEN
            INSERT INTO kampus.nilai_audit_row(op, id_nilai, old_angka, new_angka, who)
            VALUES ('UPDATE', NEW.id_nilai, OLD.nilai_angka, NEW.nilai_angka, session_user);
        END IF;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO kampus.nilai_audit_row(op, id_nilai, old_angka, new_angka, who)
        VALUES ('DELETE', OLD.id_nilai, OLD.nilai_angka, NULL, session_user);
    END IF;

    RETURN NULL; -- AFTER trigger
END;
$$;

DROP TRIGGER IF EXISTS aft_row_nilai_audit ON kampus.nilai;
CREATE TRIGGER aft_row_nilai_audit
AFTER INSERT OR UPDATE OR DELETE ON kampus.nilai
FOR EACH ROW
EXECUTE FUNCTION trg_nilai_audit_row();
```

**Bedah:**

- `session_user`: user yang login, bukan `current_user` yang bisa berubah karena `SECURITY DEFINER`.
- `IS DISTINCT FROM`: aman untuk `NULL`; `NULL = NULL` menghasilkan `NULL` (bukan `true`), sedangkan `IS DISTINCT FROM` menanganinya dengan benar.
- Trigger ini sengaja hanya mencatat `UPDATE` jika `nilai_angka` benar-benar berubah, sehingga tidak membanjiri audit dengan update kosong.
- `RETURN NULL`: pada `AFTER ROW`, baris sudah tersimpan; nilai balik diabaikan.

### Pengujian Aman dan Expected Output

Kita uji ketiga trigger dalam satu transaksi, lalu `ROLLBACK`, sehingga data asli tidak berubah. `TRUNCATE ... RESTART IDENTITY` hanya untuk membuat output log bersih dan deterministik.

```sql
BEGIN;

TRUNCATE kampus.nilai_stmt_log, kampus.nilai_audit_row RESTART IDENTITY;

DO $$
DECLARE
    v_id_krs bigint;
    v_id_nil bigint;
    v_angka  numeric(5,2);
    v_status boolean;
BEGIN
    -- Cari KRS yang belum punya nilai
    SELECT k.id_krs INTO v_id_krs
    FROM kampus.krs k
    WHERE NOT EXISTS (SELECT 1 FROM kampus.nilai n WHERE n.id_krs = k.id_krs)
    LIMIT 1;

    -- INSERT nilai 110 -> harus ternormalisasi menjadi 100 dan status true
    INSERT INTO kampus.nilai(id_krs, nilai_angka)
    VALUES (v_id_krs, 110)
    RETURNING id_nilai INTO v_id_nil;

    SELECT nilai_angka, status INTO v_angka, v_status
    FROM kampus.nilai WHERE id_nilai = v_id_nil;
    RAISE NOTICE 'Hasil INSERT: nilai=% status=%', v_angka, v_status;

    -- UPDATE ke 55 -> status false
    UPDATE kampus.nilai SET nilai_angka = 55 WHERE id_nilai = v_id_nil;

    SELECT nilai_angka, status INTO v_angka, v_status
    FROM kampus.nilai WHERE id_nilai = v_id_nil;
    RAISE NOTICE 'Hasil UPDATE: nilai=% status=%', v_angka, v_status;

    -- DELETE
    DELETE FROM kampus.nilai WHERE id_nilai = v_id_nil;
END $$;

SELECT op, row_count FROM kampus.nilai_stmt_log ORDER BY id;
SELECT op, old_angka, new_angka, who FROM kampus.nilai_audit_row ORDER BY id;

ROLLBACK;
```

**Expected Output:**

```text
NOTICE:  Hasil INSERT: nilai=100.00 status=t
NOTICE:  Hasil UPDATE: nilai=55.00 status=f
DO

   op   | row_count
--------+-----------
 INSERT |         1
 UPDATE |         1
 DELETE |         1
(3 rows)

   op   | old_angka | new_angka |   who
--------+-----------+-----------+----------
 INSERT |           |    100.00 | postgres
 UPDATE |    100.00 |     55.00 | postgres
 DELETE |     55.00 |           | postgres
(3 rows)

ROLLBACK
```

**Yang perlu diperhatikan:**

- `110` masuk sebagai `100.00` karena `BEFORE` trigger memotong nilai di atas 100 **sebelum** ditulis.
- `status` otomatis `t` lalu `f` mengikuti `nilai_angka`.
- `nilai_stmt_log` mencatat **tiga statement** (INSERT, UPDATE, DELETE), masing-masing 1 baris.
- `nilai_audit_row` mencatat nilai lama dan baru. `id_nilai` sengaja tidak ditampilkan karena berasal dari sequence dan bisa berbeda setiap run.
- Setelah `ROLLBACK`, ketiga log dan perubahan `nilai` dibatalkan; hanya sequence yang tetap maju (perilaku normal sequence PostgreSQL).

> **Reproduksibilitas:** Jika kamu menjalankan pengujian tanpa `TRUNCATE`/`ROLLBACK`, log akan menumpuk dan Expected Output tidak lagi cocok. Selalu bersihkan log atau bungkus dengan transaksi.

---

## 4. Hands-On: Trigger Sinkronisasi Stok Barang

Pada modul praktikum bagian 5 terdapat kasus **Inventaris** (`barang`, `transaksi`, `history_stok`) yang dulu ditulis memakai tipe data Oracle (`NUMBER`, `VARCHAR2`). Di database `bdl_uas_lab`, ketiga tabel itu sudah dibuat dalam tipe data PostgreSQL asli (`bigint`, `int`, `numeric(20,2)`, `varchar`, `date`).

**Aturan bisnis:**

1. `INSERT` transaksi (barang keluar): stok `barang.jumlah` berkurang sebesar `NEW.jumlah`; catat `history_stok` dengan `tipe_transaksi = 'Tambah Data'`.
2. `UPDATE` transaksi: sesuaikan stok berdasarkan selisih (`OLD.jumlah - NEW.jumlah`); jika `id_barang` berubah, kembalikan stok barang lama lalu kurangi barang baru; catat `'Ubah Data'`.
3. `DELETE` transaksi: kembalikan stok sebesar `OLD.jumlah`; catat `'Hapus Data'`.

### Fungsi Trigger

```sql
CREATE OR REPLACE FUNCTION trg_sync_stok_transaksi()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_stok_baru int;
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE kampus.barang
        SET jumlah = jumlah - NEW.jumlah
        WHERE id_barang = NEW.id_barang
        RETURNING jumlah INTO v_stok_baru;

        INSERT INTO kampus.history_stok(id_barang, tanggal, stock, tipe_transaksi)
        VALUES (NEW.id_barang, NEW.tanggal, v_stok_baru, 'Tambah Data');

        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        IF NEW.id_barang = OLD.id_barang THEN
            UPDATE kampus.barang
            SET jumlah = jumlah + OLD.jumlah - NEW.jumlah
            WHERE id_barang = NEW.id_barang
            RETURNING jumlah INTO v_stok_baru;
        ELSE
            -- Kembalikan stok barang lama
            UPDATE kampus.barang
            SET jumlah = jumlah + OLD.jumlah
            WHERE id_barang = OLD.id_barang;

            -- Kurangi stok barang baru
            UPDATE kampus.barang
            SET jumlah = jumlah - NEW.jumlah
            WHERE id_barang = NEW.id_barang
            RETURNING jumlah INTO v_stok_baru;
        END IF;

        INSERT INTO kampus.history_stok(id_barang, tanggal, stock, tipe_transaksi)
        VALUES (NEW.id_barang, NEW.tanggal, v_stok_baru, 'Ubah Data');

        RETURN NEW;

    ELSIF TG_OP = 'DELETE' THEN
        UPDATE kampus.barang
        SET jumlah = jumlah + OLD.jumlah
        WHERE id_barang = OLD.id_barang
        RETURNING jumlah INTO v_stok_baru;

        INSERT INTO kampus.history_stok(id_barang, tanggal, stock, tipe_transaksi)
        VALUES (OLD.id_barang, CURRENT_DATE, v_stok_baru, 'Hapus Data');

        RETURN OLD;
    END IF;
END;
$$;

DROP TRIGGER IF EXISTS bfr_row_transaksi_sync ON kampus.transaksi;
CREATE TRIGGER bfr_row_transaksi_sync
BEFORE INSERT OR UPDATE OR DELETE ON kampus.transaksi
FOR EACH ROW
EXECUTE FUNCTION trg_sync_stok_transaksi();
```

### Bedah Logika

- **`INSERT`**: `jumlah = jumlah - NEW.jumlah` mengurangi stok. `RETURNING jumlah INTO v_stok_baru` mengambil stok **setelah** perubahan, lalu disimpan ke history.
- **`UPDATE` dengan barang sama**: `jumlah + OLD.jumlah - NEW.jumlah` berarti “kembalikan dulu nilai lama, lalu kurangi nilai baru”. Jika transaksi berubah dari 5 menjadi 8, stok naik 5 lalu turun 8 → bersihnya turun 3.
- **`UPDATE` dengan barang berbeda**: stok barang lama dikembalikan penuh, lalu stok barang baru dikurangi.
- **`DELETE`**: stok dikembalikan sebesar `OLD.jumlah`. `RETURN OLD` wajib agar baris benar-benar terhapus.
- **`CHECK (jumlah >= 0)`** pada `barang` mencegah stok negatif. Jika trigger mencoba membuat stok negatif, seluruh statement gagal dan di-rollback, termasuk `history_stok`.
- **`BEFORE`** dipakai agar perubahan `barang` terjadi sebelum baris `transaksi` final ditulis. `RETURN NEW`/`OLD` meneruskan operasi.

> **Kenapa `BEFORE`, bukan `AFTER`?** Keduanya bisa dipakai untuk sinkronisasi, tetapi `BEFORE` memungkinkan pembatalan baris dengan `RETURN NULL` dan membuat perubahan stok terjadi lebih awal. Dengan `CHECK` pada `barang`, kegagalan tetap membatalkan seluruh statement. Yang penting: konsisten dan pahami urutan firing.

### Pengujian Lengkap dan Expected Output

Stok awal barang 1 adalah **25**. Kita uji insert 5, update menjadi 8, lalu delete, di dalam transaksi yang di-rollback.

```sql
BEGIN;
TRUNCATE kampus.history_stok, kampus.transaksi RESTART IDENTITY;

SELECT id_barang, nama, jumlah FROM kampus.barang WHERE id_barang = 1;

INSERT INTO kampus.transaksi(id_barang, tanggal, jumlah)
VALUES (1, CURRENT_DATE, 5);
SELECT jumlah AS stok_setelah_insert FROM kampus.barang WHERE id_barang = 1;

UPDATE kampus.transaksi
SET jumlah = 8
WHERE nomor_transaksi = (SELECT MAX(nomor_transaksi) FROM kampus.transaksi);
SELECT jumlah AS stok_setelah_update FROM kampus.barang WHERE id_barang = 1;

DELETE FROM kampus.transaksi
WHERE nomor_transaksi = (SELECT MAX(nomor_transaksi) FROM kampus.transaksi);
SELECT jumlah AS stok_setelah_delete FROM kampus.barang WHERE id_barang = 1;

SELECT id_barang, stock, tipe_transaksi
FROM kampus.history_stok
ORDER BY id_history;

ROLLBACK;
```

**Expected Output:**

```text
 id_barang |           nama           | jumlah
-----------+--------------------------+--------
         1 | Router MikroTik RB750Gr3 |     25
(1 row)

 stok_setelah_insert
---------------------
                  20
(1 row)

 stok_setelah_update
---------------------
                  17
(1 row)

 stok_setelah_delete
---------------------
                  25
(1 row)

 id_barang | stock | tipe_transaksi
-----------+-------+----------------
         1 |    20 | Tambah Data
         1 |    17 | Ubah Data
         1 |    25 | Hapus Data
(3 rows)

ROLLBACK
```

**Alur angka:**

- Awal 25.
- Insert 5 → 25 − 5 = **20**.
- Update dari 5 ke 8 → 20 + 5 − 8 = **17**.
- Delete → 17 + 8 = **25** (kembali ke awal).

### Uji Stok Tidak Cukup

Jika transaksi melebihi stok, `CHECK (jumlah >= 0)` akan menggagalkan statement:

```sql
BEGIN;
INSERT INTO kampus.transaksi(id_barang, tanggal, jumlah)
VALUES (1, CURRENT_DATE, 999);  -- stok 25 tidak cukup
ROLLBACK;
```

**Expected Output:**

```text
ERROR:  new row for relation "barang" violates check constraint "barang_jumlah_check"
ROLLBACK
```

Setelah `ROLLBACK`, stok tetap 25 dan `history_stok` tidak bertambah. Ini menunjukkan bahwa perubahan yang dilakukan trigger **atomik** dengan statement aslinya: jika satu bagian gagal, semuanya dibatalkan.

> **Praktik aman:** Untuk mencari baris yang baru di-insert, `SELECT MAX(nomor_transaksi)` bekerja pada contoh ini karena hanya ada satu transaksi. Di aplikasi nyata, gunakan `INSERT ... RETURNING nomor_transaksi INTO ...` agar tidak salah mengambil baris ketika ada transaksi lain.

---

## 5. Kapan Trigger vs Constraint, dan Kapan Harus Dibersihkan

### Trigger vs Constraint

- **Pakai `CHECK` / `UNIQUE` / `FOREIGN KEY` / `GENERATED ALWAYS AS`** jika aturannya hanya melibatkan **1 baris di tabel yang sama** (contoh: `sks > 0`, `status IN ('AKTIF','BATAL')`). Lebih cepat, deklaratif, dan dipahami optimizer.
- **Pakai `TRIGGER`** hanya jika:
  1. Aturan melibatkan **lintas baris / agregasi** (misal total SKS per semester ≤ 24).
  2. Sinkronisasi **lintas tabel** (misal transaksi mengubah stok barang).
  3. **Audit trail** mencatat siapa (`session_user`), kapan, nilai lama (`OLD`), dan nilai baru (`NEW`).

### Biaya Trigger

- Trigger `FOR EACH ROW` berjalan per baris; untuk `INSERT` 250.000 baris, fungsi trigger dieksekusi 250.000 kali.
- Trigger audit yang menulis ke tabel log menambah satu `INSERT` per baris. Ini bisa memperlambat operasi massal secara signifikan.
- Trigger `AFTER STATEMENT` dengan transition table lebih hemat untuk rekap, karena hanya satu eksekusi per statement.
- Setelah selesai belajar/menguji, **drop trigger audit** agar operasi massal di bab indexing tidak ikut melambat:

```sql
DROP TRIGGER IF EXISTS aft_row_nilai_audit ON kampus.nilai;
DROP TRIGGER IF EXISTS aft_stmt_nilai_ins ON kampus.nilai;
DROP TRIGGER IF EXISTS aft_stmt_nilai_upd ON kampus.nilai;
DROP TRIGGER IF EXISTS aft_stmt_nilai_del ON kampus.nilai;
DROP TRIGGER IF EXISTS bfr_row_nilai_normalize ON kampus.nilai;
DROP TRIGGER IF EXISTS bfr_row_transaksi_sync ON kampus.transaksi;
```

Trigger boleh di-`DISABLE`/`ENABLE` tanpa menghapus definisinya:

```sql
ALTER TABLE kampus.nilai DISABLE TRIGGER aft_row_nilai_audit;
ALTER TABLE kampus.nilai ENABLE TRIGGER aft_row_nilai_audit;
```

### Pertanyaan Cek Pemahaman

1. Mengapa `REFERENCING NEW TABLE` tidak bisa dipakai pada `BEFORE` trigger? Apa hubungannya dengan constraint yang belum tentu lolos?
2. Apa yang terjadi jika `BEFORE UPDATE FOR EACH ROW` mengembalikan `OLD` alih-alih `NEW`? Apakah PostgreSQL memberi error?
3. Pada trigger stok, mengapa `RETURN OLD` wajib pada event `DELETE`, sedangkan `INSERT` memakai `RETURN NEW`?
4. Bagaimana `CHECK (jumlah >= 0)` berinteraksi dengan trigger `BEFORE`? Mengapa `history_stok` ikut batal ketika stok tidak cukup?
5. Kapan sebaiknya memakai `AFTER STATEMENT` + transition table dibandingkan `AFTER ROW` untuk audit? Sebutkan kelebihan dan kekurangannya.
6. Mengapa trigger audit sebaiknya di-drop setelah pengujian, terutama sebelum menjalankan `INSERT` massal di bab indexing?
