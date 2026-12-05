# Bab 5 — Database Trigger (Row, Statement, Transition Tables & Audit)

**Trigger** adalah fungsi khusus (`RETURNS trigger`) yang otomatis dijalankan oleh PostgreSQL ketika sebuah tabel mengalami peristiwa DML (`INSERT`, `UPDATE`, `DELETE`, atau `TRUNCATE`).

Trigger sangat berguna, tetapi seperti pisau bermata dua: kalau dipakai sembarangan untuk hal yang sebenarnya bisa ditangani oleh `CHECK` atau `FOREIGN KEY`, performa operasi tulis (*write*) akan melambat dan perilaku database jadi sulit dilacak (*hidden side-effect*).

---

## 1. Tiga Dimensi Trigger

Setiap trigger di PostgreSQL ditentukan oleh 3 hal:

1. **Event**: `INSERT` | `UPDATE` | `DELETE` | `TRUNCATE`
2. **Timing**:
   - **`BEFORE`**: Jalan **sebelum** baris ditulis ke tabel. Bisa memodifikasi isi `NEW` atau membatalkan operasi baris (`RETURN NULL`).
   - **`AFTER`**: Jalan **sesudah** baris ditulis ke tabel (dan constraint sudah lolos). Ideal untuk **audit trail** dan **sinkronisasi/rekap tabel lain**.
   - **`INSTEAD OF`**: Khusus untuk `VIEW` agar view yang kompleks bisa menerima `INSERT`/`UPDATE`/`DELETE`.
3. **Level**:
   - **`FOR EACH ROW`**: Berjalan **1 kali untuk setiap baris** yang terpengaruh. Di dalam fungsi tersedia variabel khusus `NEW` dan `OLD`.
   - **`FOR EACH STATEMENT`**: Berjalan **1 kali saja per perintah SQL**, berapapun jumlah barisnya (bahkan jika 0 baris berubah). Pada `AFTER ... FOR EACH STATEMENT`, tersedia **Transition Tables** (`REFERENCING OLD TABLE AS ... NEW TABLE AS ...`).

### Aturan Nilai Balik (*Return Value*) Trigger — Wajib Hafal!

| Timing & Event | Nilai Balik Wajib | Efek Jika `RETURN NULL` |
| :--- | :--- | :--- |
| `BEFORE ... FOR EACH ROW` (`INSERT` / `UPDATE`) | **`RETURN NEW;`** | Baris tersebut **batal** dimasukkan/diubah (tanpa error). |
| `BEFORE ... FOR EACH ROW` (`DELETE`) | **`RETURN OLD;`** | Baris tersebut **batal** dihapus. |
| `AFTER` (Row maupun Statement) & `BEFORE STATEMENT` | **`RETURN NULL;`** | Nilai balik diabaikan (konvensi pakai `RETURN NULL`). |

> **Jebakan Klasik:** Pada trigger `BEFORE UPDATE FOR EACH ROW`, kalau kamu menulis `RETURN OLD;` atau `RETURN NULL;`, perubahan `UPDATE` akan **dibatalkan secara diam-diam**!

---

## 2. Kapan Harus Pakai Trigger vs Constraint?

- **Pakai `CHECK` / `UNIQUE` / `FOREIGN KEY` / `GENERATED ALWAYS AS`** jika aturannya hanya melibatkan **1 baris di tabel yang sama** (contoh: `sks > 0`, `status IN ('AKTIF','BATAL')`). Lebih cepat, deklaratif, dan dipahami optimizer.
- **Pakai `TRIGGER`** hanya jika:
  1. Aturan melibatkan **lintas baris / agregasi** (misal: total SKS mahasiswa per semester ≤ 24).
  2. Sinkronisasi **lintas tabel** (misal: mengubah `transaksi` otomatis mengupdate stok di `barang`).
  3. **Audit trail** mencatat siapa (`session_user`), kapan, nilai lama (`OLD`), dan nilai baru (`NEW`).

---

## 3. Contoh Lengkap pada Tabel `nilai` (Skema `kampus`)

Di `00_init_schema.sql`, kita sudah menyiapkan `nilai_stmt_log` (log per-statement) dan `nilai_audit_row` (audit per-baris). Mari kita buat 3 jenis trigger pada tabel `nilai`.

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

    RETURN NEW; -- WAJIB RETURN NEW pada BEFORE INSERT/UPDATE ROW!
END;
$$;

DROP TRIGGER IF EXISTS bfr_row_nilai_normalize ON kampus.nilai;
CREATE TRIGGER bfr_row_nilai_normalize
BEFORE INSERT OR UPDATE ON kampus.nilai
FOR EACH ROW
EXECUTE FUNCTION trg_nilai_normalize();
```

### B. `AFTER STATEMENT` dengan Transition Tables: Rekap Jumlah Baris

**Tujuan:** Setiap ada `INSERT`/`UPDATE`/`DELETE` pada tabel `nilai`, catat berapa total baris yang berubah dalam satu kali eksekusi statement ke `nilai_stmt_log`.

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

-- Di PostgreSQL, trigger dengan REFERENCING transition tables hanya boleh 1 event per trigger!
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

*(Catatan penting PostgreSQL: `REFERENCING OLD TABLE AS ... NEW TABLE AS ...` hanya tersedia pada `AFTER ... FOR EACH STATEMENT`, dan PostgreSQL mewajibkan **1 trigger per event** (`INSERT`, `UPDATE`, `DELETE` dipisah) bila menggunakan transition tables, meskipun semuanya memanggil fungsi trigger yang sama.)*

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
        -- Hanya catat jika nilai_angka benar-benar berubah (hemat write!)
        IF NEW.nilai_angka IS DISTINCT FROM OLD.nilai_angka THEN
            INSERT INTO kampus.nilai_audit_row(op, id_nilai, old_angka, new_angka, who)
            VALUES ('UPDATE', NEW.id_nilai, OLD.nilai_angka, NEW.nilai_angka, session_user);
        END IF;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO kampus.nilai_audit_row(op, id_nilai, old_angka, new_angka, who)
        VALUES ('DELETE', OLD.id_nilai, OLD.nilai_angka, NULL, session_user);
    END IF;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS aft_row_nilai_audit ON kampus.nilai;
CREATE TRIGGER aft_row_nilai_audit
AFTER INSERT OR UPDATE OR DELETE ON kampus.nilai
FOR EACH ROW
EXECUTE FUNCTION trg_nilai_audit_row();
```

### Pengujian Aman (Pakai `BEGIN ... ROLLBACK` atau Data Uji)

```sql
-- Ambil 1 id_krs yang belum punya nilai untuk pengujian
DO $$
DECLARE
    v_id_krs bigint;
    v_id_nil bigint;
BEGIN
    SELECT k.id_krs INTO v_id_krs
    FROM krs k
    WHERE NOT EXISTS (SELECT 1 FROM nilai n WHERE n.id_krs = k.id_krs)
    LIMIT 1;

    -- Uji INSERT nilai 110 (harus ternormalisasi jadi 100 & status=true)
    INSERT INTO nilai(id_krs, nilai_angka) VALUES (v_id_krs, 110)
    RETURNING id_nilai INTO v_id_nil;

    -- Uji UPDATE jadi 55 (status otomatis jadi false)
    UPDATE nilai SET nilai_angka = 55 WHERE id_nilai = v_id_nil;

    -- Uji DELETE
    DELETE FROM nilai WHERE id_nilai = v_id_nil;
END $$;

SELECT * FROM nilai_stmt_log ORDER BY id DESC LIMIT 5;
SELECT * FROM nilai_audit_row ORDER BY id DESC LIMIT 5;
```

> **TIP Performa:** Setelah selesai menguji trigger audit di atas, jika kamu ingin melakukan insert/update massal pada `nilai` di bab lain, kamu bisa menonaktifkan atau menghapus trigger uji sementara (`DROP TRIGGER ... ON kampus.nilai;`) agar operasi tulis tetap ngebut.

---

## 4. Hands-On Latihan — Trigger Sinkronisasi Stok Barang (Versi PostgreSQL)

Pada modul praktikum bagian 5 terdapat kasus **Inventaris** (`barang`, `transaksi`, `history_stok`) yang dulu ditulis memakai tipe data Oracle (`NUMBER`, `VARCHAR2`). Di database `bdl_uas_lab`, ketiga tabel itu sudah dibuat dalam tipe data PostgreSQL asli (`bigint`, `int`, `numeric(20,2)`, `varchar`, `date`).

**Aturan Bisnis:**
Buatlah row trigger pada tabel `transaksi` untuk operasi `INSERT`, `UPDATE`, dan `DELETE` (disarankan `AFTER` atau `BEFORE` yang cermat — pada latihan ini kita ikuti syarat `BEFORE` sambil menjaga stok tidak minus lewat `CHECK (jumlah >= 0)` pada `barang`) dengan ketentuan:
1. Saat `INSERT` transaksi (`jumlah` barang keluar): stok `barang.jumlah` berkurang sebesar `NEW.jumlah`. Catat ke `history_stok` dengan `tipe_transaksi = 'Tambah Data'` dan `stock` berisi sisa stok terbaru.
2. Saat `UPDATE` transaksi: sesuaikan stok `barang.jumlah` berdasarkan selisih (`OLD.jumlah - NEW.jumlah`), atau jika `id_barang` ikut berubah kembalikan stok barang lama lalu kurangi stok barang baru. Catat ke `history_stok` dengan `tipe_transaksi = 'Ubah Data'`.
3. Saat `DELETE` transaksi: kembalikan stok `barang.jumlah` sebesar `OLD.jumlah`. Catat ke `history_stok` dengan `tipe_transaksi = 'Hapus Data'`.

### Solusi Referensi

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
            -- Kembalikan stok barang lama, kurangi stok barang baru
            UPDATE kampus.barang
            SET jumlah = jumlah + OLD.jumlah
            WHERE id_barang = OLD.id_barang;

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

-- Uji lengkap
SELECT id_barang, nama, jumlah FROM barang WHERE id_barang = 1; -- Awal: 25

INSERT INTO transaksi(id_barang, tanggal, jumlah) VALUES (1, CURRENT_DATE, 5);
-- Stok jadi 20

UPDATE transaksi SET jumlah = 8 WHERE id_barang = 1 AND nomor_transaksi = (SELECT MAX(nomor_transaksi) FROM transaksi);
-- Stok jadi 17

DELETE FROM transaksi WHERE nomor_transaksi = (SELECT MAX(nomor_transaksi) FROM transaksi);
-- Stok kembali 25

SELECT id_barang, nama, jumlah FROM barang WHERE id_barang = 1;
SELECT * FROM history_stok ORDER BY id_history DESC LIMIT 5;
```

*(Bonus pemikiran kritis: Jika transaksi melebihi stok yang tersedia, constraint `CHECK (jumlah >= 0)` di tabel `barang` akan menggagalkan `UPDATE`, sehingga `BEFORE` trigger sekaligus transaksi tersebut otomatis di-rollback tanpa merusak integritas data!)*
