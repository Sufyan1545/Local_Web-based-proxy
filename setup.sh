#!/data/data/com.termux/files/usr/bin/bash
# Local Web-based Proxy - installer (Android + Termux)
# Downloads the ORIGINAL Rammerhead, then puts this repo's files on top of the originals.
# Any file named  folder__file.ext  in this repo replaces  folder/file.ext  inside Rammerhead
# (public__index.html -> rammerhead/public/index.html, yt__server.js -> rammerhead/yt/server.js, ...).
# Safe to run again at any time: it is also the update step (see update.sh).
HERE="$(cd "$(dirname "$0")" && pwd)"
RH_COMMIT=""   # optional: put a Rammerhead commit hash here to pin the upstream version

echo ">> Stopping any running proxy"
pkill -f "node src/server.js" 2>/dev/null || true
pkill -f "node .*yt/server.js" 2>/dev/null || true

set -e
pkg update -y
pkg upgrade -y
pkg install -y git nodejs-lts python

cd "$HOME"
if [ ! -d rammerhead/.git ]; then
  rm -rf rammerhead
  git clone https://github.com/binary-person/rammerhead
fi
cd rammerhead
[ -n "$RH_COMMIT" ] && git checkout "$RH_COMMIT"
npm install
npm run build

echo ">> Replacing original files with this repo's files"
count=0
for f in "$HERE"/*__*; do
  [ -f "$f" ] || continue
  rel="$(basename "$f" | sed 's/__/\//g')"
  mkdir -p "$(dirname "$HOME/rammerhead/$rel")"
  cp -f "$f" "$HOME/rammerhead/$rel"
  echo "   replaced: $rel"
  count=$((count+1))
done
if [ "$count" = "0" ]; then
  echo "ERROR: no custom files found in $HERE (expected public__index.html, src__config.js, yt__server.js)."
  exit 1
fi

# Safety net: these two must stay false (true makes WhatsApp Web, games and YouTube load forever)
sed -i 's/disableHttp2: true/disableHttp2: false/; s/disableLocalStorageSync: true/disableLocalStorageSync: false/' src/config.js

echo ">> Installing the YouTube player tool (yt-dlp)"
pip install -U yt-dlp yt-dlp-ejs || echo "WARNING: yt-dlp install failed, the YouTube player will not work. Retry: pip install -U yt-dlp yt-dlp-ejs"

echo ">> Verifying"
ok=1
grep -q "Created by Sufyan" public/index.html      || { echo "FAIL: public/index.html is not the custom page"; ok=0; }
grep -q "password: null" src/config.js             || { echo "FAIL: password is not disabled"; ok=0; }
grep -q "restrictSessionToIP: false" src/config.js || { echo "FAIL: restrictSessionToIP is not false"; ok=0; }
grep -q "req.headers.host" src/config.js           || { echo "FAIL: getServerInfo is not dynamic"; ok=0; }
grep -q "disableHttp2: false" src/config.js        || { echo "FAIL: disableHttp2 must be false"; ok=0; }
grep -q "disableLocalStorageSync: false" src/config.js || { echo "FAIL: disableLocalStorageSync must be false"; ok=0; }
[ -f yt/server.js ]                                || { echo "FAIL: yt/server.js is missing (upload yt__server.js to GitHub)"; ok=0; }
if [ "$ok" = "0" ]; then
  echo "Some files were not applied. Make sure the GitHub repo has the latest files, then run: bash update.sh"
  exit 1
fi
command -v yt-dlp >/dev/null && echo "yt-dlp: $(yt-dlp --version)" || echo "WARNING: yt-dlp command not found"
echo "OK: custom files applied"

echo ">> Creating start/stop commands"
cat > "$HOME/show-ip.sh" << 'EOS'
#!/data/data/com.termux/files/usr/bin/bash
# Prints the address(es) to open from other devices on the same Wi-Fi, in red.
PORT=8080
FIB="${LP_FIB:-/proc/net/fib_trie}"
RED='\033[1;31m'; OFF='\033[0m'

collect() {
  # 1) Node's own view of the network interfaces
  node -e "
try{const o=require('os').networkInterfaces();for(const k in o)for(const a of o[k])if(a.family==='IPv4'||a.family===4)console.log(k+' '+a.address)}catch(e){}
" 2>/dev/null
  # 2) ip
  ip -o -4 addr show 2>/dev/null | awk '{split($4,a,"/"); print $2" "a[1]}'
  # 3) ifconfig (net-tools), new and old output formats
  ifconfig 2>/dev/null | awk '/^[^ \t]/ {n=$1; sub(":","",n)} /inet / {for(i=1;i<=NF;i++) if($i=="inet"){v=$(i+1); sub("addr:","",v); print n" "v}}'
  # 4) Android property
  for i in wlan0 wlan1 ap0 swlan0; do
    v="$(getprop dhcp.$i.ipaddress 2>/dev/null)"
    if [ -n "$v" ]; then echo "$i $v"; fi
  done
  # 5) the address the system would use to reach common gateways (no packet is sent)
  for t in 8.8.8.8 192.168.1.1 192.168.0.1 192.168.43.1 10.0.0.1 172.16.0.1; do
    node -e "
const s=require('dgram').createSocket('udp4');
s.on('error',()=>process.exit(0));
s.connect(80,'$t',()=>{try{console.log('? '+s.address().address)}catch(e){}s.close()});
" 2>/dev/null
  done
  # 6) the kernel's own list of local addresses
  if [ -r "$FIB" ]; then awk '/32 host/ {print "? " f} {f=$2}' "$FIB" 2>/dev/null; fi
}

is_private() { case "$1" in 192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0;; esac; return 1; }
label() { case "$1" in wlan*) echo "Wi-Fi";; ap*|swlan*|softap*) echo "hotspot";; rndis*|usb*) echo "USB tethering";; eth*) echo "Ethernet";; *) echo "";; esac; }

ALL="$(collect | awk 'NF==2' | sort -u)"
PREFERRED=""; OTHER=""
while read -r name ip; do
  is_private "$ip" || continue
  case "$name" in
    wlan*|ap*|swlan*|softap*|rndis*|usb*|eth*) PREFERRED="$PREFERRED$name $ip"$'\n';;
    *) OTHER="$OTHER$name $ip"$'\n';;
  esac
done <<< "$ALL"
LIST="$PREFERRED"
if [ -z "$LIST" ]; then LIST="$OTHER"; fi

echo
echo "=============================================================="
if [ -n "$LIST" ]; then
  echo "  Open this address from any device on the same Wi-Fi:"
  echo
  printf '%s' "$LIST" | awk '!seen[$2]++' | head -4 | while read -r name ip; do
    l="$(label "$name")"
    printf "      ${RED}http://%s:%s${OFF}" "$ip" "$PORT"
    if [ -n "$l" ]; then printf "   (%s)" "$l"; fi
    echo
  done
else
  echo "  Could not detect the phone's IP address automatically."
  echo "  Find it in the Wi-Fi settings, then open  http://PHONE_IP:$PORT"
fi
echo
echo "  If this phone is the Wi-Fi hotspot, use the address next to"
echo "  (hotspot). Run  ~/show-ip.sh  any time to see this again."
echo "=============================================================="
echo
EOS
cat > "$HOME/start-proxy.sh" << 'EOS'
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
cd "$HOME/rammerhead"
node yt/server.js &
YT=$!
"$HOME/show-ip.sh"
( sleep 6; "$HOME/show-ip.sh" ) &
SH=$!
trap 'kill $YT $SH 2>/dev/null' EXIT
npm start
EOS
cat > "$HOME/stop-proxy.sh" << 'EOS'
#!/data/data/com.termux/files/usr/bin/bash
pkill -f "node src/server.js" 2>/dev/null
pkill -f "node .*yt/server.js" 2>/dev/null
termux-wake-unlock 2>/dev/null
echo "Proxy stopped."
EOS
chmod +x "$HOME/start-proxy.sh" "$HOME/stop-proxy.sh" "$HOME/show-ip.sh"

# Home-screen buttons for the optional Termux:Widget app (harmless if it is not installed)
mkdir -p "$HOME/.shortcuts/tasks"
printf '#!/data/data/com.termux/files/usr/bin/bash\n"$HOME/start-proxy.sh"\n' > "$HOME/.shortcuts/tasks/Start-Proxy.sh"
printf '#!/data/data/com.termux/files/usr/bin/bash\n"$HOME/stop-proxy.sh"\n'  > "$HOME/.shortcuts/tasks/Stop-Proxy.sh"
chmod +x "$HOME/.shortcuts/tasks/"*.sh

echo
echo "Done."
echo "  Start :  ~/start-proxy.sh"
echo "  Stop  :  ~/stop-proxy.sh   (or Ctrl+C)"
echo "  IP    :  ~/show-ip.sh   (start-proxy.sh also prints the address to open)"
echo "Then open that address from any device on the same network."
