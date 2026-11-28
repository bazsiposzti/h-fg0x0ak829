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
<meta name="theme-color" content="#f5f3ef" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#111113" media="(prefers-color-scheme: dark)">
<link rel="manifest" href="manifest.webmanifest">
<link rel="icon" href="icon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="icon-192.png">
<script>
  // A választott téma beállítása még kirajzolás előtt (különben felvillanna a másik)
  try { const t = localStorage.getItem('hirek-tema'); if (t) document.documentElement.dataset.theme = t; } catch (e) {}
</script>
<style>
  /* ---------- Színek és alapértékek ---------- */
  :root {
    --bg:#f5f3ef; --surface:#ffffff; --surface-2:#efece6; --text:#18181b; --muted:#6b6a70; --faint:#9a9893;
    --line:#e6e2da; --accent:#3155d4; --new:#13803b; --hh:64px;
    --shadow:0 1px 2px rgba(20,20,30,.04), 0 6px 20px rgba(20,20,30,.05);
    --c-belfold:#c2410c; --c-kulfold:#1d4ed8; --c-gazdasag:#047857; --c-tech:#7c3aed;
    --c-sport:#0e7490; --c-kultura:#be185d; --c-velemeny:#a16207; --c-egyeb:#57534e;
    color-scheme: light;
  }
  :root[data-theme="dark"] {
    --bg:#111113; --surface:#1b1b1e; --surface-2:#242428; --text:#ececee; --muted:#a1a0a7; --faint:#6f6e75;
    --line:#2c2c31; --accent:#86a6ff; --new:#4cc274; --shadow:0 1px 2px rgba(0,0,0,.35);
    --c-belfold:#fb923c; --c-kulfold:#86a6ff; --c-gazdasag:#34d399; --c-tech:#b794f6;
    --c-sport:#38bdf8; --c-kultura:#f472b6; --c-velemeny:#facc15; --c-egyeb:#a8a29e;
    color-scheme: dark;
  }
  @media (prefers-color-scheme: dark) {
    :root:not([data-theme="light"]) {
      --bg:#111113; --surface:#1b1b1e; --surface-2:#242428; --text:#ececee; --muted:#a1a0a7; --faint:#6f6e75;
      --line:#2c2c31; --accent:#86a6ff; --new:#4cc274; --shadow:0 1px 2px rgba(0,0,0,.35);
      --c-belfold:#fb923c; --c-kulfold:#86a6ff; --c-gazdasag:#34d399; --c-tech:#b794f6;
      --c-sport:#38bdf8; --c-kultura:#f472b6; --c-velemeny:#facc15; --c-egyeb:#a8a29e;
      color-scheme: dark;
    }
  }
  .c-belfold{--cat:var(--c-belfold)} .c-kulfold{--cat:var(--c-kulfold)} .c-gazdasag{--cat:var(--c-gazdasag)}
  .c-tech{--cat:var(--c-tech)} .c-sport{--cat:var(--c-sport)} .c-kultura{--cat:var(--c-kultura)}
  .c-velemeny{--cat:var(--c-velemeny)} .c-egyeb{--cat:var(--c-egyeb)}

  * { box-sizing:border-box; }
  html { scroll-padding-top:calc(var(--hh) + 120px); -webkit-text-size-adjust:100%; }
  body { margin:0; background:var(--bg); color:var(--text);
         font:15px/1.5 system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", sans-serif;
         -webkit-font-smoothing:antialiased; }
  button { font:inherit; color:inherit; }
  [hidden] { display:none !important; }
  .wrap { max-width:1140px; margin:0 auto; padding:0 24px; }
  :focus-visible { outline:2px solid var(--accent); outline-offset:2px; }

  /* ---------- Fejléc ---------- */
  .top { position:sticky; top:0; z-index:20; background:color-mix(in srgb, var(--bg) 90%, transparent);
         backdrop-filter:saturate(1.4) blur(12px); -webkit-backdrop-filter:saturate(1.4) blur(12px);
         border-bottom:1px solid var(--line); transition:transform .25s ease; }
  .bar { display:flex; align-items:center; gap:14px; min-height:var(--hh); padding-top:env(safe-area-inset-top); }
  .brand { display:flex; align-items:center; gap:10px; text-decoration:none; color:inherit; flex:none; }
  .brand img { width:30px; height:30px; border-radius:8px; }
  .brand span { font-size:20px; font-weight:800; letter-spacing:-.03em; }
  .when { display:flex; flex-direction:column; line-height:1.25; min-width:0; }
  .when b { font-size:13px; font-weight:600; }
  .meta { color:var(--muted); font-size:12px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  .meta b { color:var(--new); font-weight:600; }
  .search { margin-left:auto; flex:0 1 300px; position:relative; }
  .search input { width:100%; padding:9px 36px 9px 34px; border-radius:12px; border:1px solid var(--line);
                  background:var(--surface); color:var(--text); font:inherit; font-size:14px; outline:none;
                  transition:border-color .15s, box-shadow .15s; }
  .search input:focus { border-color:var(--accent); box-shadow:0 0 0 3px color-mix(in srgb, var(--accent) 18%, transparent); }
  .search input::-webkit-search-cancel-button { display:none; }
  .search > svg { position:absolute; left:12px; top:50%; translate:0 -50%; color:var(--muted); pointer-events:none; }
  .search kbd { position:absolute; right:10px; top:50%; translate:0 -50%; font:11px/1 ui-monospace, monospace; color:var(--muted);
                border:1px solid var(--line); border-radius:5px; padding:3px 5px; background:var(--surface-2); }
  .search input:focus ~ kbd, .search input:not(:placeholder-shown) ~ kbd { display:none; }
  .icon-btn { width:38px; height:38px; border-radius:12px; border:1px solid var(--line); background:var(--surface);
              display:grid; place-items:center; cursor:pointer; flex:none; transition:border-color .15s, background .15s; }
  .icon-btn:hover { border-color:var(--faint); }
  .icon-btn.spin svg { animation:spin .8s linear infinite; }
  @keyframes spin { to { rotate:360deg; } }

  /* ---------- Elrendezés: oldalsáv + hírfolyam ---------- */
  .layout { display:grid; grid-template-columns:236px minmax(0, 1fr); gap:36px; align-items:start; }
  .side { position:sticky; top:calc(var(--hh) + 20px); max-height:calc(100vh - var(--hh) - 40px); overflow-y:auto;
          padding:20px 2px 24px; scrollbar-width:thin; }
  .side h4 { margin:22px 10px 8px; font-size:11px; font-weight:700; letter-spacing:.09em; text-transform:uppercase; color:var(--faint); }
  .tabs, .filters { display:flex; flex-direction:column; gap:2px; }
  .tab, .chip { display:flex; align-items:center; gap:10px; width:100%; text-align:left; border:0; background:transparent;
                padding:7px 10px; border-radius:10px; cursor:pointer; font-size:14px; color:var(--text);
                transition:background .12s, color .12s; }
  .tab { font-weight:600; padding:9px 10px; }
  .tab svg { color:var(--muted); flex:none; }
  .tab:hover, .chip:hover { background:var(--surface-2); }
  .tab[aria-pressed="true"], .chip[aria-pressed="true"] { background:var(--surface); box-shadow:var(--shadow); }
  .tab[aria-pressed="true"] svg { color:var(--accent); }
  .tab .n, .chip .n { margin-left:auto; color:var(--faint); font-size:12px; font-variant-numeric:tabular-nums; font-weight:500; }
  .dot { width:9px; height:9px; border-radius:3px; background:var(--cat, var(--faint)); flex:none; }
  .badge { width:20px; height:20px; border-radius:6px; background:var(--src); color:#fff; flex:none;
           display:inline-grid; place-items:center; font-size:9.5px; font-weight:800; letter-spacing:-.02em; line-height:1;
           box-shadow:inset 0 0 0 1px rgba(255,255,255,.14); }
  .opts .chip svg { color:var(--muted); flex:none; }
  .keys { margin:22px 10px 0; color:var(--faint); font-size:12px; line-height:1.7; }
  .keys kbd { font:11px/1 ui-monospace, monospace; border:1px solid var(--line); border-radius:4px; padding:2px 4px; background:var(--surface); }
  .m-only { display:none !important; }

  /* ---------- Hírfolyam ---------- */
  main { padding:12px 0 64px; min-width:0; }
  .err { color:#c62828; font-size:13px; margin:12px 0 0; }
  .day { display:flex; align-items:center; gap:12px; margin:28px 0 12px; font-size:13px; font-weight:700;
         letter-spacing:.06em; text-transform:uppercase; color:var(--muted); }
  .day::after { content:""; flex:1; height:1px; background:var(--line); }
  .card { position:relative; display:grid; grid-template-columns:minmax(0, 1fr) 148px; gap:18px; align-items:center;
          background:var(--surface); border:1px solid var(--line); border-radius:16px; padding:16px 16px 16px 18px;
          margin-bottom:12px; box-shadow:var(--shadow); transition:transform .15s, border-color .15s, box-shadow .15s; }
  .card:hover { transform:translateY(-1px); border-color:color-mix(in srgb, var(--cat) 40%, var(--line)); }
  .card.noimg { grid-template-columns:minmax(0, 1fr); }
  .card.kb { border-color:var(--accent); box-shadow:0 0 0 3px color-mix(in srgb, var(--accent) 22%, transparent); }
  .info { display:flex; align-items:center; gap:7px; flex-wrap:wrap; font-size:12.5px; color:var(--muted); margin-bottom:6px; }
  .info .src { font-weight:700; color:var(--text); }
  .info .cat { color:var(--cat); font-weight:600; }
  .info .sep { color:var(--faint); }
  .new { background:color-mix(in srgb, var(--new) 14%, transparent); color:var(--new); font-weight:700;
         font-size:10.5px; padding:2px 7px; border-radius:999px; letter-spacing:.04em; }
  .card h3 { margin:0; font-size:17.5px; line-height:1.35; letter-spacing:-.012em; font-weight:700; text-wrap:pretty; }
  .card h3 a { color:inherit; text-decoration:none; }
  .card h3 a::after { content:""; position:absolute; inset:0; border-radius:inherit; }   /* az egész kártya kattintható */
  .card:hover h3 a { color:var(--accent); }
  .card.read h3 { color:var(--muted); font-weight:600; }
  .card.read .badge { opacity:.55; }
  .card p { margin:6px 0 0; color:var(--muted); font-size:14px; line-height:1.5;
            display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; overflow:hidden; }
  .thumb { width:148px; aspect-ratio:4/3; border-radius:11px; object-fit:cover; background:var(--surface-2);
           opacity:0; transition:opacity .3s; }
  .thumb.ok { opacity:1; }

  /* Vezető hír: az első képes hír nagyban */
  .card.hero { grid-template-columns:minmax(0, 1fr); padding:0; overflow:hidden; gap:0; }
  .card.hero .thumb { order:-1; width:100%; aspect-ratio:16/8; border-radius:0; }
  .card.hero > div { padding:18px 22px 22px; }
  .card.hero h3 { font-size:clamp(20px, 2.6vw, 26px); line-height:1.25; letter-spacing:-.02em; }
  .card.hero p { -webkit-line-clamp:3; font-size:15px; }

  /* Kompakt nézet: sűrű lista kép és leírás nélkül */
  body.compact .card { grid-template-columns:minmax(0, 1fr); border-radius:0; border-width:0 0 1px; box-shadow:none;
                       margin:0; padding:11px 6px 11px 14px; background:transparent; }
  body.compact .card:hover { transform:none; background:var(--surface); }
  body.compact .card::before { content:""; position:absolute; left:0; top:13px; bottom:13px; width:3px; border-radius:3px; background:var(--cat); }
  body.compact .thumb, body.compact .card p { display:none; }
  body.compact .card h3 { font-size:15.5px; font-weight:600; }
  body.compact .info { margin-bottom:2px; }

  /* Régi hírek figyelmeztetés */
  .stale { display:flex; gap:10px; align-items:flex-start; margin:16px 0 0; padding:12px 14px; border-radius:12px;
           background:color-mix(in srgb, #d97706 12%, var(--surface)); border:1px solid color-mix(in srgb, #d97706 35%, var(--line));
           font-size:13.5px; color:var(--text); }
  .stale svg { color:#d97706; flex:none; margin-top:1px; }
  .stale button { margin-left:auto; flex:none; border:1px solid var(--line); background:var(--surface); border-radius:9px; padding:5px 10px; cursor:pointer; font-size:13px; }

  /* Szűrőpanel (csak telefonon/tableten használt) */
  .sheet-bg, .sheet { display:none; }
  .empty { text-align:center; color:var(--muted); padding:72px 16px; }
  .empty svg { color:var(--faint); }
  .empty p { margin:10px 0 16px; }
  .empty button { border:1px solid var(--line); background:var(--surface); border-radius:10px; padding:8px 14px; cursor:pointer; }
  .fab { position:fixed; right:22px; bottom:22px; z-index:15; width:46px; height:46px; border-radius:50%;
         border:1px solid var(--line); background:var(--surface); box-shadow:0 6px 24px rgba(0,0,0,.14);
         display:grid; place-items:center; cursor:pointer; }

  /* ---------- Tablet és telefon ---------- */
  @media (max-width:959px) {
    :root { --hh:58px; }
    .wrap { padding:0 16px; }
    .layout { display:block; }
    .when { display:none; }
    .search { flex:1 1 auto; margin-left:0; }
    .search kbd, .keys, .side h4, .d-only, .side .srcs, #theme { display:none !important; }
    .m-only { display:flex !important; }
    /* Szűrősáv a fejléc alatt, vízszintesen görgethető sorokkal */
    .side { position:sticky; top:var(--hh); z-index:19; max-height:none; overflow:visible; margin:0 -16px; padding:8px 16px 10px;
            background:var(--bg); border-bottom:1px solid var(--line); transition:top .25s ease; }
    .filters { flex-direction:row; overflow-x:auto; scrollbar-width:none; gap:6px; padding:2px 0; }
    .filters::-webkit-scrollbar { display:none; }
    .filters + .filters, .side-sec + .side-sec { margin-top:6px; }
    .chip { width:auto; flex:none; border:1px solid var(--line); background:var(--surface); border-radius:999px; padding:8px 14px; font-size:14px; min-height:38px; }
    .chip[aria-pressed="true"] { background:var(--text); color:var(--bg); border-color:var(--text); box-shadow:none; }
    .chip[aria-pressed="true"] .n { color:inherit; opacity:.7; }
    .chip .n { margin-left:2px; }
    .badge { width:18px; height:18px; font-size:8.5px; }
    /* Csoportok: alsó navigációs sáv */
    .tabs { position:fixed; left:0; right:0; bottom:0; z-index:25; flex-direction:row; gap:0;
            background:color-mix(in srgb, var(--surface) 94%, transparent); border-top:1px solid var(--line);
            padding:6px 6px calc(6px + env(safe-area-inset-bottom)); }
    .tab { flex:1; flex-direction:column; gap:3px; padding:6px 2px; font-size:11.5px; font-weight:600; text-align:center;
           color:var(--muted); border-radius:12px; position:relative; min-height:50px; }
    .tab .flag { position:absolute; top:5px; left:calc(50% + 7px); width:8px; height:8px; border-radius:50%; background:var(--accent);
                 box-shadow:0 0 0 2px var(--surface); }
    .tab .n { display:none; }
    .tab[aria-pressed="true"] { background:transparent; box-shadow:none; color:var(--accent); }
    .tab[aria-pressed="true"] svg { color:var(--accent); }
    main { padding-bottom:calc(96px + env(safe-area-inset-bottom)); }
    .fab { bottom:calc(84px + env(safe-area-inset-bottom)); right:16px; }
    /* Egy sorba férő hírfejléc: a rovat neve szükség esetén rövidül, az ÚJ címke nem csúszik új sorba */
    .info { flex-wrap:nowrap; white-space:nowrap; min-width:0; }
    .info .cat { overflow:hidden; text-overflow:ellipsis; min-width:0; }
    .card.hero .thumb { aspect-ratio:2/1; }

    /* Szűrőpanel alulról felcsúszva */
    .sheet-bg { display:block; position:fixed; inset:0; z-index:39; background:rgba(0,0,0,.35); opacity:0; transition:opacity .2s; }
    .sheet { display:block; position:fixed; left:0; right:0; bottom:0; z-index:40; max-height:82vh; overflow-y:auto;
             background:var(--surface); border-radius:20px 20px 0 0; box-shadow:0 -8px 32px rgba(0,0,0,.18);
             padding:8px 18px calc(20px + env(safe-area-inset-bottom)); transform:translateY(105%); transition:transform .25s ease; }
    body.sheet-open .sheet { transform:none; }
    body.sheet-open .sheet-bg { opacity:1; }
    body.sheet-open { overflow:hidden; }
    .sheet-bg[hidden], .sheet[hidden] { display:none !important; }
    .grab { width:40px; height:5px; border-radius:3px; background:var(--line); margin:4px auto 10px; }
    .sheet-head { display:flex; align-items:center; justify-content:space-between; }
    .sheet-head h3 { margin:0; font-size:18px; }
    .sheet-head button { border:0; background:var(--accent); color:#fff; font-weight:600; border-radius:10px; padding:8px 16px; cursor:pointer; }
    .sheet h4 { display:block !important; margin:20px 0 10px; font-size:12px; font-weight:700; letter-spacing:.08em; text-transform:uppercase; color:var(--faint); }
    .srcgrid { display:grid; grid-template-columns:1fr 1fr; gap:8px; }
    .srcgrid .chip, .toggles .chip { width:100%; border-radius:12px; min-height:44px; }
    .toggles { display:grid; gap:8px; }
    .seg { display:grid; grid-template-columns:repeat(3, 1fr); gap:4px; padding:4px; background:var(--surface-2); border-radius:12px; }
    .seg button { border:0; background:transparent; padding:9px 4px; border-radius:9px; font-size:13.5px; cursor:pointer; color:var(--muted); font-weight:600; }
    .seg button[aria-pressed="true"] { background:var(--surface); color:var(--text); box-shadow:var(--shadow); }
    .sheet .reset { width:100%; margin-top:20px; border:1px solid var(--line); background:transparent; border-radius:12px; padding:11px; cursor:pointer; font-size:14px; }
    .sheet-meta { margin:14px 0 0; text-align:center; font-size:12.5px; color:var(--muted); }

    /* Görgetéskor a fejléc és a szűrősáv elbújik, felfelé görgetésre visszajön */
    body.hide-bars .top { transform:translateY(-100%); }
    /* A szűrősávot nem eltolással rejtjük, mert akkor a benne lévő alsó sáv is vele mozogna */
    body.hide-bars .side { top:calc(-1 * var(--sh, 200px)); }
  }
  @media (max-width:600px) {
    .brand span { display:none; }
    /* Telefonos kártya: felül teljes szélességű forrás-sor, alatta a cím és mellette a kép */
    .card { grid-template-columns:minmax(0, 1fr) 96px; grid-template-areas:"info info" "title thumb" "desc thumb";
            column-gap:12px; row-gap:6px; align-items:start; padding:12px 13px 14px 15px; border-radius:14px; margin-bottom:10px; }
    .card > div { display:contents; }
    .card .info { grid-area:info; margin:0; }
    .card h3 { grid-area:title; font-size:16px; line-height:1.32; }
    .card p { grid-area:desc; display:none; }
    .thumb { grid-area:thumb; width:96px; border-radius:10px; }
    .card.noimg { grid-template-columns:minmax(0, 1fr); grid-template-areas:"info" "title" "desc"; }
    /* Vezető hír: kép felül, alatta szöveg */
    .card.hero { grid-template-columns:minmax(0, 1fr); grid-template-areas:"thumb" "info" "title" "desc"; row-gap:8px; padding:0 0 16px; }
    .card.hero .thumb { width:100%; aspect-ratio:2/1; border-radius:0; }
    .card.hero .info, .card.hero h3, .card.hero p { margin-left:16px; margin-right:16px; }
    .card.hero h3 { font-size:19px; }
    .card.hero p { display:-webkit-box; -webkit-line-clamp:2; font-size:14px; margin-top:0; }
    body.compact .card { grid-template-areas:"info" "title"; grid-template-columns:minmax(0, 1fr); row-gap:3px; }
    .search input { font-size:16px; }   /* 16px: a telefon nem nagyít rá */
  }
  @media (prefers-reduced-motion:reduce) { * { transition:none !important; animation:none !important; } }
</style></head><body>
EOF
}

# Kis vonalas ikonok (SVG)
icon() {
  local p
  case $1 in
    mind)       p='<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>' ;;
    magyar)     p='<path d="M3 10.5 12 3l9 7.5"/><path d="M5 9v11h14V9"/><path d="M10 20v-6h4v6"/>' ;;
    szeged)     p='<path d="M12 21s-7-6.2-7-11.5a7 7 0 0 1 14 0C19 14.8 12 21 12 21z"/><circle cx="12" cy="9.5" r="2.5"/>' ;;
    nemzetkozi) p='<circle cx="12" cy="12" r="9"/><path d="M3 12h18"/><path d="M12 3a14 14 0 0 1 0 18a14 14 0 0 1 0-18z"/>' ;;
    csoport)    p='<path d="M4 6h16M4 12h16M4 18h10"/>' ;;
    uj)         p='<path d="M12 3v4M12 17v4M3 12h4M17 12h4M5.6 5.6l2.8 2.8M15.6 15.6l2.8 2.8M5.6 18.4l2.8-2.8M15.6 8.4l2.8-2.8"/>' ;;
    kompakt)    p='<path d="M4 6h16M4 10h16M4 14h16M4 18h16"/>' ;;
    kereses)    p='<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>' ;;
    frissit)    p='<path d="M20 11a8 8 0 1 0-2.3 5.7"/><path d="M20 4v7h-7"/>' ;;
    tema)       p='<circle cx="12" cy="12" r="8"/><path d="M12 4a8 8 0 0 0 0 16z" fill="currentColor"/>' ;;
    fel)        p='<path d="M12 19V5M5 12l7-7 7 7"/>' ;;
    szuro)      p='<path d="M4 6h16M7 12h10M10 18h4"/>' ;;
    ures)       p='<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5M8.5 11h5"/>' ;;
  esac
  printf '<svg width="%s" height="%s" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">%s</svg>' \
    "${2:-18}" "${2:-18}" "$p"
}

# Forrás → rövid jelvényfelirat (pl. Telex → T, 24.hu → 24, The Guardian → G)
src_badge() {
  local s=${1%.hu}
  if (( ${#s} <= 3 )); then printf '%s' "${s^^}"
  else s=${s##* }; printf '%s' "${s:0:1}"; fi
}
SRC_PALETTE=("#2563eb" "#dc2626" "#3f4a5c" "#b45309" "#0891b2" "#be123c" "#7c3aed" "#0f766e" "#4338ca" "#9d174d" "#15803d" "#c2410c")

html_script() {
  cat <<'EOF'
<script>
(() => {
  const $ = s => document.querySelector(s), $$ = s => [...document.querySelectorAll(s)];
  const store = {
    get(k, d) { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v); } catch (e) { return d; } },
    set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) {} }
  };
  const cards = $$('.card'), days = $$('.day'), buttons = $$('[data-f]');
  const q = $('#q'), empty = $('#empty');
  const state = Object.assign({ grp: 'all', cat: 'all', src: 'all', onlyNew: false, compact: false },
                              store.get('hirek-szuro', {}), { text: '' });

  const norm = s => s.toLowerCase().normalize('NFD').replace(/\p{Diacritic}/gu, '');
  cards.forEach(c => { c._text = norm(c.textContent); });

  // --- ÚJ és olvasott jelölés (a böngésző tárolja, eszközönként külön) ---
  const seenRaw = store.get('hirek-latott', null);
  const seen = seenRaw ? new Set(seenRaw) : null;
  const read = new Set(store.get('hirek-olvasott', []));
  let newCount = 0;
  for (const c of cards) {
    const link = c.dataset.link, isNew = seen ? !seen.has(link) : true;
    c.dataset.new = isNew ? '1' : '0';
    if (isNew) { newCount++; c.querySelector('.info').insertAdjacentHTML('beforeend', '<span class="new">ÚJ</span>'); }
    if (read.has(link)) c.classList.add('read');
  }
  store.set('hirek-latott', [...new Set([...cards.map(c => c.dataset.link), ...(seenRaw || [])])].slice(0, 3000));
  function markRead(card) {
    if (!card || card.classList.contains('read')) return;
    card.classList.add('read'); read.add(card.dataset.link);
    store.set('hirek-olvasott', [...read].slice(-3000));
  }
  document.addEventListener('click', e => { const a = e.target.closest('.card h3 a'); if (a) markRead(a.closest('.card')); });
  document.addEventListener('auxclick', e => { const a = e.target.closest('.card h3 a'); if (a) markRead(a.closest('.card')); });

  // --- Dátumok a néző saját idejéhez igazítva ---
  const pad = n => String(n).padStart(2, '0');
  const ymd = d => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  const now = new Date(), today = ymd(now), yest = ymd(new Date(now - 864e5));
  const hm = d => `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  const ago = mins => mins < 1 ? 'most' : mins < 60 ? `${mins} perce` : `${Math.floor(mins / 60)} órája`;
  const wd = now.toLocaleDateString('hu-HU', { weekday: 'long' });
  $('#today') && ($('#today').textContent = wd[0].toUpperCase() + wd.slice(1) + ', ' + now.toLocaleDateString('hu-HU', { month: 'long', day: 'numeric' }));
  days.forEach(h => {
    const d = h.dataset.day; if (!d) return;
    h.firstChild.textContent = d === today ? 'Ma' : d === yest ? 'Tegnap'
      : new Date(d + 'T12:00').toLocaleDateString('hu-HU', { month: 'long', day: 'numeric', weekday: 'long' });
  });
  $$('.t[data-ts]:not([data-ts="0"])').forEach(t => {
    const d = new Date(+t.dataset.ts * 1000), mins = Math.round((now - d) / 60000);
    t.textContent = ymd(d) === today ? (mins < 60 ? ago(mins) : hm(d))
      : d.toLocaleDateString('hu-HU', { month: 'short', day: 'numeric' }) + ' ' + hm(d);
    t.title = d.toLocaleString('hu-HU');
  });
  const meta = $('#meta');
  if (meta) {
    const built = new Date(+meta.dataset.ts * 1000), age = Math.round((now - built) / 60000);
    const line = `Frissítve ${ago(age)} · ${cards.length} hír` + (seen ? ` · <b>${newCount} új</b>` : '');
    meta.innerHTML = line;
    $('#sheetMeta') && ($('#sheetMeta').innerHTML = line);
    // Ha a hírek régiek (a GitHub időnként kihagyja az ütemezett frissítést), szólunk
    if (age > 90) {
      const st = $('#stale');
      const when = ymd(built) === today ? `ma ${hm(built)}-kor` : built.toLocaleString('hu-HU', { month:'short', day:'numeric', hour:'2-digit', minute:'2-digit' });
      st.innerHTML = `<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>`
        + `<span>A hírek utoljára <b>${when}</b> frissültek (${ago(age)}). A következő frissítés hamarosan érkezik.</span><button type="button" id="staleReload">Újratöltés</button>`;
      st.hidden = false;
      $('#staleReload').addEventListener('click', () => location.reload());
    }
  }

  // --- Szűrés ---
  function matches(c, st, skip) {
    return (skip === 'grp' || st.grp === 'all' || c.dataset.grp === st.grp)
        && (skip === 'cat' || st.cat === 'all' || c.dataset.cat === st.cat)
        && (skip === 'src' || st.src === 'all' || c.dataset.src === st.src)
        && (skip === 'new' || !st.onlyNew || c.dataset.new === '1')
        && (!st.text || c._text.includes(st.text));
  }
  let st = state;
  const count = (dim, val) => cards.filter(c => matches(c, st, dim) && (val === 'all' || c.dataset[dim] === val)).length;

  function apply() {
    st = { ...state, text: norm(state.text.trim()) };
    document.body.classList.toggle('compact', state.compact);
    let shown = 0, hero = null;
    cards.forEach(c => c.classList.remove('hero', 'kb'));
    for (const c of cards) {
      const ok = matches(c, st); c.hidden = !ok;
      if (ok) { shown++; if (!hero && !state.compact && !st.text && c.querySelector('.thumb')) hero = c; }
    }
    if (hero) hero.classList.add('hero');
    for (const d of days) {          // üres nap-fejlécek elrejtése
      let n = d.nextElementSibling, any = false;
      while (n && !n.classList.contains('day')) { if (!n.hidden) { any = true; break; } n = n.nextElementSibling; }
      d.hidden = !any;
    }
    empty.hidden = shown > 0;
    for (const b of buttons) {        // gombállapotok és darabszámok
      const [k, v] = b.dataset.f.split(':');
      if (k === 'reset') continue;
      const pressed = k === 'new' ? state.onlyNew : k === 'view' ? state.compact : state[k] === v;
      b.setAttribute('aria-pressed', String(pressed));
      if (k === 'new' || k === 'view') continue;
      const n = count(k, v);
      const el = b.querySelector('.n'); if (el) el.textContent = n;
      b.hidden = n === 0 && v !== 'all' && !pressed;
    }
    kbIndex = -1;
    const flag = $('#sheetBtn .flag'); if (flag) flag.hidden = !(state.src !== 'all' || state.onlyNew);
    store.set('hirek-szuro', { grp: state.grp, cat: state.cat, src: state.src, onlyNew: state.onlyNew, compact: state.compact });
  }

  document.addEventListener('click', e => {
    const b = e.target.closest('[data-f]'); if (!b) return;
    const [k, v] = b.dataset.f.split(':');
    if (k === 'new') state.onlyNew = !state.onlyNew;
    else if (k === 'view') state.compact = !state.compact;
    else if (k === 'reset') { Object.assign(state, { grp: 'all', cat: 'all', src: 'all', onlyNew: false, text: '' }); q.value = ''; }
    else state[k] = v;
    if (k === 'grp') {
      st = { ...state, text: norm(state.text.trim()) };
      if (state.src !== 'all' && count('src', state.src) === 0) state.src = 'all';
      if (state.cat !== 'all' && count('cat', state.cat) === 0) state.cat = 'all';
    }
    apply();
    if (k !== 'view' && !document.body.classList.contains('sheet-open')) window.scrollTo({ top: 0, behavior: 'smooth' });
    else if (k !== 'view') window.scrollTo({ top: 0 });
  });
  q.addEventListener('input', () => { state.text = q.value; apply(); });
  $('#home')?.addEventListener('click', e => { e.preventDefault(); window.scrollTo({ top: 0, behavior: 'smooth' }); });

  // --- Téma: automatikus → világos → sötét ---
  const themes = ['auto', 'light', 'dark'], themeNames = { auto: 'Automatikus téma', light: 'Világos téma', dark: 'Sötét téma' };
  const themeBtn = $('#theme');
  const setTheme = t => {
    if (t === 'auto') { delete document.documentElement.dataset.theme; try { localStorage.removeItem('hirek-tema'); } catch (e) {} }
    else { document.documentElement.dataset.theme = t; try { localStorage.setItem('hirek-tema', t); } catch (e) {} }
    themeBtn.title = themeNames[t]; themeBtn.setAttribute('aria-label', themeNames[t]);
    $$('[data-theme-set]').forEach(b => b.setAttribute('aria-pressed', String(b.dataset.themeSet === t)));
  };
  $$('[data-theme-set]').forEach(b => b.addEventListener('click', () => setTheme(b.dataset.themeSet)));
  setTheme(document.documentElement.dataset.theme || 'auto');
  themeBtn.addEventListener('click', () => {
    const cur = document.documentElement.dataset.theme || 'auto';
    setTheme(themes[(themes.indexOf(cur) + 1) % themes.length]);
  });

  // --- Szűrőpanel (telefonon) ---
  const sheet = $('#sheet'), sheetBg = $('#sheetBg');
  function openSheet() {
    sheet.hidden = false; sheetBg.hidden = false;
    requestAnimationFrame(() => requestAnimationFrame(() => document.body.classList.add('sheet-open')));
  }
  function closeSheet() {
    document.body.classList.remove('sheet-open');
    setTimeout(() => { if (!document.body.classList.contains('sheet-open')) { sheet.hidden = true; sheetBg.hidden = true; } }, 260);
  }
  $('#sheetBtn')?.addEventListener('click', openSheet);
  $('#sheetClose')?.addEventListener('click', closeSheet);
  sheetBg?.addEventListener('click', closeSheet);

  // --- Frissítés, vissza a tetejére, elbújó fejléc ---
  const side = $('.side');
  const measure = () => document.documentElement.style.setProperty('--sh', side.offsetHeight + 'px');
  measure(); addEventListener('resize', measure);
  $('#refresh').addEventListener('click', e => { e.currentTarget.classList.add('spin'); location.reload(); });
  const fab = $('#totop');
  fab.addEventListener('click', () => window.scrollTo({ top: 0, behavior: 'smooth' }));
  let lastY = scrollY, ticking = false;
  addEventListener('scroll', () => {
    if (ticking) return; ticking = true;
    requestAnimationFrame(() => {
      const y = scrollY;
      fab.hidden = y < 900;
      if (Math.abs(y - lastY) > 8) {
        document.body.classList.toggle('hide-bars', y > lastY && y > 160 && document.activeElement !== q);
        lastY = y;
      }
      ticking = false;
    });
  }, { passive: true });

  // --- Billentyűk: / keresés, j/k lépés, o vagy Enter megnyitás, Esc törlés ---
  let kbIndex = -1;
  const visible = () => cards.filter(c => !c.hidden);
  function step(d) {
    const v = visible(); if (!v.length) return;
    v[kbIndex]?.classList.remove('kb');
    kbIndex = Math.max(0, Math.min(v.length - 1, kbIndex + d));
    v[kbIndex].classList.add('kb'); v[kbIndex].scrollIntoView({ block: 'center', behavior: 'smooth' });
  }
  document.addEventListener('keydown', e => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (document.body.classList.contains('sheet-open')) { if (e.key === 'Escape') closeSheet(); return; }
    if (document.activeElement === q) {
      if (e.key === 'Escape') { q.value = ''; state.text = ''; q.blur(); apply(); }
      return;
    }
    if (e.key === '/') { e.preventDefault(); q.focus(); }
    else if (e.key === 'j') step(1);
    else if (e.key === 'k') step(-1);
    else if ((e.key === 'o' || e.key === 'Enter') && kbIndex >= 0) {
      const c = visible()[kbIndex]; if (c) { markRead(c); window.open(c.dataset.link, '_blank', 'noopener'); }
    }
    else if (e.key === 'Escape') { state.text = ''; q.value = ''; apply(); }
  });

  if ('serviceWorker' in navigator && location.protocol.startsWith('http')) {
    navigator.serviceWorker.register('sw.js').catch(() => {});
  }
  apply();
})();
</script>
EOF
}

show_html() {
  local epoch src grp cat title link desc img day lastday="" total c cid n sid g i
  local -A SRC_COLOR=()
  total=$(wc -l < "$TMP/all.tsv")
  for i in "${!NAMES[@]}"; do SRC_COLOR[${NAMES[$i]}]=${SRC_PALETTE[i % ${#SRC_PALETTE[@]}]}; done

  {
    html_head

    # Fejléc: logó, dátum, keresés, téma, frissítés
    printf '<header class="top"><div class="bar wrap">\n'
    printf '<a class="brand" href="#" id="home"><img src="icon.svg" alt=""><span>Hírek</span></a>\n'
    # A pontos szöveget (hány perce, hány új) a böngészőben a JavaScript írja ki
    printf '<div class="when"><b id="today"></b><span class="meta" id="meta" data-ts="%s">Frissítve: %s · %d hír</span></div>\n' \
      "$(date +%s)" "$(date '+%Y. %m. %d. %H:%M')" "$total"
    printf '<label class="search">%s<input id="q" type="search" placeholder="Keresés" autocomplete="off" aria-label="Keresés"><kbd>/</kbd></label>\n' "$(icon kereses 16)"
    printf '<button class="icon-btn" id="theme" title="Téma">%s</button>\n' "$(icon tema 17)"
    printf '<button class="icon-btn" id="refresh" title="Frissítés" aria-label="Frissítés">%s</button>\n' "$(icon frissit 17)"
    printf '</div></header>\n'

    printf '<div class="layout wrap">\n<aside class="side" aria-label="Szűrők">\n'

    # Csoportok (nagy képernyőn oldalmenü, telefonon alsó sáv)
    if (( ${#GRPS[@]} > 1 )); then
      printf '<h4>Csoportok</h4><nav class="tabs" aria-label="Csoportok">\n'
      printf '<button class="tab" data-f="grp:all">%s<span>Mind</span><span class="n">%d</span></button>\n' "$(icon mind)" "$total"
      for g in "${GRPS[@]}"; do
        n=$(awk -F'\t' -v g="$g" '$3 == g' "$TMP/all.tsv" | wc -l)
        case $(ascii_id "$g") in magyar) i=magyar ;; szeged) i=szeged ;; nemzetkozi) i=nemzetkozi ;; *) i=csoport ;; esac
        printf '<button class="tab" data-f="grp:%s">%s<span>%s</span><span class="n">%d</span></button>\n' \
          "$(grp_id "$g")" "$(icon "$i")" "$(esc "$g")" "$n"
      done
      printf '<button class="tab m-only" id="sheetBtn" type="button" aria-haspopup="dialog">%s<span>Szűrők</span><i class="flag" hidden></i></button>\n' "$(icon szuro)"
      printf '</nav>\n'
    fi

    # Rovatok (a darabszámokat a JavaScript frissíti a többi szűrő szerint)
    printf '<div class="side-sec cats"><h4>Rovatok</h4><nav class="filters" aria-label="Rovatok">\n'
    printf '<button class="chip" data-f="cat:all"><span class="dot"></span><span>Minden rovat</span><span class="n">%d</span></button>\n' "$total"
    for c in "${CATEGORIES[@]}"; do
      n=$(awk -F'\t' -v c="$c" '$4 == c' "$TMP/all.tsv" | wc -l)
      (( n )) || continue
      cid=$(cat_id "$c")
      printf '<button class="chip c-%s" data-f="cat:%s"><span class="dot"></span><span>%s</span><span class="n">%d</span></button>\n' \
        "$cid" "$cid" "$(esc "$c")" "$n"
    done
    printf '</nav></div>\n'

    # Források
    printf '<div class="side-sec srcs"><h4>Források</h4><nav class="filters" aria-label="Források">\n'
    printf '<button class="chip" data-f="src:all"><span class="badge" style="--src:var(--faint)">%s</span><span>Minden forrás</span></button>\n' "∗"
    for src in "${NAMES[@]}"; do
      n=$(awk -F'\t' -v s="$src" '$2 == s' "$TMP/all.tsv" | wc -l)
      printf '<button class="chip" data-f="src:%s"><span class="badge" style="--src:%s">%s</span><span>%s</span><span class="n">%d</span></button>\n' \
        "$(src_id "$src")" "${SRC_COLOR[$src]}" "$(esc "$(src_badge "$src")")" "$(esc "$src")" "$n"
    done
    printf '</nav></div>\n'

    # Nézet-beállítások (csak nagy képernyőn; telefonon a sorok végén vannak)
    printf '<div class="side-sec opts d-only"><h4>Nézet</h4><nav class="filters">\n'
    printf '<button class="chip" data-f="new:1">%s<span>Csak az új hírek</span></button>\n' "$(icon uj 16)"
    printf '<button class="chip" data-f="view:compact">%s<span>Kompakt lista</span></button>\n' "$(icon kompakt 16)"
    printf '</nav></div>\n'
    printf '<p class="keys"><kbd>/</kbd> keresés &nbsp; <kbd>j</kbd> <kbd>k</kbd> lépés<br><kbd>o</kbd> megnyitás &nbsp; <kbd>Esc</kbd> törlés</p>\n'
    printf '</aside>\n<main id="feed">\n<div class="stale" id="stale" hidden></div>\n'

    if (( ${#FAILED[@]} )); then
      printf '<p class="err">Nem sikerült letölteni: %s</p>\n' "$(esc "${FAILED[*]}")"
    fi

    while IFS=$'\t' read -r epoch src grp cat title link desc img; do
      if (( epoch > 0 )); then day=$(date -d "@$epoch" +%F); else day="?"; fi
      if [[ $day != "$lastday" ]]; then
        if [[ $day == "?" ]]; then printf '<h2 class="day">Dátum nélkül</h2>\n'
        else printf '<h2 class="day" data-day="%s">%s</h2>\n' "$day" "$(day_label "$day")"; fi
        lastday=$day
      fi
      cid=$(cat_id "$cat"); sid=$(src_id "$src")
      printf '<article class="card c-%s%s" style="--src:%s" data-grp="%s" data-cat="%s" data-src="%s" data-new="0" data-link="%s"><div>' \
        "$cid" "$( [[ -z $img ]] && echo " noimg")" "${SRC_COLOR[$src]}" "$(grp_id "$grp")" "$cid" "$sid" "$(esc "$link")"
      printf '<div class="info"><span class="badge">%s</span><span class="src">%s</span><span class="sep">·</span><span class="cat">%s</span><span class="sep">·</span><span class="t" data-ts="%s">%s</span></div>' \
        "$(esc "$(src_badge "$src")")" "$(esc "$src")" "$(esc "$cat")" "$epoch" "$(fmt_time "$epoch")"
      printf '<h3><a href="%s" target="_blank" rel="noopener">%s</a></h3>' "$(esc "$link")" "$(esc "$title")"
      [[ -n $desc ]] && printf '<p>%s</p>' "$(esc "$desc")"
      printf '</div>'
      [[ -n $img ]] && printf '<img class="thumb" src="%s" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onload="this.classList.add(%s)" onerror="%s">' \
        "$(esc "$img")" "'ok'" "this.closest('.card').classList.add('noimg');this.remove();"
      printf '</article>\n'
    done < "$TMP/all.tsv"

    printf '<div class="empty" id="empty" hidden>%s<p>Nincs a szűrésnek megfelelő hír.</p><button data-f="reset:1">Szűrők törlése</button></div>\n' "$(icon ures 40)"
    printf '</main>\n</div>\n'
    printf '<button class="fab" id="totop" hidden title="Vissza a tetejére" aria-label="Vissza a tetejére">%s</button>\n' "$(icon fel 20)"

    # Szűrőpanel telefonra: források, nézet, téma
    printf '<div class="sheet-bg" id="sheetBg" hidden></div>\n'
    printf '<section class="sheet" id="sheet" role="dialog" aria-modal="true" aria-label="Szűrők és nézet" hidden><div class="grab"></div>\n'
    printf '<div class="sheet-head"><h3>Szűrők és nézet</h3><button type="button" id="sheetClose">Kész</button></div>\n'
    printf '<h4>Források</h4><div class="srcgrid">\n'
    printf '<button class="chip" data-f="src:all"><span class="badge" style="--src:var(--faint)">∗</span><span>Mind</span></button>\n'
    for src in "${NAMES[@]}"; do
      n=$(awk -F'\t' -v s="$src" '$2 == s' "$TMP/all.tsv" | wc -l)
      printf '<button class="chip" data-f="src:%s"><span class="badge" style="--src:%s">%s</span><span>%s</span><span class="n">%d</span></button>\n' \
        "$(src_id "$src")" "${SRC_COLOR[$src]}" "$(esc "$(src_badge "$src")")" "$(esc "$src")" "$n"
    done
    printf '</div>\n<h4>Nézet</h4><div class="toggles">\n'
    printf '<button class="chip" data-f="new:1">%s<span>Csak az új hírek</span></button>\n' "$(icon uj 16)"
    printf '<button class="chip" data-f="view:compact">%s<span>Kompakt lista (kép nélkül)</span></button>\n' "$(icon kompakt 16)"
    printf '</div>\n<h4>Téma</h4><div class="seg"><button type="button" data-theme-set="auto">Automatikus</button><button type="button" data-theme-set="light">Világos</button><button type="button" data-theme-set="dark">Sötét</button></div>\n'
    printf '<button class="reset" type="button" data-f="reset:1">Minden szűrő törlése</button>\n'
    printf '<p class="sheet-meta" id="sheetMeta"></p></section>\n'
    html_script
    printf '</body></html>\n'
  } > "$OUT_HTML"

  echo "Kész: $OUT_HTML ($total hír)"
  (( OPEN )) && [[ ${HIREK_NO_OPEN:-0} != 1 ]] && open_in_browser "$OUT_HTML"
  return 0
}

if [[ $MODE == term ]]; then show_terminal; else show_html; fi
