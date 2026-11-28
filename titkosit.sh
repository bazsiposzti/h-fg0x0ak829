#!/usr/bin/env bash
# titkosit.sh – egy HTML-oldal jelszavas titkosítása (a nyilvános GitHub Pages-hez)
#
# Használat:  HIREK_JELSZO=… ./titkosit.sh BEMENET.html KIMENET.html
#
# A kimenet egy jelszókérő oldal, benne az eredeti oldal AES-256-tal titkosítva.
# A böngésző a beírt jelszóból PBKDF2-vel (SHA-256, 600 000 kör) állítja elő a kulcsot,
# és a WebCrypto API-val fejti vissza az oldalt. Jelszó nélkül a tartalom nem olvasható ki.
# Az „Emlékezz rám” a kulcsot (nem a jelszót) tárolja a böngészőben, így maga a jelszó
# sehol nem marad meg.
set -euo pipefail

IN=${1:?Használat: HIREK_JELSZO=… $0 BEMENET.html KIMENET.html}
OUT=${2:?Hiányzik a kimeneti fájl}
[[ -n ${HIREK_JELSZO:-} ]] || { echo "Nincs megadva jelszó (HIREK_JELSZO)." >&2; exit 1; }
[[ -s $IN ]] || { echo "Üres vagy hiányzó bemenet: $IN" >&2; exit 1; }

ITER=600000
SALT="hirek.sh|v1"          # nem titok; a jelszócsere miatt minden kulcs más lesz

# Kulcs a jelszóból (a jelszó a környezeti változóból jön, nem kerül parancssorba)
KEY=$(python3 -c '
import hashlib, os, sys
print(hashlib.pbkdf2_hmac("sha256", os.environ["HIREK_JELSZO"].encode(), sys.argv[1].encode(), int(sys.argv[2]), 32).hex())
' "$SALT" "$ITER")
IV=$(openssl rand -hex 16)

# IV + titkosított tartalom, base64-ben (egy sorban)
DATA=$( { printf '%s' "$IV" | xxd -r -p; openssl enc -aes-256-cbc -K "$KEY" -iv "$IV" -in "$IN"; } | base64 -w 0)

cat > "$OUT" <<EOF
<!doctype html>
<html lang="hu"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="robots" content="noindex, nofollow, noarchive">
<meta name="referrer" content="no-referrer">
<title>Hírek</title>
<meta name="theme-color" content="#f4f2ee" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#121214" media="(prefers-color-scheme: dark)">
<link rel="manifest" href="manifest.webmanifest">
<link rel="icon" href="icon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="icon-192.png">
<style>
  :root { --bg:#f4f2ee; --surface:#fff; --text:#1b1b1d; --muted:#6c6b70; --line:#e6e3dc; --accent:#2f5fd0; --err:#c62828; }
  @media (prefers-color-scheme: dark) {
    :root { --bg:#121214; --surface:#1c1c1f; --text:#ededee; --muted:#9d9ca3; --line:#2d2d32; --accent:#7aa2ff; --err:#ff7b7b; }
  }
  * { box-sizing:border-box; }
  body { margin:0; min-height:100vh; display:grid; place-items:center; background:var(--bg); color:var(--text);
         font:16px/1.5 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; padding:16px; }
  .box { width:100%; max-width:340px; background:var(--surface); border:1px solid var(--line); border-radius:18px;
         padding:28px 24px 22px; text-align:center; box-shadow:0 4px 24px rgba(0,0,0,.06); visibility:hidden; }
  body.ready .box { visibility:visible; }
  .box img { width:64px; height:64px; border-radius:16px; }
  h1 { font-size:22px; margin:12px 0 18px; letter-spacing:-.02em; }
  input[type=password] { width:100%; font:inherit; padding:11px 14px; border-radius:12px; border:1px solid var(--line);
         background:var(--bg); color:var(--text); outline:none; }
  input[type=password]:focus { border-color:var(--accent); }
  label { display:flex; gap:8px; align-items:center; justify-content:center; color:var(--muted); font-size:14px; margin:12px 0 16px; }
  button { width:100%; font:inherit; font-weight:600; padding:11px; border:0; border-radius:12px; background:var(--accent);
           color:#fff; cursor:pointer; }
  button:disabled { opacity:.6; cursor:wait; }
  #msg { min-height:1.5em; margin:12px 0 0; font-size:14px; color:var(--err); }
</style></head><body>
<main class="box">
  <img src="icon-192.png" alt="">
  <h1>Hírek</h1>
  <form id="f">
    <input id="pw" type="password" autocomplete="current-password" placeholder="Jelszó" required>
    <label><input type="checkbox" id="rem" checked> Emlékezz rám ezen az eszközön</label>
    <button id="go">Megnyitás</button>
    <p id="msg" role="alert"></p>
  </form>
</main>
<script id="data" type="application/octet-stream">${DATA}</script>
<script>
(() => {
  const ITER = ${ITER}, SALT = new TextEncoder().encode('${SALT}'), STORE = 'hirek-kulcs';
  const raw = Uint8Array.from(atob(document.getElementById('data').textContent.trim()), c => c.charCodeAt(0));
  const iv = raw.slice(0, 16), ct = raw.slice(16);
  const hex = b => [...b].map(x => x.toString(16).padStart(2, '0')).join('');
  const unhex = h => Uint8Array.from(h.match(/../g).map(x => parseInt(x, 16)));

  async function keyFromPassword(pw) {
    const base = await crypto.subtle.importKey('raw', new TextEncoder().encode(pw), 'PBKDF2', false, ['deriveBits']);
    return new Uint8Array(await crypto.subtle.deriveBits({ name: 'PBKDF2', salt: SALT, iterations: ITER, hash: 'SHA-256' }, base, 256));
  }
  async function open(keyBytes) {
    const key = await crypto.subtle.importKey('raw', keyBytes, 'AES-CBC', false, ['decrypt']);
    const html = new TextDecoder().decode(await crypto.subtle.decrypt({ name: 'AES-CBC', iv }, key, ct));
    if (!html.toLowerCase().startsWith('<!doctype html>')) throw new Error('rossz kulcs');
    document.open(); document.write(html); document.close();
  }

  const msg = document.getElementById('msg'), pw = document.getElementById('pw'), go = document.getElementById('go');
  (async () => {
    if (location.hash === '#kilepes') { try { localStorage.removeItem(STORE); } catch (e) {} history.replaceState(null, '', location.pathname); }
    let saved = null;
    try { saved = localStorage.getItem(STORE); } catch (e) {}
    if (saved) {
      try { await open(unhex(saved)); return; }
      catch (e) { try { localStorage.removeItem(STORE); } catch (e2) {} }   // jelszócsere után új jelszó kell
    }
    document.body.classList.add('ready'); pw.focus();
  })();

  document.getElementById('f').addEventListener('submit', async e => {
    e.preventDefault();
    go.disabled = true; msg.textContent = '';
    try {
      const k = await keyFromPassword(pw.value);
      if (document.getElementById('rem').checked) { try { localStorage.setItem(STORE, hex(k)); } catch (e2) {} }
      await open(k);
    } catch (err) {
      try { localStorage.removeItem(STORE); } catch (e2) {}
      msg.textContent = 'Hibás jelszó.'; go.disabled = false; pw.select();
    }
  });
})();
</script>
</body></html>
EOF
echo "Titkosítva: $OUT ($(wc -c < "$OUT") bájt)"
