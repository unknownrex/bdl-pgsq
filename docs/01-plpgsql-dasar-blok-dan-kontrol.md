# Bab 1 — PL/pgSQL Dasar: Blok Anonim, Variabel, dan Alur Kontrol

SQL standar bersifat **deklaratif**: kita cukup bilang *data apa yang mau diambil* (`SELECT ... FROM ... WHERE ...`), lalu PostgreSQL yang memikirkan caranya. Namun di dunia nyata, sering ada alur logika bertahap yang butuh variabel, percabangan `IF`, perulangan `LOOP`, hingga penanganan error (`EXCEPTION`).

Di sinilah **PL/pgSQL (*Procedural Language/PostgreSQL*)** berperan: bahasa prosedural bawaan PostgreSQL yang menempel langsung di dalam mesin database.

---

## 1. Blok Anonim (`DO $$ ... $$`)

Jika kamu ingin menjalankan logika prosedural **sekali jalan** tanpa menyimpannya menjadi `FUNCTION` atau `PROCEDURE` permanen di database, gunakan **blok anonim**:

```sql
SET search_path TO kampus, public;

DO $$
DECLARE
    -- Tempat deklarasi variabel (opsional)
    v_nama text := 'Budi';
BEGIN
    -- Badan program utama
    RAISE NOTICE 'Halo, %! Sekarang berjalan di DB %', v_nama, current_database();
EXCEPTION
    -- Penanganan error (opsional)
    WHEN OTHERS THEN
        RAISE NOTICE 'Terjadi error: %', SQLERRM;
END $$;
```

### Kenapa Memakai `$$` (*Dollar Quoting*)?
Di dalam blok PL/pgSQL kita sering menulis tanda petik tunggal `'...'` untuk string SQL. Jika badan blok juga dibungkus petik tunggal, kita harus repot menulis `''` terus-menerus. Simbol `$$ ... $$` (bisa juga `$kode$ ... $kode$`) membebaskan kita dari drama *escaping* tanda petik.

> **Catatan Transaksi:** Blok `DO $$ ... $$` berjalan sebagai **satu transaksi tunggal** (kecuali jika ada sub-blok `BEGIN ... EXCEPTION ... END`). Jika error tidak ditangkap, semua perubahan DML di dalam blok akan di-*rollback*.

---

## 2. Deklarasi Variabel, `%TYPE`, dan `%ROWTYPE`

Menuliskan tipe data secara manual (misalnya `text` atau `int`) memang bisa, tapi berisiko rusak jika suatu hari tipe kolom di tabel diubah. Gunakan `%TYPE` dan `%ROWTYPE` agar tipe variabel selalu sinkron dengan skema tabel.

| Fitur | Kegunaan | Contoh |
| :--- | :--- | :--- |
| **Tipe Dasar** | Nilai tunggal sederhana | `v_counter int := 0;` / `v_avg numeric(5,2);` |
| **Array** | Kumpulan nilai bertipe sama | `v_list_nrp text[] := ARRAY['23001','23002'];` |
| **`%TYPE`** | Mengikuti tipe data **1 kolom** tabel | `v_nrp mahasiswa.nrp%TYPE;` |
| **`%ROWTYPE`** | Menampung **1 baris utuh** milik tabel | `r_mhs mahasiswa%ROWTYPE;` |
| **`RECORD`** | Menampung **1 baris fleksibel** hasil `JOIN`/query custom | `r record;` |

### Contoh Praktik

```sql
DO $$
DECLARE
    v_counter   int := 0;
    v_nrp       mahasiswa.nrp%TYPE := '23001';
    r_mhs       mahasiswa%ROWTYPE;
    v_list_nrp  text[] := ARRAY['23001', '23002'];
BEGIN
    SELECT * INTO r_mhs
    FROM mahasiswa
    WHERE nrp = v_nrp;

    RAISE NOTICE 'NRP=% | Nama=% | Jumlah array=%',
        r_mhs.nrp, r_mhs.nama, array_length(v_list_nrp, 1);
END $$;
```

---

## 3. Pernyataan Eksekusi (`SELECT INTO`, `PERFORM`, `RETURNING`, `DIAGNOSTICS`)

Ada empat hal yang sering membuat pemula PL/pgSQL terkena error sintaks:

1. **`SELECT ... INTO` (wajib ada `INTO`!)**:
   Di PL/pgSQL, perintah `SELECT kolom FROM tabel;` **dilarang** jika hasilnya tidak dibuang atau ditampung ke variabel. Gunakan `SELECT ... INTO variabel`.
2. **`SELECT ... INTO STRICT`**:
   `SELECT INTO` biasa tidak protes jika hasilnya 0 baris (variabel diisi `NULL`) atau >1 baris (hanya baris pertama yang diambil). Tambahkan **`STRICT`** jika kamu **yakin harus tepat 1 baris**:
   - Jika 0 baris → melempar `NO_DATA_FOUND`.
   - Jika >1 baris → melempar `TOO_MANY_ROWS`.
3. **`PERFORM` untuk memanggil sesuatu tanpa menampung hasil**:
   Jika kamu memanggil fungsi atau ekspresi tapi tidak peduli nilai kembaliannya (misalnya `PERFORM now();` atau `PERFORM pg_sleep(1);`), ganti kata `SELECT` menjadi `PERFORM`.
4. **Cek jumlah baris (`FOUND` dan `GET DIAGNOSTICS ROW_COUNT`) + `RETURNING INTO`**:
   - `FOUND` bernilai `TRUE` jika perintah terakhir menghasilkan/mengubah minimal 1 baris.
   - `GET DIAGNOSTICS v_rows := ROW_COUNT;` mengambil angka pasti berapa baris yang terkena `INSERT`/`UPDATE`/`DELETE`.
   - `INSERT/UPDATE/DELETE ... RETURNING kolom INTO v_var;` langsung mengambil ID atau nilai baru tanpa perlu `SELECT` ulang.

```sql
DO $$
DECLARE
    v_nrp   mahasiswa.nrp%TYPE := '23001';
    v_total int;
    v_rows  int;
    v_id    int;
BEGIN
    -- 1. SELECT INTO
    SELECT COUNT(*) INTO v_total
    FROM krs WHERE nrp = v_nrp;
    RAISE NOTICE 'NRP % punya % baris KRS', v_nrp, v_total;

    -- 2. PERFORM (eksekusi fungsi tanpa menampung output)
    PERFORM now();

    -- 3. UPDATE + GET DIAGNOSTICS ROW_COUNT
    UPDATE mahasiswa SET nama = nama WHERE nrp = v_nrp;
    GET DIAGNOSTICS v_rows := ROW_COUNT;
    RAISE NOTICE 'Baris terpengaruh UPDATE: %', v_rows;

    -- 4. INSERT ... RETURNING INTO (pakai TEMP TABLE agar data asli aman)
    CREATE TEMP TABLE IF NOT EXISTS tmp_demo(id serial, catatan text);
    INSERT INTO tmp_demo(catatan) VALUES ('uji coba')
    RETURNING id INTO v_id;
    RAISE NOTICE 'ID baru di tmp_demo: %', v_id;
END $$;
```

---

## 4. Mengelola Alur Kontrol

### A. Percabangan (`IF / ELSIF / ELSE` dan `CASE`)

Perhatikan ejaan di PL/pgSQL: **`ELSIF`** (tanpa huruf `E` di tengah, bukan `ELSEIF`), dan diakhiri `END IF;` atau `END CASE;`.

```sql
DO $$
DECLARE
    v_peserta int;
BEGIN
    SELECT COUNT(*) INTO v_peserta FROM krs WHERE id_kelas = 101;

    IF v_peserta >= 30 THEN
        RAISE NOTICE 'Kelas 101 padat (% peserta)', v_peserta;
    ELSIF v_peserta >= 10 THEN
        RAISE NOTICE 'Kelas 101 normal (% peserta)', v_peserta;
    ELSE
        RAISE NOTICE 'Kelas 101 sepi (% peserta)', v_peserta;
    END IF;

    CASE
        WHEN v_peserta >= 30 THEN RAISE NOTICE 'Kategori CASE: Padat';
        WHEN v_peserta >= 10 THEN RAISE NOTICE 'Kategori CASE: Normal';
        ELSE RAISE NOTICE 'Kategori CASE: Sepi';
    END CASE;
END $$;
```

### B. Perulangan (`LOOP`, `WHILE`, `FOR`, `FOREACH`)

```sql
DO $$
DECLARE
    i     int := 0;
    v_el  text;
    v_arr text[] := ARRAY['A', 'B', 'C'];
    r     record;
BEGIN
    -- 1. LOOP dasar + EXIT WHEN + CONTINUE WHEN
    LOOP
        i := i + 1;
        EXIT WHEN i > 5;
        CONTINUE WHEN i = 3; -- lewati angka 3
        RAISE NOTICE 'LOOP i=%', i;
    END LOOP;

    -- 2. WHILE LOOP
    WHILE i < 8 LOOP
        i := i + 1;
    END LOOP;

    -- 3. FOR angka (range)
    FOR j IN 1..3 LOOP
        RAISE NOTICE 'FOR range j=%', j;
    END LOOP;

    -- 4. FOREACH untuk array
    FOREACH v_el IN ARRAY v_arr LOOP
        RAISE NOTICE 'FOREACH element=%', v_el;
    END LOOP;

    -- 5. FOR IN SELECT (iterasi hasil query)
    FOR r IN
        SELECT kk.id_kelas, mk.nama_mk, COUNT(k.id_krs) AS peserta
        FROM kelas_kuliah kk
        JOIN mata_kuliah mk ON mk.kode_mk = kk.kode_mk
        LEFT JOIN krs k ON k.id_kelas = kk.id_kelas
        WHERE kk.id_kelas IN (101, 102, 103)
        GROUP BY kk.id_kelas, mk.nama_mk
        ORDER BY kk.id_kelas
    LOOP
        RAISE NOTICE '[Kelas %] % -> peserta = %', r.id_kelas, r.nama_mk, r.peserta;
    END LOOP;
END $$;
```

---

## 5. Dynamic SQL yang Aman (`EXECUTE ... USING`)

Kadang nama tabel, kolom pengurutan, atau filter baru diketahui saat runtime. Kita bisa menjalankan string SQL dinamis dengan `EXECUTE`.

> **WARNING (Keamanan SQL Injection):** Jangan pernah menggabungkan input nilai user dengan konkatenasi string `'... WHERE kode_mk = ''' || v_input || ''''`! Selalu gunakan placeholder `$1, $2` dan klausa **`USING`** untuk parameter nilai, serta `format('%I', nama_tabel)` bila nama tabel/kolom bersifat dinamis.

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

---

## 6. Pengenalan Penanganan Error (`EXCEPTION`)

Ketika terjadi error di blok `BEGIN`, eksekusi langsung melompat ke bagian `EXCEPTION`. Jika cocok dengan nama error-nya, program tidak jadi *crash*.

```sql
DO $$
BEGIN
    -- Sub-blok dengan exception handling
    BEGIN
        PERFORM 1 / 0;
    EXCEPTION
        WHEN division_by_zero THEN
            RAISE NOTICE 'Tertangkap: tidak bisa membagi dengan nol!';
    END;

    RAISE NOTICE 'Eksekusi tetap lanjut setelah sub-blok!';
END $$;
```

---

## 7. Hands-On Latihan — Audit KRS Tanpa Nilai (BAAK)

**Skenario:** BAAK ingin mengirim pengingat ke dosen pengampu agar segera melengkapi nilai pada tahun `2025` semester `1`. Kamu diminta membuat skrip PL/pgSQL yang:
1. Memfilter kelas pada periode `v_tahun := 2025` dan `v_semester := 1` (ambil contoh 10 kelas yang punya peserta, atau cek kelas `101`).
2. Menghitung untuk setiap kelas: `total_peserta`, `sudah_dinilai`, dan `belum_dinilai`.
3. Kelas tetap ditampilkan meski `belum_dinilai = 0`.
4. Jika `belum_dinilai > 0`, cetak **maksimal 5 NRP – Nama mahasiswa** yang belum punya nilai (urut NRP).

### Pendekatan A (Cara Loop Bersarang — Sesuai Langkah Dasar)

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
          AND kk.id_kelas BETWEEN 100 AND 110 -- batasi 11 kelas agar output ringkas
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

### Catatan Optimasi Awal (Bekal UAS!)
Perhatikan baik-baik Pendekatan A di atas:
- Jika ada **1.000 kelas**, loop tersebut menjalankan **3 query di dalam loop untuk setiap kelas** (1 hitung total, 1 hitung dinilai, 1 cari mahasiswa belum dinilai) → artinya ada **3.000+ query kecil** (*pola N+1 query*).
- Di **Bab 9 & 10**, kita akan melihat bagaimana menggabungkan hitungan `v_total` dan `v_done` langsung ke dalam query utama dengan `LEFT JOIN` + `COUNT(CASE WHEN ...)` (*set-based SQL*), jauh lebih hemat waktu dan *round-trip*!

**Tantangan Mandiri:** Coba ubah query `FOR r_kelas IN ...` pada Pendekatan A agar `v_total` dan `v_done` langsung dihitung dalam 1 query `SELECT` menggunakan `COUNT(k.id_krs)` dan `COUNT(n.id_nilai)` sebelum masuk `LOOP`!
