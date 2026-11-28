# Hírek

Saját RSS-hírolvasó Bash-ben. Személyes használatra.

- **Mobilon:** a GitHub Actions félóránként frissíti, és jelszóval titkosítva teszi ki a GitHub Pages-re (`titkosit.sh`, AES-256 + PBKDF2). A jelszó a repó `HIREK_JELSZO` titkában van.
- **Gépen:** `./hirek.sh` (böngészőben), `./hirek.sh -t` (terminálban), `./hirek.sh -h` (súgó).

| Fájl | Szerepe |
|---|---|
| `hirek.sh` | A hírolvasó script (letöltés, feldolgozás, HTML-oldal) |
| `titkosit.sh` | Jelszavas titkosítás: a kész oldalból jelszókérő oldalt készít |
| `forrasok.conf` | Forráslista: `Név\|RSS-cím\|Csoport\|Alapkategória` |
| `web/` | Mobilos kiegészítők: manifest, ikonok, offline gyorsítótár (service worker) |
| `.github/workflows/frissites.yml` | Időzített frissítés és közzététel |

Függőségek: `bash`, `curl`, `xmllint` (libxml2-utils), GNU `date`.

A hírek címe, leírása és képe az eredeti oldalaké; az oldal csak hivatkozik rájuk.
