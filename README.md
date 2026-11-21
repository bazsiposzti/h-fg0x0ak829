# Hírek

Saját RSS-hírolvasó Bash-ben: magyar, szegedi és nemzetközi hírek egy oldalon, kategóriák szerint.

- **Mobilon:** a GitHub Actions félóránként frissíti, és a GitHub Pages-en érhető el. Telefonon a Chrome menüjében a *Hozzáadás a kezdőképernyőhöz* gombbal alkalmazásként telepíthető.
- **Gépen:** `./hirek.sh` (böngészőben), `./hirek.sh -t` (terminálban), `./hirek.sh -h` (súgó).

| Fájl | Szerepe |
|---|---|
| `hirek.sh` | A hírolvasó script (letöltés, feldolgozás, HTML-oldal) |
| `forrasok.conf` | Forráslista: `Név\|RSS-cím\|Csoport\|Alapkategória` |
| `web/` | Mobilos kiegészítők: manifest, ikonok, offline gyorsítótár (service worker) |
| `.github/workflows/frissites.yml` | Időzített frissítés és közzététel |

Függőségek: `bash`, `curl`, `xmllint` (libxml2-utils), GNU `date`.

A hírek címe, leírása és képe az eredeti oldalaké; az oldal csak hivatkozik rájuk.
