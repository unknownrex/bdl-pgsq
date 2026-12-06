# Bab 1 — PL/pgSQL Dasar: Blok Anonim, Variabel, Kontrol Alur & Dynamic SQL

SQL biasa bersifat **deklaratif**: kamu cukup menuliskan *data apa yang ingin diambil* (`SELECT ... FROM ... WHERE ...`), lalu PostgreSQL menentukan caranya. Namun saat membangun logika bertahap—seperti menyimpan nilai sementara ke variabel, mengecek syarat `IF`, mengulang data baris per baris, atau menangkap error tanpa membuat proses berhenti total—SQL biasa tidak cukup.

Untuk itulah PostgreSQL menyediakan **PL/pgSQL (*Procedural Language/PostgreSQL*)**: bahasa pemrograman prosedural yang berjalan langsung di dalam server database.

---

## 1. Blok Anonim (`DO $$ ... $$`)

### Untuk Apa?
Blok anonim dipakai ketika kamu ingin menjalankan logika prosedural **sekali jalan** (misalnya skrip audit, migrasi data, atau uji coba) **tanpa menyimpannya secara permanen** sebagai `FUNCTION` atau `PROCEDURE` di database.

### Anatomi Sintaks & Cara Membuatnya

```text
DO $$
DECLARE
    -- (Opsional) Tempat membuat variabel, tipe, atau cursor
BEGIN
    -- (Wajib) Tempat menulis perintah SQL & logika prosedural
EXCEPTION
    -- (Opsional) Penanganan jika terjadi error di dalam BEGIN
END $$;
```

Arti tiap kata kunci:
- **`DO`**: Memberitahu PostgreSQL *"jalankan blok kode anonim ini sekarang"*.
- **`$$ ... $$` (*Dollar Quoting*)**: Pembatas awal dan akhir isi kode. Kenapa tidak pakai petik tunggal `'...'`? Karena di dalam SQL kita sering memakai `'23001'` atau `'Budi'`. Memakai `$$` membebaskan kita dari repot menulis `''` berulang kali. *(Kamu juga boleh memakai tag seperti `$kode$ ... $kode$`.)*
- **`DECLARE`**: Bagian opsional untuk mendeklarasikan variabel sebelum dipakai di `BEGIN`.
- **`BEGIN ... END`**: Pembungkus badan logika utama. **Hati-hati:** `BEGIN` di dalam PL/pgSQL adalah *awal blok kode*, **bukan** perintah `BEGIN TRANSACTION`!
- **`LANGUAGE plpgsql`**: Opsional untuk `DO` (karena default `DO` sudah `plpgsql`), wajib ditulis saat membuat `FUNCTION`/`PROCEDURE`.

### Cara Kerja di Balik Layar
Saat `DO $$ ... $$` dijalankan, seluruh kode di dalamnya dieksekusi oleh PostgreSQL dalam **1 transaksi tunggal**. Artinya, jika terjadi error yang tidak ditangani di `EXCEPTION`, semua perubahan `INSERT`/`UPDATE`/`DELETE` di dalam blok itu otomatis dibatalkan (*rollback*).

### Contoh & Bedah Baris-demi-Baris

```sql
SET search_path TO kampus, public;

DO $$
DECLARE
    v_nama text := 'Budi';
BEGIN
    RAISE NOTICE 'Halo, %! Kamu sedang terhubung ke DB: %', v_nama, current_database();
END $$;
```

- `SET search_path TO kampus, public;`: Mengarahkan PostgreSQL agar mencari nama tabel di skema `kampus` dulu sebelum `public`, jadi kita cukup menulis `mahasiswa` daripada `kampus.mahasiswa`.
- `RAISE NOTICE '... % ...', arg1, arg2;`: Mencetak pesan ke tab *Messages* (di pgAdmin) atau terminal (`psql`). Setiap tanda **`%`** akan digantikan berurutan oleh argumen setelah koma (`%` ke-1 diisi `v_nama`, `%` ke-2 diisi hasil `current_database()`).

**Expected Output:**
```text
NOTICE:  Halo, Budi! Kamu sedang terhubung ke DB: bdl_uas_lab
DO
```

---

## 2. Variabel, `%TYPE`, `%ROWTYPE`, dan `RECORD`

### Untuk Apa?
Variabel dipakai untuk menyimpan nilai sementara (angka hitungan, teks, hasil query). Menulis tipe data secara manual (`text`, `int`) bisa berisiko error jika suatu saat tipe kolom di tabel berubah (misal dari `int` menjadi `bigint`). Di sinilah `%TYPE` dan `%ROWTYPE` sangat berguna.

### Cara Membuat & Aturan Penulisan

| Jenis | Cara Menulis | Kegunaan |
| :--- | :--- | :--- |
| **Tipe Dasar** | `v_counter int := 0;` | Menyimpan 1 nilai (angka, teks, tanggal, boolean). Nilai awal diisi memakai **`:=`** (bukan `=`). |
| **Array** | `v_list text[] := ARRAY['A','B'];` | Menyimpan daftar nilai bertipe sama. Indeks array PostgreSQL dimulai dari **`1`**! |
| **`%TYPE`** | `v_nrp mahasiswa.nrp%TYPE;` | Otomatis menyamakan tipe variabel dengan **1 kolom** di tabel `mahasiswa.nrp`. |
| **`%ROWTYPE`** | `r_mhs mahasiswa%ROWTYPE;` | Otomatis membuat variabel bertipe **1 baris utuh** milik tabel `mahasiswa` (punya field `r_mhs.nrp`, `r_mhs.nama`, dst.). |
| **`RECORD`** | `r record;` | Penampung **1 baris fleksibel** yang strukturnya baru terbentuk saat query (`JOIN`, `SELECT` sebagian kolom) dijalankan. |

### Contoh & Bedah Kode

```sql
DO $$
DECLARE
    v_nrp       mahasiswa.nrp%TYPE := '23001';
    r_mhs       mahasiswa%ROWTYPE;
    v_list_nrp  text[] := ARRAY['23001', '23002'];
BEGIN
    SELECT * INTO r_mhs
    FROM mahasiswa
    WHERE nrp = v_nrp;

    RAISE NOTICE 'NRP=% | Nama=% | Panjang array=%',
        r_mhs.nrp, r_mhs.nama, array_length(v_list_nrp, 1);
END $$;
```

- `SELECT * INTO r_mhs ...`: Menarik 1 baris penuh dari tabel `mahasiswa` dan memasukkan tiap kolomnya ke field milik `r_mhs`.
- `array_length(v_list_nrp, 1)`: Menghitung panjang array pada dimensi ke-`1` → menghasilkan `2`.

**Expected Output:**
```text
NOTICE:  NRP=23001 | Nama=Budi Santoso | Panjang array=2
DO
```

---

## 3. Eksekusi Query ke Variabel (`SELECT INTO`, `STRICT`, `PERFORM`, `RETURNING`, `ROW_COUNT`)

Di dalam PL/pgSQL, kamu **tidak bisa** menulis `SELECT nama FROM mahasiswa;` begitu saja tanpa wadah penampung—PostgreSQL akan menolak dengan error `query has no destination for result data`. Berikut empat cara berinteraksi dengan query:

### A. `SELECT ... INTO` vs `SELECT ... INTO STRICT`
- **`SELECT ... INTO var`**: Jika hasil query **0 baris**, tidak error (variabel diisi `NULL`, variabel sistem `FOUND` menjadi `false`). Jika hasil **>1 baris**, hanya baris pertama yang diambil diam-diam.
- **`SELECT ... INTO STRICT var`**: Dipakai saat kamu **wajib memastikan tepat 1 baris**.
  - Jika 0 baris → melempar exception **`NO_DATA_FOUND`**.
  - Jika >1 baris → melempar exception **`TOO_MANY_ROWS`**.

### B. `PERFORM`
Dipakai untuk menjalankan fungsi atau ekspresi yang **hasilnya tidak ingin disimpan ke variabel** (misal memanggil prosedur audit/fungsi side-effect, atau `PERFORM now();`). Ganti saja kata `SELECT` menjadi `PERFORM`.

### C. `GET DIAGNOSTICS ... := ROW_COUNT` & `RETURNING INTO`
- `GET DIAGNOSTICS v_rows := ROW_COUNT;` → Mengambil **jumlah baris persis** yang baru saja diubah oleh `INSERT`, `UPDATE`, atau `DELETE` sebelumnya.
- `INSERT ... RETURNING kolom INTO v_id;` → Langsung menangkap nilai kolom yang baru dibuat (misal `id` hasil `serial`/`bigserial`) dalam 1 langkah tanpa perlu `SELECT` lagi.

### Contoh Gabungan & Expected Output

```sql
DO $$
DECLARE
    v_nrp   mahasiswa.nrp%TYPE := '23001';
    v_total int;
    v_rows  int;
    v_id    int;
BEGIN
    -- 1. SELECT INTO: hitung jumlah KRS mahasiswa 23001
    SELECT COUNT(*) INTO v_total
    FROM krs WHERE nrp = v_nrp;
    RAISE NOTICE 'NRP % punya % baris KRS', v_nrp, v_total;

    -- 2. PERFORM: panggil fungsi tanpa menyimpan hasil
    PERFORM now();

    -- 3. UPDATE + ambil jumlah baris yang terpengaruh
    UPDATE mahasiswa SET nama = nama WHERE nrp = v_nrp;
    GET DIAGNOSTICS v_rows := ROW_COUNT;
    RAISE NOTICE 'Baris terpengaruh UPDATE: %', v_rows;

    -- 4. INSERT ... RETURNING INTO pada tabel sementara (TEMP TABLE)
    CREATE TEMP TABLE IF NOT EXISTS tmp_demo(id serial, catatan text);
    TRUNCATE tmp_demo RESTART IDENTITY; -- agar contoh bisa diulang dengan ID yang sama
    INSERT INTO tmp_demo(catatan) VALUES ('uji coba')
    RETURNING id INTO v_id;
    RAISE NOTICE 'ID baru di tmp_demo: %', v_id;
END $$;
```

**Expected Output:**
```text
NOTICE:  NRP 23001 punya 4 baris KRS
NOTICE:  Baris terpengaruh UPDATE: 1
NOTICE:  ID baru di tmp_demo: 1
DO
```

---

## 4. Alur Kontrol (`IF`, `CASE`, dan 5 Jenis `LOOP`)

### A. Percabangan: `IF / ELSIF / ELSE` dan `CASE`
- **`IF`**: Perhatikan ejaan PL/pgSQL adalah **`ELSIF`** (tanpa huruf `E` di tengah), bukan `ELSEIF`, dan wajib ditutup `END IF;`.
- **`CASE`**: Cocok saat banyak kondisi bertingkat atau membandingkan satu nilai tetap, ditutup `END CASE;`.

### B. Lima Pola Perulangan (`LOOP`)

| Jenis Loop | Cara Membuat | Cara Kerja |
| :--- | :--- | :--- |
| **`LOOP ... END LOOP`** | `LOOP ... EXIT WHEN kondisi; ... END LOOP;` | Loop tak terbatas sampai menemui `EXIT WHEN`. `CONTINUE WHEN` melompati sisa kode dan langsung naik ke iterasi berikutnya. |
| **`WHILE`** | `WHILE kondisi LOOP ... END LOOP;` | Mengecek `kondisi` dulu di awal; selama `true`, badan loop dijalankan. |
| **`FOR` (Angka)** | `FOR j IN 1..5 LOOP ... END LOOP;` | Mengulang otomatis dari `1` sampai `5` (`REVERSE 5..1` untuk mundur). Variabel `j` otomatis dibuat bertipe `integer` tanpa perlu ditulis di `DECLARE`. |
| **`FOREACH` (Array)** | `FOREACH v_el IN ARRAY v_arr LOOP ... END LOOP;` | Mengambil elemen satu per satu dari sebuah array ke variabel `v_el`. |
| **`FOR r IN SELECT`** | `FOR r IN SELECT ... LOOP ... END LOOP;` | **Paling sering dipakai!** PostgreSQL otomatis menjalankan query, membuka cursor internal, memindahkan tiap baris ke `r`, lalu menutupnya di akhir. |

### Contoh Praktik

```sql
DO $$
DECLARE
    i     int := 0;
    v_el  text;
    v_arr text[] := ARRAY['A', 'B', 'C'];
    r     record;
BEGIN
    LOOP
        i := i + 1;
        EXIT WHEN i > 4;
        CONTINUE WHEN i = 3; -- lewati angka 3
        RAISE NOTICE 'LOOP i=%', i;
    END LOOP;

    FOR j IN 1..2 LOOP
        RAISE NOTICE 'FOR range j=%', j;
    END LOOP;

    FOREACH v_el IN ARRAY v_arr LOOP
        RAISE NOTICE 'FOREACH element=%', v_el;
    END LOOP;

    -- Iterasi hasil query JOIN 2 tabel
    FOR r IN
        SELECT kk.id_kelas, mk.nama_mk, COUNT(k.id_krs) AS peserta
        FROM kelas_kuliah kk
        JOIN mata_kuliah mk ON mk.kode_mk = kk.kode_mk
        LEFT JOIN krs k     ON k.id_kelas = kk.id_kelas
        WHERE kk.id_kelas IN (101, 102)
        GROUP BY kk.id_kelas, mk.nama_mk
        ORDER BY kk.id_kelas
    LOOP
        RAISE NOTICE '[Kelas %] % -> peserta = %', r.id_kelas, r.nama_mk, r.peserta;
    END LOOP;
END $$;
```

**Bedah Query `FOR r IN SELECT`:**
- `JOIN mata_kuliah mk ON mk.kode_mk = kk.kode_mk`: Mencocokkan tiap kelas (`kk`) dengan nama mata kuliahnya (`mk`) berdasarkan `kode_mk` yang sama.
- `LEFT JOIN krs k ON k.id_kelas = kk.id_kelas`: Memakai `LEFT JOIN` agar kelas tetap muncul di hasil meskipun belum ada mahasiswa yang mengambilnya (jumlah `peserta = 0`).
- `COUNT(k.id_krs)`: Menghitung baris `krs` yang cocok (tidak menghitung `NULL` jika kelas kosong, berbeda dengan `COUNT(*)` yang akan menghitung `1` untuk baris `NULL` hasil `LEFT JOIN`!).

**Expected Output:**
```text
NOTICE:  LOOP i=1
NOTICE:  LOOP i=2
NOTICE:  LOOP i=4
NOTICE:  FOR range j=1
NOTICE:  FOR range j=2
NOTICE:  FOREACH element=A
NOTICE:  FOREACH element=B
NOTICE:  FOREACH element=C
NOTICE:  [Kelas 101] Pemrograman Basis Data -> peserta = 96
NOTICE:  [Kelas 102] Pemrograman PL/pgSQL -> peserta = 85
DO
```
*(Angka peserta di atas berasal dari data seed saat modul ini diverifikasi. Jika data diubah, angkanya bisa berbeda.)*

---

## 5. Dynamic SQL yang Aman (`EXECUTE ... USING`)

### Untuk Apa?
Query SQL biasa di dalam PL/pgSQL (`SELECT ... WHERE kode_mk = v_var`) bersifat **statis**: nama tabel dan struktur query sudah dikunci saat kode dikompilasi. Jika kamu perlu menyusun query yang fleksibel saat runtime—misalnya nama tabel atau kolom pengurutan berubah-ubah tergantung input—kamu harus memakai **Dynamic SQL** lewat perintah **`EXECUTE`**.

### Anatomi Sintaks & Cara Membuatnya

```text
EXECUTE '<string perintah SQL dengan placeholder $1, $2, ...>'
   [INTO variabel]
   [USING nilai_arg1, nilai_arg2, ...];
```

### Cara Kerja di Balik Layar & Keamanan (Anti SQL Injection)
1. String SQL di dalam `'...'` **belum dijalankan** saat blok dimulai—PostgreSQL baru mem-parse dan merencanakannya saat baris `EXECUTE` tercapai.
2. Nilai variabel dimasukkan melalui **`USING`** lalu diikat ke placeholder **`$1, $2`**.
3. **Kenapa wajib pakai `$1` + `USING` daripada menggabungkan string `||`?** Karena `USING` memperlakukan input murni sebagai *nilai data* (*bind parameter*), bukan kode SQL—sehingga kebal dari serangan **SQL Injection**! *(Jika nama tabel/kolom yang dinamis, gunakan fungsi `format('SELECT * FROM %I', nama_tabel)` karena `%I` otomatis meng-escape identifier.)*

### Contoh & Expected Output

```sql
DO $$
DECLARE
    v_prefix text := 'MK1';
    r        record;
BEGIN
    FOR r IN
        EXECUTE
            'SELECT kode_mk, nama_mk
             FROM mata_kuliah
             WHERE kode_mk ILIKE $1
             ORDER BY kode_mk
             LIMIT 5'
        USING v_prefix || '%'
    LOOP
        RAISE NOTICE 'MK: % - %', r.kode_mk, r.nama_mk;
    END LOOP;
END $$;
```

**Bedah Kode:**
- `WHERE kode_mk ILIKE $1`: `ILIKE` artinya pencocokan teks *case-insensitive* (tidak membedakan huruf besar/kecil). `$1` adalah slot parameter pertama.
- `USING v_prefix || '%'`: Menggabungkan `'MK1'` dengan `'%'` menjadi `'MK1%'`, lalu mengirimkannya ke `$1` (mencari semua kode MK yang berawalan `MK1`).
- `FOR r IN EXECUTE ... USING ... LOOP`: Menjalankan query dinamis yang menghasilkan banyak baris dan meloop hasilnya satu per satu ke variabel `r`.

**Expected Output:**
```text
NOTICE:  MK: MK101 - Pemrograman Basis Data
NOTICE:  MK: MK102 - Administrasi Basis Data
NOTICE:  MK: MK103 - Data Warehouse & OLAP
DO
```

---

## 6. Penanganan Error Dasar (`EXCEPTION`)

Ketika perintah di dalam `BEGIN` gagal (misalnya membagi nol `1/0`), tanpa blok `EXCEPTION` seluruh blok `DO $$` langsung *crash*. Dengan membungkus perintah berisiko dalam sub-blok `BEGIN ... EXCEPTION ... END;`, error ditangani secara terkendali dan eksekusi di luar sub-blok bisa lanjut berjalan.

```sql
DO $$
BEGIN
    BEGIN
        PERFORM 1 / 0; -- memicu error division_by_zero
    EXCEPTION
        WHEN division_by_zero THEN
            RAISE NOTICE 'Tertangkap: tidak bisa membagi dengan nol!';
    END;

    RAISE NOTICE 'Eksekusi tetap lanjut setelah sub-blok!';
END $$;
```

**Expected Output:**
```text
NOTICE:  Tertangkap: tidak bisa membagi dengan nol!
NOTICE:  Eksekusi tetap lanjut setelah sub-blok!
DO
```

---

## 7. Hands-On Latihan — Audit KRS Tanpa Nilai (BAAK)

**Skenario:** BAAK ingin mengirim pengingat ke dosen pengampu agar melengkapi nilai pada tahun `2025` semester `1`. Untuk kelas `100` s.d. `103`:
- Tampilkan total peserta, jumlah sudah dinilai, dan jumlah belum dinilai.
- Jika ada yang belum dinilai (`belum > 0`), cetak maksimal 5 NRP – Nama mahasiswa yang belum punya nilai.

```sql
DO $$
DECLARE
    v_tahun     int := 2025;
    v_semester  int := 1;
    v_total     int;
    v_done      int;
    v_todo      int;
    r_kelas     record;
    r_mhs       record;
BEGIN
    FOR r_kelas IN
        SELECT kk.id_kelas, mk.nama_mk
        FROM kelas_kuliah kk
        JOIN mata_kuliah mk ON mk.kode_mk = kk.kode_mk
        WHERE kk.tahun = v_tahun AND kk.semester = v_semester
          AND kk.id_kelas BETWEEN 100 AND 103
        ORDER BY kk.id_kelas
    LOOP
        SELECT COUNT(*) INTO v_total
        FROM krs WHERE id_kelas = r_kelas.id_kelas;

        SELECT COUNT(*) INTO v_done
        FROM krs k
        JOIN nilai n ON n.id_krs = k.id_krs
        WHERE k.id_kelas = r_kelas.id_kelas
          AND n.nilai_angka IS NOT NULL;

        v_todo := v_total - v_done;

        RAISE NOTICE '[%] % -> total=%, dinilai=%, belum=%',
            r_kelas.id_kelas, r_kelas.nama_mk, v_total, v_done, v_todo;

        IF v_todo > 0 THEN
            FOR r_mhs IN
                SELECT m.nrp, m.nama
                FROM krs k
                JOIN mahasiswa m ON m.nrp = k.nrp
                WHERE k.id_kelas = r_kelas.id_kelas
                  AND NOT EXISTS (
                      SELECT 1 FROM nilai n
                      WHERE n.id_krs = k.id_krs AND n.nilai_angka IS NOT NULL
                  )
                ORDER BY m.nrp
                LIMIT 5
            LOOP
                RAISE NOTICE '   - Belum dinilai: % - %', r_mhs.nrp, r_mhs.nama;
            END LOOP;
        END IF;
    END LOOP;
END $$;
```

**Bedah Query Penting:**
- `AND NOT EXISTS (SELECT 1 FROM nilai n WHERE n.id_krs = k.id_krs AND n.nilai_angka IS NOT NULL)`: Mencari baris `krs` yang **belum memiliki pasangan** nilai yang terisi di tabel `nilai`. Memakai `NOT EXISTS` aman dari jebakan `NULL` dibanding `NOT IN`.

**Expected Output (kelas 101 yang memang disiapkan punya mahasiswa belum dinilai di `01_seed_data.sql`):**
```text
NOTICE:  [101] Pemrograman Basis Data -> total=96, dinilai=88, belum=8
NOTICE:     - Belum dinilai: 2300001 - Mahasiswa 1
NOTICE:     - Belum dinilai: 2300002 - Mahasiswa 2
NOTICE:     - Belum dinilai: 2300003 - Mahasiswa 3
NOTICE:     - Belum dinilai: 2300004 - Mahasiswa 4
NOTICE:     - Belum dinilai: 2300005 - Mahasiswa 5
DO
```

> Pada data seed ini, hanya kelas **101** yang memenuhi filter `tahun = 2025`, `semester = 1`, dan `id_kelas BETWEEN 100 AND 103`. Kelas 102 dan 103 berada pada tahun/semester lain, sehingga tidak muncul di output audit.

### Pertanyaan Cek Pemahaman
1. Mengapa pada contoh `FOR r IN SELECT` di bagian 4 kita memakai `COUNT(k.id_krs)` dan bukan `COUNT(*)`?
2. Jika blok `Audit KRS` di atas dijalankan untuk 3.000 kelas tanpa filter `BETWEEN 100 AND 103`, ada berapa banyak query `SELECT` terpisah yang dijalankan di dalam loop, dan bagaimana cara menyederhanakannya agar `v_total` dan `v_done` langsung dihitung pada query `FOR r_kelas`?
