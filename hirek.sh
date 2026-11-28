#!/usr/bin/env bash
# hirek.sh – RSS-hírolvasó (magyar, szegedi és nemzetközi források)
# Alapból HTML-oldalt készít (kategória- és forrásszűrővel, kereséssel) és megnyitja
# a böngészőben; -t kapcsolóval a terminálban listáz; -o kapcsolóval csak fájlba ír
# (így készül a GitHub Pages-en futó mobilos változat is).
set -euo pipefail
# Bash 5.2+: a ${s//minta/csere} cserében az & az illeszkedő szöveget jelentené – ezt kikapcsoljuk
shopt -u patsub_replacement 2>/dev/null || true

CONF_DIR=${XDG_CONFIG_HOME:-$HOME/.config}/hirek
CACHE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/hirek
CONF=$CONF_DIR/forrasok.conf
SEEN=$CACHE_DIR/latott.txt
OUT_HTML=$CACHE_DIR/hirek.html
OPEN=1
LIMIT=20
MODE=html
FILTER=""
CATFILTER=""
GROUPFILTER=""
# Őszinte azonosítás: a script programként mutatkozik be, nem adja ki magát böngészőnek
UA="hirek.sh/1.0 (personal RSS reader)"

# A kategóriák sorrendje az oldalon és a terminálban
CATEGORIES=("Belföld" "Külföld" "Gazdaság" "Tech & tudomány" "Sport" "Kultúra & életmód" "Vélemény" "Egyéb")

usage() {
  cat <<EOF
Használat: $(basename "$0") [kapcsolók]
  -t        Terminálos lista (szám beírásával megnyitja a cikket)
  -n SZÁM   Hírek száma forrásonként (alap: $LIMIT)
  -f NÉV    Csak egy forrás (pl. -f telex)
  -k KAT    Csak egy kategória (pl. -k sport, -k külföld)
  -g CSOP   Csak egy csoport (pl. -g szeged, -g nemzetközi)
  -c FÁJL   Másik forráslista használata
  -o FÁJL   HTML mentése ide, böngésző megnyitása nélkül
  -e        Forráslista szerkesztése ($CONF)
  -h        Súgó
EOF
}

default_conf() {
  cat <<'EOF'
# Hírforrások: Név|RSS-cím|Csoport|Alapkategória|Tartalék-cím   (a # kezdetű sor megjegyzés)
# A Csoport az oldal felső füle (alap: Magyar). Az Alapkategória akkor kell,
# ha a hírből nem derül ki a rovat (alap: Egyéb). A Tartalék-címet akkor használja,
# ha az elsőt nem sikerül letölteni (pl. egy oldal nem engedi a szerverekről jövő kéréseket).
# Ha nincs megadva, a Google Hírekben keres az oldal domainjére (site:…), az utolsó 24 órára.
EOF
  default_sources
}

default_sources() {
  cat <<'EOF'
Telex|https://telex.hu/rss|Magyar
24.hu|https://24.hu/feed/|Magyar
444|https://444.hu/feed|Magyar
HVG|https://hvg.hu/rss|Magyar
Szeged365|https://szeged365.hu/feed/|Szeged
# Az AP-nek nincs nyilvános RSS-e: a Google Hírek apnews.com-ra szűrt keresése
AP|https://news.google.com/rss/search?q=when:24h+site:apnews.com&hl=en-US&gl=US&ceid=US:en|Nemzetközi|Külföld
BBC|https://feeds.bbci.co.uk/news/world/rss.xml|Nemzetközi|Külföld
The Guardian|https://www.theguardian.com/world/rss|Nemzetközi|Külföld
NPR|https://feeds.npr.org/1004/rss.xml|Nemzetközi|Külföld
DW|https://rss.dw.com/rdf/rss-en-all|Nemzetközi|Külföld
EOF
}

while getopts ":tn:f:k:g:c:o:eh" opt; do
  case $opt in
    t) MODE=term ;;
    n) LIMIT=$OPTARG ;;
    f) FILTER=${OPTARG,,} ;;
    k) CATFILTER=${OPTARG,,} ;;
    g) GROUPFILTER=${OPTARG,,} ;;
    c) CONF=$OPTARG ;;
    o) OUT_HTML=$OPTARG; OPEN=0 ;;
    e) exec "${EDITOR:-nano}" "$CONF" ;;
    h) usage; exit 0 ;;
    :) echo "A -$OPTARG kapcsolóhoz érték kell." >&2; exit 2 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ $LIMIT =~ ^[1-9][0-9]*$ ]] || { echo "A -n értéke pozitív egész legyen." >&2; exit 2; }

mkdir -p "$CONF_DIR" "$CACHE_DIR" "$(dirname "$OUT_HTML")"
[[ -f $CONF ]] || default_conf > "$CONF"
touch "$SEEN"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# ---------- Feldolgozás ----------
# Egy mező kiolvasása XPath-szal; a tabulátort és sortörést szóközre cseréli, a széleket levágja
xp() { xmllint --nowarning --xpath "$2" "$1" 2>/dev/null | tr '\t\n\r' '   ' | sed 's/^ *//; s/ *$//'; }

# A szövegben maradt HTML-entitások visszaalakítása (egyes feedek kétszer kódolják őket)
# shellcheck disable=SC1112  # a tipográfiai idézőjelek itt szándékosak
decode() {
  sed -e 's/&quot;/"/g' -e "s/&#0*39;/'/g" -e "s/&apos;/'/g" -e 's/&nbsp;/ /g' -e 's/&#160;/ /g' \
      -e 's/&#8211;/–/g' -e 's/&#8216;/‘/g' -e 's/&#8217;/’/g' -e 's/&#8220;/“/g' -e 's/&#8221;/”/g' \
      -e 's/&hellip;/…/g' -e 's/&#8230;/…/g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g'
}

# Egy rovatnév / címke / URL-részlet egységes kategóriára fordítása (üres, ha nem ismeri)
map_cat() {
  local s=${1,,}
  case $s in
    # magyar rovatnevek és gyakori címkék
    *belföld*|*belfold*|itthon|*közélet*|*kozelet*|*bűnügy*|*rendőr*|*baleset*|*bíróság*|*magyarország*|*oktatás*|*kormány*|*fidesz*|*orbán*|*"tisza párt"*|*budapest*|*választás*) echo "Belföld" ;;
    *külföld*|*kulfold*|világ|vilag|*nagyvilág*|*nagyvilag*|*transtelex*|*ukrán*|*orosz*) echo "Külföld" ;;
    *gazdaság*|*gazdasag*|*pénz*|*penz*|*üzlet*|*vállalkozás*|fn|fn/*)    echo "Gazdaság" ;;
    *techtud*|tech|tech/*|*tudomány*|*tudomany*|*észkombájn*|*eszkombajn*) echo "Tech & tudomány" ;;
    *sport*|*foci*|*labdarúg*)                                            echo "Sport" ;;
    *kultúra*|*kultura*|*életmód*|*eletmod*|élet|elet|*stílus*|*kikapcs*|*hétvége*|*koncert*|*after*|*szépkilátás*|*szepkilatas*|*gasztro*) echo "Kultúra & életmód" ;;
    *vélemény*|*velemeny*|*publicisztika*|*podcast*)                      echo "Vélemény" ;;
    # angol rovatnevek (nemzetközi források)
    *"world news"*|*"us news"*|*europe*|*americas*|*"middle east"*|*asia*|*africa*|*ukraine*|*politics*) echo "Külföld" ;;
    *business*|*economy*|*markets*|*money*)                               echo "Gazdaság" ;;
    *technology*|*science*|*environment*|*climate*|*health*)              echo "Tech & tudomány" ;;
    *culture*|*arts*|*film*|*music*|*books*|*lifestyle*|*entertainment*)  echo "Kultúra & életmód" ;;
    *opinion*|*commentisfree*|*analysis*)                                 echo "Vélemény" ;;
  esac
}

# Kategória egy hírhez: előbb a feed saját rovatai/címkéi sorrendben, végül az URL útvonala
categorize() {
  local cats=$1 link=$2 fallback=${3:-Egyéb} line c path
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    c=$(map_cat "$line"); [[ -n $c ]] && { echo "$c"; return; }
  done <<< "$cats"
  path=${link#*://*/}                      # domain levágása: belfold/2026/11/21/…
  c=$(map_cat "${path%%/*}"); [[ -n $c ]] && { echo "$c"; return; }
  echo "$fallback"
}

# Egy letöltött RSS-fájlból TSV-sorok:
# időbélyeg, forrás, csoport, kategória, cím, link, leírás, kép
# A *[local-name()='…'] alak névtértől függetlenül működik, így az RSS 2.0 mellett
# az RSS 1.0 (RDF, pl. DW) feedeket is olvassa.
parse_feed() {
  local name=$1 file=$2 group=$3 fallback=$4 url=$5 n i it title link date epoch desc cats cat img
  n=$(xp "$file" "count(//*[local-name()='item'])") || n=0
  [[ $n =~ ^[0-9]+$ ]] || n=0
  (( n > LIMIT )) && n=$LIMIT
  for (( i = 1; i <= n; i++ )); do
    it="(//*[local-name()='item'])[$i]"
    title=$(xp "$file" "string($it/*[local-name()='title'])" | decode)
    [[ $url == *news.google.com* ]] && title=${title% - *}   # Google Hírek: " - AP News" levágása
    link=$(xp "$file" "string($it/*[local-name()='link'])")
    link=${link%%\?utm_*}                    # követőparaméterek levágása
    date=$(xp "$file" "string($it/*[local-name()='pubDate' or local-name()='date'][1])")
    desc=$(xp "$file" "string($it/*[local-name()='description'])" \
           | sed -e 's/<[^>]*>/ /g' -e 's/The post .* first appeared on .*$//' -e 's/  */ /g' -e 's/^ //; s/ $//' | decode)
    # Rovatok és címkék soronként (a CDATA-burkot és a behúzást eltávolítva)
    cats=$(xmllint --nowarning --xpath "$it/category" "$file" 2>/dev/null \
           | sed -e 's/<\/*category>//g' -e 's/<!\[CDATA\[//g' -e 's/\]\]>//g' -e 's/^[[:space:]]*//; s/[[:space:]]*$//' \
           | grep -v '^$' || true)
    cat=$(categorize "$cats" "$link" "$fallback")
    # Kép: enclosure / media:content / media:thumbnail (a dokumentumban utolsó, mert a
    # Guardian több méretet ad, növekvő sorrendben), végül az első <img> a cikk szövegéből
    img=$(xp "$file" "string(($it/enclosure[starts-with(@type,'image')]/@url | $it/*[local-name()='content' or local-name()='thumbnail']/@url)[last()])")
    if [[ -z $img ]]; then
      img=$(xp "$file" "string($it/*[local-name()='encoded'])" \
            | grep -o '<img[^>]*src="[^"]*"' | head -n 1 | sed 's/.*src="//; s/"$//' || true)
    fi
    [[ $img == https://* ]] || img=""
    [[ $desc == "$title"* ]] && desc=""
    (( ${#desc} > 240 )) && desc="${desc:0:240}…"
    epoch=$(date -d "$date" +%s 2>/dev/null || echo 0)
    [[ -n $title && -n $link ]] && printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$epoch" "$name" "$group" "$cat" "$title" "$link" "$desc" "$img"
  done
  return 0
}

# ---------- Letöltés párhuzamosan ----------
declare -a NAMES=() GRPS=()
idx=0
while IFS='|' read -r name url group fallback backup; do
  [[ -z $name || $name == \#* ]] && continue
  group=${group:-Magyar}; fallback=${fallback:-Egyéb}
  [[ -n $FILTER && ${name,,} != *"$FILTER"* ]] && continue
  [[ -n $GROUPFILTER && ${group,,} != *"$GROUPFILTER"* ]] && continue
  NAMES+=("$name")
  # Automatikus tartalék: Google Hírek-keresés az oldal domainjére (magyar forrásnál magyarul)
  if [[ -z $backup && $url != *news.google.com* ]]; then
    domain=${url#*://}; domain=${domain%%/*}; domain=${domain#www.}; domain=${domain#feeds.}; domain=${domain#rss.}
    if [[ $group == Magyar || $group == Szeged ]]; then gl="hl=hu&gl=HU&ceid=HU:hu"; else gl="hl=en-US&gl=US&ceid=US:en"; fi
    backup="https://news.google.com/rss/search?q=when:24h+site:$domain&$gl"
  fi
  [[ " ${GRPS[*]} " == *" $group "* ]] || GRPS+=("$group")
  (
    fetch() { curl -fsSL -m 20 --retry 2 -A "$UA" -o "$TMP/$idx.xml" "$1" 2> "$TMP/$idx.err"; }
    if fetch "$url"; then
      parse_feed "$name" "$TMP/$idx.xml" "$group" "$fallback" "$url" > "$TMP/$idx.tsv"
    elif [[ -n $backup ]] && fetch "$backup"; then
      echo "$name: a fő cím nem elérhető, a tartalék címet használom." >&2
      parse_feed "$name" "$TMP/$idx.xml" "$group" "$fallback" "$backup" > "$TMP/$idx.tsv"
    else
      echo "Nem sikerült letölteni: $name – $(tail -n 1 "$TMP/$idx.err")" >&2
      : > "$TMP/$idx.hiba"
    fi
  ) &
  idx=$((idx + 1))
done < "$CONF"
wait

(( ${#NAMES[@]} )) || { echo "Nincs ilyen forrás vagy csoport: $FILTER$GROUPFILTER (lista: $CONF)" >&2; exit 1; }

FAILED=()
for i in "${!NAMES[@]}"; do
  [[ -e $TMP/$i.hiba || ! -s $TMP/$i.tsv ]] && FAILED+=("${NAMES[$i]}")
done
cat "$TMP"/*.tsv 2>/dev/null | sort -t $'\t' -k1,1nr > "$TMP/all.tsv" || true

if [[ -n $CATFILTER ]]; then
  awk -F'\t' -v k="$CATFILTER" 'index(tolower($4), k)' "$TMP/all.tsv" > "$TMP/f.tsv" || true
  mv "$TMP/f.tsv" "$TMP/all.tsv"
fi

# Korábban már látott linkek (az „ÚJ” jelöléshez)
declare -A SEEN_MAP=()
while IFS= read -r l; do [[ -n $l ]] && SEEN_MAP[$l]=1; done < "$SEEN"

TODAY=$(date +%F)
YESTERDAY=$(date -d yesterday +%F)
fmt_time() {
  local e=$1
  (( e == 0 )) && { echo "--:--"; return; }
  if [[ $(date -d "@$e" +%F) == "$TODAY" ]]; then date -d "@$e" +%H:%M
  else date -d "@$e" '+%b %d %H:%M'; fi
}

remember_seen() {
  cut -f6 "$TMP/all.tsv" >> "$SEEN"
  # Ismétlődések nélkül, csak az utolsó 3000 linket tartjuk meg
  awk '!seen[$0]++' "$SEEN" | tail -n 3000 > "$TMP/seen" && cat "$TMP/seen" > "$SEEN"
}

# ---------- Terminál mód ----------
show_terminal() {
  local B="" D="" G="" Y="" C="" N=""
  [[ -t 1 ]] && B=$'\e[1m' D=$'\e[2m' G=$'\e[32m' Y=$'\e[33m' C=$'\e[36m' N=$'\e[0m'
  local -a links=()
  local k=0 epoch name cat title link new
  printf '%sHírek – %s%s\n\n' "$B" "$(date '+%F %H:%M')" "$N"
  while IFS=$'\t' read -r epoch name _ cat title link _; do
    k=$((k + 1)); links+=("$link")
    new=""; [[ -z ${SEEN_MAP[$link]:-} ]] && new="${G}ÚJ${N} "
    # Ékezetes szövegnél a printf-szélesség bájtokat számol, ezért kézzel igazítunk (${#x} = karakterszám)
    printf '%3d. %s%-12s%s %s%s%s%*s %s%s%s%*s %s%s\n' "$k" "$D" "$(fmt_time "$epoch")" "$N" \
      "$Y" "$name" "$N" $(( 12 - ${#name} )) "" "$C" "$cat" "$N" $(( 18 - ${#cat} )) "" "$new" "$title"
  done < "$TMP/all.tsv"
  (( ${#FAILED[@]} )) && printf '\n%sNem sikerült letölteni: %s%s\n' "$D" "${FAILED[*]}" "$N"
  remember_seen

  [[ -t 0 ]] || return 0
  local choice
  while read -rp $'\nCikk száma (Enter = kilépés): ' choice && [[ -n $choice ]]; do
    if [[ $choice =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= k )); then
      xdg-open "${links[choice-1]}" >/dev/null 2>&1 &
    else
      echo "1 és $k közötti számot adj meg."
    fi
  done
}

# ---------- HTML mód ----------
# Az alapértelmezett WEBBÖNGÉSZŐBEN nyit meg (nem a .html fájltípus megnyitójában,
# ami lehet egy szerkesztő vagy más program is)
open_in_browser() {
  local browser
  browser=$(xdg-settings get default-web-browser 2>/dev/null || true)
  if [[ -n $browser ]] && command -v gtk-launch >/dev/null; then
    gtk-launch "$browser" "$1" >/dev/null 2>&1 && return
  fi
  if command -v x-www-browser >/dev/null; then
    x-www-browser "$1" >/dev/null 2>&1 & return
  fi
  xdg-open "$1" >/dev/null 2>&1 &
}

# HTML-escape; a csereszövegek idézőjelben, hogy az & ne legyen különleges jel (Bash 5.2)
esc() { local s=$1; s=${s//&/"&amp;"}; s=${s//</"&lt;"}; s=${s//>/"&gt;"}; s=${s//\"/"&quot;"}; printf '%s' "$s"; }

# Kategória → rövid azonosító a CSS-hez és a szűrőhöz
cat_id() {
  case $1 in
    "Belföld") echo belfold ;; "Külföld") echo kulfold ;; "Gazdaság") echo gazdasag ;;
    "Tech & tudomány") echo tech ;; "Sport") echo sport ;; "Kultúra & életmód") echo kultura ;;
    "Vélemény") echo velemeny ;; *) echo egyeb ;;
  esac
}
# Forrásnév / csoportnév → azonosító (csak ékezet nélküli betűk és számok)
ascii_id() { local s; s=$(iconv -f UTF-8 -t ASCII//TRANSLIT <<< "${1,,}" 2>/dev/null || echo "${1,,}"); echo "${s//[^a-z0-9]/}"; }
src_id() { echo "s-$(ascii_id "$1")"; }
grp_id() { echo "g-$(ascii_id "$1")"; }

day_label() {
  local d=$1
  if [[ $d == "$TODAY" ]]; then echo "Ma"
  elif [[ $d == "$YESTERDAY" ]]; then echo "Tegnap"
  else date -d "$d" '+%B %-d.'; fi
}

html_head() {
  cat <<'EOF'
<!doctype html>
<html lang="hu"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Hírek</title>
<meta name="robots" content="noindex, nofollow, noarchive">
<meta name="referrer" content="no-referrer">
<meta name="theme-color" content="#f4f2ee" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#121214" media="(prefers-color-scheme: dark)">
<link rel="manifest" href="manifest.webmanifest">
<link rel="icon" href="icon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="icon-192.png">
<style>
  :root {
    --bg:#f4f2ee; --surface:#ffffff; --surface-2:#faf9f6; --text:#1b1b1d; --muted:#6c6b70;
    --line:#e6e3dc; --accent:#2f5fd0; --new:#13803b; --shadow:0 1px 2px rgba(0,0,0,.04), 0 4px 16px rgba(0,0,0,.05);
    --c-belfold:#c2410c; --c-kulfold:#1d4ed8; --c-gazdasag:#047857; --c-tech:#7c3aed;
    --c-sport:#0e7490; --c-kultura:#be185d; --c-velemeny:#a16207; --c-egyeb:#57534e;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg:#121214; --surface:#1c1c1f; --surface-2:#232327; --text:#ededee; --muted:#9d9ca3;
      --line:#2d2d32; --accent:#7aa2ff; --new:#4cc274; --shadow:0 1px 2px rgba(0,0,0,.3);
      --c-belfold:#fb923c; --c-kulfold:#7aa2ff; --c-gazdasag:#34d399; --c-tech:#b794f6;
      --c-sport:#38bdf8; --c-kultura:#f472b6; --c-velemeny:#facc15; --c-egyeb:#a8a29e;
    }
  }
  * { box-sizing:border-box; }
  html { scroll-padding-top:150px; }
  body { margin:0; background:var(--bg); color:var(--text);
         font:15px/1.5 "Inter", system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }
  .wrap { max-width:920px; margin:0 auto; padding:0 20px; }

  /* Fejléc és szűrősáv */
  .top { position:sticky; top:0; z-index:5; background:color-mix(in srgb, var(--bg) 88%, transparent);
         backdrop-filter:blur(10px); border-bottom:1px solid var(--line); }
  .head { display:flex; align-items:center; gap:14px; padding:16px 0 10px; flex-wrap:wrap; }
  .logo { font-size:22px; font-weight:800; letter-spacing:-.02em; margin:0; }
  .logo span { color:var(--accent); }
  .meta { color:var(--muted); font-size:13px; }
  .meta b { color:var(--new); }
  .search { margin-left:auto; flex:0 1 260px; position:relative; }
  .refresh { border:1px solid var(--line); background:var(--surface); color:var(--text); width:36px; height:36px;
             border-radius:50%; cursor:pointer; display:grid; place-items:center; flex:none; }
  .refresh:hover { border-color:var(--muted); }
  .refresh.spin svg { animation:spin .8s linear infinite; }
  @keyframes spin { to { rotate:360deg; } }
  .search input { width:100%; padding:8px 12px 8px 32px; border-radius:999px; border:1px solid var(--line);
                  background:var(--surface); color:var(--text); font:inherit; font-size:14px; outline:none; }
  .search input:focus { border-color:var(--accent); box-shadow:0 0 0 3px color-mix(in srgb, var(--accent) 20%, transparent); }
  .search svg { position:absolute; left:11px; top:50%; translate:0 -50%; color:var(--muted); }
  .filters { display:flex; flex-wrap:wrap; gap:6px; padding:0 0 12px; }
  .filters + .filters { padding-top:0; }
  .filters::-webkit-scrollbar { display:none; }
  .chip { flex:none; border:1px solid var(--line); background:var(--surface); color:var(--text);
          padding:5px 12px; border-radius:999px; font:inherit; font-size:13px; cursor:pointer;
          display:inline-flex; align-items:center; gap:6px; transition:background .15s, border-color .15s; }
  .chip:hover { border-color:var(--muted); }
  .chip .n { color:var(--muted); font-size:12px; font-variant-numeric:tabular-nums; }
  .chip .dot { width:8px; height:8px; border-radius:50%; background:var(--c); }
  .chip[aria-pressed="true"] { background:var(--text); color:var(--bg); border-color:var(--text); }
  .chip[aria-pressed="true"] .n { color:inherit; opacity:.7; }
  .sep { width:1px; background:var(--line); margin:2px 4px; flex:none; }

  /* Csoportfülek (Magyar / Szeged / Nemzetközi) */
  .tabs { display:flex; gap:4px; margin:0 0 12px; padding:4px; background:var(--surface-2); border:1px solid var(--line);
          border-radius:12px; width:max-content; max-width:100%; overflow-x:auto; scrollbar-width:none; }
  .tab { border:0; background:transparent; color:var(--muted); font:inherit; font-size:14px; font-weight:600;
         padding:6px 16px; border-radius:9px; cursor:pointer; display:inline-flex; align-items:center; gap:7px; flex:none; }
  .tab:hover { color:var(--text); }
  .tab .n { font-size:12px; font-weight:500; opacity:.7; font-variant-numeric:tabular-nums; }
  .tab[aria-pressed="true"] { background:var(--surface); color:var(--text); box-shadow:0 1px 3px rgba(0,0,0,.12); }
  .grp { font-size:11px; color:var(--muted); border:1px solid var(--line); border-radius:5px; padding:0 5px; }

  /* Hírlista */
  main { padding:8px 0 48px; }
  .day { font-size:13px; font-weight:700; text-transform:uppercase; letter-spacing:.08em; color:var(--muted);
         margin:26px 0 10px; }
  .card { display:grid; grid-template-columns:1fr 132px; gap:16px; background:var(--surface);
          border:1px solid var(--line); border-radius:14px; padding:14px 16px; margin-bottom:10px;
          box-shadow:var(--shadow); transition:transform .15s, border-color .15s; position:relative; }
  .card:hover { border-color:color-mix(in srgb, var(--cat) 45%, var(--line)); transform:translateY(-1px); }
  .card.noimg { grid-template-columns:1fr; }
  .card::before { content:""; position:absolute; left:0; top:14px; bottom:14px; width:3px; border-radius:0 3px 3px 0;
                  background:var(--cat); }
  .info { display:flex; align-items:center; gap:8px; flex-wrap:wrap; font-size:12px; color:var(--muted); margin-bottom:4px; }
  .src { font-weight:700; color:var(--text); }
  .cat { color:var(--cat); font-weight:600; }
  .new { background:color-mix(in srgb, var(--new) 15%, transparent); color:var(--new); font-weight:700;
         font-size:11px; padding:1px 7px; border-radius:999px; letter-spacing:.03em; }
  .card h3 { margin:0; font-size:17px; line-height:1.35; letter-spacing:-.01em; }
  .card h3 a { color:inherit; text-decoration:none; }
  .card h3 a::after { content:""; position:absolute; inset:0; }      /* az egész kártya kattintható */
  .card:hover h3 a { color:var(--accent); }
  .card h3 a:visited { color:var(--muted); }
  .card p { margin:6px 0 0; color:var(--muted); font-size:14px;
            display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; overflow:hidden; }
  .thumb { width:132px; aspect-ratio:4/3; border-radius:10px; object-fit:cover; background:var(--surface-2); align-self:center; }
  .empty { text-align:center; color:var(--muted); padding:60px 0; }
  .err { color:#c62828; font-size:13px; margin-top:8px; }
  .c-belfold{--cat:var(--c-belfold)} .c-kulfold{--cat:var(--c-kulfold)} .c-gazdasag{--cat:var(--c-gazdasag)}
  .c-tech{--cat:var(--c-tech)} .c-sport{--cat:var(--c-sport)} .c-kultura{--cat:var(--c-kultura)}
  .c-velemeny{--cat:var(--c-velemeny)} .c-egyeb{--cat:var(--c-egyeb)}
  [hidden] { display:none !important; }

  @media (max-width:600px) {
    .wrap { padding:0 16px; }
    /* Fejléc telefonon: 1. sor logó + frissítés, 2. sor állapot, 3. sor kereső */
    .head { padding-top:calc(12px + env(safe-area-inset-top)); gap:8px 12px; }
    .refresh { order:2; margin-left:auto; }
    .meta { order:3; flex-basis:100%; font-size:12px; }
    .search { order:4; flex:1 1 100%; margin-left:0; }
    .search input { padding-top:9px; padding-bottom:9px; font-size:16px; }   /* 16px: a telefon nem nagyít rá */
    .tabs { width:100%; }
    .tab { flex:1; justify-content:center; padding:7px 6px; font-size:13.5px; }
    .tab .n { display:none; }
    .chip { padding:7px 13px; }
    .filters { flex-wrap:nowrap; overflow-x:auto; scrollbar-width:none; }   /* telefonon vízszintesen görgethető */
    .card { grid-template-columns:1fr 88px; gap:12px; padding:12px 14px; }
    .thumb { width:88px; }
    .card h3 { font-size:16px; }
    .card p { display:none; }
  }
</style></head><body>
EOF
}

html_script() {
  cat <<'EOF'
<script>
(() => {
  const cards = [...document.querySelectorAll('.card')];
  const days = [...document.querySelectorAll('.day')];
  const buttons = [...document.querySelectorAll('[data-f]')];
  const q = document.getElementById('q');
  const empty = document.getElementById('empty');
  const state = { grp: 'all', cat: 'all', src: 'all', onlyNew: false, text: '' };
  try { Object.assign(state, JSON.parse(localStorage.getItem('hirek-szuro') || '{}'), { text: '' }); } catch (e) {}

  const norm = s => s.toLowerCase().normalize('NFD').replace(/\p{Diacritic}/gu, '');
  cards.forEach(c => { c._text = norm(c.textContent); });

  // --- „ÚJ” jelölés: a böngésző jegyzi meg, mely híreket látta már (eszközönként külön) ---
  const SEEN_KEY = 'hirek-latott';
  let seen = null;
  try { seen = new Set(JSON.parse(localStorage.getItem(SEEN_KEY) || '[]')); } catch (e) {}
  let newCount = 0;
  for (const c of cards) {
    const isNew = seen ? !seen.has(c.dataset.link) : false;
    c.dataset.new = isNew ? '1' : '0';
    if (isNew) { newCount++; c.querySelector('.info').insertAdjacentHTML('beforeend', '<span class="new">ÚJ</span>'); }
  }
  if (seen) {
    const all = [...cards.map(c => c.dataset.link), ...seen].filter((v, i, a) => a.indexOf(v) === i).slice(0, 3000);
    try { localStorage.setItem(SEEN_KEY, JSON.stringify(all)); } catch (e) {}
  }

  // --- Dátumok a néző saját idejéhez igazítva (a lap órákkal később is megnyitható) ---
  const pad = n => String(n).padStart(2, '0');
  const ymd = d => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  const now = new Date(), today = ymd(now), yest = ymd(new Date(now - 864e5));
  const hm = d => `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  document.querySelectorAll('.day[data-day]').forEach(h => {
    const d = h.dataset.day;
    h.textContent = d === today ? 'Ma' : d === yest ? 'Tegnap'
      : new Date(d + 'T12:00').toLocaleDateString('hu-HU', { month: 'long', day: 'numeric', weekday: 'long' });
  });
  document.querySelectorAll('.t[data-ts]:not([data-ts="0"])').forEach(t => {
    const d = new Date(+t.dataset.ts * 1000);
    t.textContent = ymd(d) === today ? hm(d) : d.toLocaleDateString('hu-HU', { month: 'short', day: 'numeric' }) + ' ' + hm(d);
  });
  const meta = document.getElementById('meta');
  if (meta) {
    const built = new Date(+meta.dataset.ts * 1000), mins = Math.round((now - built) / 60000);
    const ago = mins < 1 ? 'most' : mins < 60 ? `${mins} perce` : `${Math.floor(mins / 60)} órája`;
    meta.innerHTML = `Frissítve: ${hm(built)} (${ago}) · ${cards.length} hír` + (seen ? ` · <b>${newCount} új</b>` : '');
  }

  // --- Frissítés gomb és offline gyorsítótár (csak webszerverről, file:// alatt nem) ---
  document.getElementById('refresh')?.addEventListener('click', e => {
    e.currentTarget.classList.add('spin'); location.reload();
  });
  if ('serviceWorker' in navigator && location.protocol.startsWith('http')) {
    navigator.serviceWorker.register('sw.js').catch(() => {});
  }

  // Megfelel-e a kártya a szűrőknek; „skip” dimenziót kihagyja (a darabszámokhoz)
  function matches(c, st, skip) {
    return (skip === 'grp' || st.grp === 'all' || c.dataset.grp === st.grp)
        && (skip === 'cat' || st.cat === 'all' || c.dataset.cat === st.cat)
        && (skip === 'src' || st.src === 'all' || c.dataset.src === st.src)
        && (skip === 'new' || !st.onlyNew || c.dataset.new === '1')
        && (!st.text || c._text.includes(st.text));
  }
  const count = (dim, val) => cards.filter(c => matches(c, state, dim) && (val === 'all' || c.dataset[dim] === val)).length;

  function apply() {
    const st = { ...state, text: norm(state.text.trim()) };
    let shown = 0;
    for (const c of cards) { const ok = matches(c, st); c.hidden = !ok; if (ok) shown++; }
    for (const d of days) {           // üres nap-fejlécek elrejtése
      let n = d.nextElementSibling, any = false;
      while (n && !n.classList.contains('day')) { if (!n.hidden) { any = true; break; } n = n.nextElementSibling; }
      d.hidden = !any;
    }
    empty.hidden = shown > 0;
    const saved = state.text; state.text = st.text;
    for (const b of buttons) {        // darabszámok frissítése, üres gombok elrejtése
      const [k, v] = b.dataset.f.split(':');
      const pressed = k === 'new' ? state.onlyNew : state[k] === v;
      b.setAttribute('aria-pressed', String(pressed));
      if (k === 'new') continue;
      const n = count(k, v);
      const el = b.querySelector('.n'); if (el) el.textContent = n;
      b.hidden = n === 0 && v !== 'all' && !pressed;
    }
    state.text = saved;
    try { localStorage.setItem('hirek-szuro', JSON.stringify({ grp: state.grp, cat: state.cat, src: state.src, onlyNew: state.onlyNew })); } catch (e) {}
  }

  document.addEventListener('click', e => {
    const b = e.target.closest('[data-f]'); if (!b) return;
    const [k, v] = b.dataset.f.split(':');
    if (k === 'new') state.onlyNew = !state.onlyNew;
    else state[k] = v;
    if (k === 'grp') {                // csoportváltáskor a máshova tartozó forrás/kategória szűrő törlődik
      if (state.src !== 'all' && count('src', state.src) === 0) state.src = 'all';
      if (state.cat !== 'all' && count('cat', state.cat) === 0) state.cat = 'all';
    }
    apply();
  });
  q.addEventListener('input', () => { state.text = q.value; apply(); });
  document.addEventListener('keydown', e => {
    if (e.key === '/' && document.activeElement !== q) { e.preventDefault(); q.focus(); }
    if (e.key === 'Escape') { q.value = ''; state.text = ''; q.blur(); apply(); }
  });
  apply();
})();
</script>
EOF
}

show_html() {
  local epoch src grp cat title link desc img day lastday="" total c cid n sid g
  total=$(wc -l < "$TMP/all.tsv")

  {
    html_head
    printf '<div class="top"><div class="wrap">\n<div class="head"><h1 class="logo">Hírek<span>.</span></h1>'
    # A pontos szöveget (hány perce, hány új) a böngészőben a JavaScript írja ki
    printf '<span class="meta" id="meta" data-ts="%s">Frissítve: %s · %d hír</span>\n' "$(date +%s)" "$(date '+%Y. %m. %d. %H:%M')" "$total"
    printf '<label class="search"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>'
    printf '<input id="q" type="search" placeholder="Keresés…  ( / )" autocomplete="off"></label>'
    printf '<button class="refresh" id="refresh" title="Frissítés" aria-label="Frissítés"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"><path d="M20 11a8 8 0 1 0-2.3 5.7"/><path d="M20 4v7h-7"/></svg></button></div>\n'

    # Csoportfülek (csak ha egynél több csoport van)
    if (( ${#GRPS[@]} > 1 )); then
      printf '<nav class="tabs" aria-label="Csoportok"><button class="tab" data-f="grp:all">Mind <span class="n">%d</span></button>\n' "$total"
      for g in "${GRPS[@]}"; do
        n=$(awk -F'\t' -v g="$g" '$3 == g' "$TMP/all.tsv" | wc -l)
        printf '<button class="tab" data-f="grp:%s">%s <span class="n">%d</span></button>\n' "$(grp_id "$g")" "$(esc "$g")" "$n"
      done
      printf '</nav>\n'
    fi

    # Kategória-szűrők (a darabszámokat a böngészőben a JavaScript frissíti a többi szűrő szerint)
    printf '<nav class="filters" aria-label="Kategóriák"><button class="chip" data-f="cat:all">Mind <span class="n">%d</span></button>\n' "$total"
    for c in "${CATEGORIES[@]}"; do
      n=$(awk -F'\t' -v c="$c" '$4 == c' "$TMP/all.tsv" | wc -l)
      (( n )) || continue
      cid=$(cat_id "$c")
      printf '<button class="chip c-%s" data-f="cat:%s" style="--c:var(--cat)"><span class="dot"></span>%s <span class="n">%d</span></button>\n' \
        "$cid" "$cid" "$(esc "$c")" "$n"
    done
    printf '</nav>\n'

    # Forrás-szűrők + „csak új”
    printf '<nav class="filters" aria-label="Források"><button class="chip" data-f="src:all">Minden forrás</button>\n'
    for src in "${NAMES[@]}"; do
      n=$(awk -F'\t' -v s="$src" '$2 == s' "$TMP/all.tsv" | wc -l)
      printf '<button class="chip" data-f="src:%s">%s <span class="n">%d</span></button>\n' "$(src_id "$src")" "$(esc "$src")" "$n"
    done
    printf '<span class="sep"></span><button class="chip" data-f="new:1">Csak új</button></nav>\n'
    printf '</div></div>\n<main class="wrap">\n'

    if (( ${#FAILED[@]} )); then
      printf '<div class="err">Nem sikerült letölteni: %s</div>\n' "$(esc "${FAILED[*]}")"
    fi

    while IFS=$'\t' read -r epoch src grp cat title link desc img; do
      if (( epoch > 0 )); then day=$(date -d "@$epoch" +%F); else day="?"; fi
      if [[ $day != "$lastday" ]]; then
        if [[ $day == "?" ]]; then printf '<h2 class="day">Dátum nélkül</h2>\n'
        else printf '<h2 class="day" data-day="%s">%s</h2>\n' "$day" "$(day_label "$day")"; fi
        lastday=$day
      fi
      cid=$(cat_id "$cat"); sid=$(src_id "$src")
      printf '<article class="card c-%s%s" data-grp="%s" data-cat="%s" data-src="%s" data-new="0" data-link="%s"><div>' \
        "$cid" "$( [[ -z $img ]] && echo " noimg")" "$(grp_id "$grp")" "$cid" "$sid" "$(esc "$link")"
      printf '<div class="info"><span class="src">%s</span><span class="cat">%s</span><span class="t" data-ts="%s">%s</span></div>' \
        "$(esc "$src")" "$(esc "$cat")" "$epoch" "$(fmt_time "$epoch")"
      printf '<h3><a href="%s" target="_blank" rel="noopener">%s</a></h3>' "$(esc "$link")" "$(esc "$title")"
      [[ -n $desc ]] && printf '<p>%s</p>' "$(esc "$desc")"
      printf '</div>'
      [[ -n $img ]] && printf '<img class="thumb" src="%s" alt="" loading="lazy" referrerpolicy="no-referrer" onerror="%s">' \
        "$(esc "$img")" "this.closest('.card').classList.add('noimg');this.remove();"
      printf '</article>\n'
    done < "$TMP/all.tsv"

    printf '<div class="empty" id="empty" hidden>Nincs a szűrésnek megfelelő hír.</div>\n</main>\n'
    html_script
    printf '</body></html>\n'
  } > "$OUT_HTML"

  echo "Kész: $OUT_HTML ($total hír)"
  (( OPEN )) && [[ ${HIREK_NO_OPEN:-0} != 1 ]] && open_in_browser "$OUT_HTML"
  return 0
}

if [[ $MODE == term ]]; then show_terminal; else show_html; fi
