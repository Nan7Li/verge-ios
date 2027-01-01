#!/bin/bash
# Measures the core the way the phone uses it: a real tunnel, a large configuration, a proxy, many connections.
# Only for throwaway Macs in the cloud: it needs root and adds a route. bench.sh [network stack]
set -euo pipefail
[ "${CI:-}" = true ] || { echo "only in the cloud"; exit 1; }
cd "$(dirname "$0")/.."
export VERGE_TUN=${1:-gvisor} VERGE_TUN_NAME=utun123
dir=$(mktemp -d)
cp build/core/geoip.metadb build/core/geosite.dat "$dir/"
node -e '
const p=[...Array(300)].map((_,i)=>({name:"n"+i,type:"vless",server:"n"+i+".test",port:443,uuid:"b831381d-6324-4d53-ad4f-8cda48b30811",tls:true,network:"ws"}));
p.push({name:"real",type:"http",server:"127.0.0.1",port:19192});
console.log(JSON.stringify({"log-level":"info",proxies:p,"proxy-groups":[{name:"Main",type:"select",proxies:["real",...p.slice(0,300).map(x=>x.name)]}],
rules:[...[...Array(5000)].map((_,i)=>`DOMAIN-SUFFIX,a${i}.test,Main`),"GEOSITE,category-ads-all,REJECT","GEOSITE,geolocation-!cn,Main","GEOSITE,cn,DIRECT","GEOIP,private,DIRECT","GEOIP,CN,DIRECT","MATCH,Main"]}))' > "$dir/config.json"
head -c 200000000 /dev/zero > "$dir/big"
cat > "$dir/net.js" <<'J'
const http=require("http"),net=require("net"),fs=require("fs");
if(process.argv[2]=="web")http.createServer((q,r)=>q.method=="PUT"?q.on("data",()=>{}).on("end",()=>r.end()):q.url=="/big"?fs.createReadStream(process.argv[3]+"/big",{highWaterMark:1<<20}).pipe(r):r.write("x")).listen(19191,"127.0.0.1");
if(process.argv[2]=="proxy")http.createServer().on("connect",(q,a)=>{const b=net.connect(19191,"127.0.0.1",()=>{a.write("HTTP/1.1 200 OK\r\n\r\n");a.pipe(b).pipe(a)});a.on("error",()=>b.destroy());b.on("error",()=>a.destroy())}).listen(19192,"127.0.0.1");
if(process.argv[2]=="idle"){let n=0;for(let i=0;i<300;i++)net.connect(19191,"11.11.11."+(1+i%200)).on("connect",function(){this.write("GET / HTTP/1.1\r\nHost: x\r\n\r\n")}).on("data",()=>{if(++n==300)console.log("300 open")}).on("error",e=>console.log(e.message));setTimeout(()=>process.exit(),+process.argv[3]*1000)}
J
node "$dir/net.js" web "$dir" & web=$!
node "$dir/net.js" proxy & proxy=$!
mkfifo "$dir/in"
if [ "${CORE:-}" = concord ]; then
  name=concord
  node -e 'const f=process.argv[1],c=JSON.parse(require("fs").readFileSync(f));Object.assign(c,{"external-controller":"127.0.0.1:19190",secret:"test",dns:{enable:true,"enhanced-mode":"fake-ip",nameserver:["223.5.5.5"]},tun:{enable:true,device:"utun123",mtu:4064,"auto-route":false,"auto-detect-interface":false,"inet4-address":["172.19.0.1/30"]}});require("fs").writeFileSync(f,JSON.stringify(c))' "$dir/config.json"
  cp "$dir/config.json" "$dir/config.yaml"
  sudo build/concord run -d "$dir" -c "$dir/config.yaml" > "$dir/log" 2>&1 &
  exec 9> /dev/null
  echo "no profile for this core" | tee "$dir/idle.txt" "$dir/busy.txt" "$dir/second.txt" > /dev/null
else
  name=verge-core
  sudo -E GODEBUG=inittrace=1,memprofilerate=4096 build/core/verge-core "$dir" 19190 test < "$dir/in" > "$dir/log" 2>&1 &
  exec 9> "$dir/in"
fi
trap 'sudo pkill -x $name; kill $web $proxy 2>/dev/null; true' EXIT
for _ in $(seq 60); do curl -fs -H 'Authorization: Bearer test' http://127.0.0.1:19190/version >/dev/null && break; sleep .5; done
core=$(pgrep -x $name | tail -1)
[ -n "$core" ] || { cat "$dir/log"; exit 1; }
sudo route -qn add -net 11.11.11.0/24 -interface $VERGE_TUN_NAME
size() { echo "$1: $(sudo footprint -p $core | grep -oE "Footprint: [0-9.]+ [KMG]B" | head -1)"; }
peak() { echo "peak, $1: $(sudo footprint -p $core | grep -oE "phys_footprint_peak: .*")"; }
heap() { echo "heap $dir/$1" >&9; sleep 1.5; echo "$1: $(cat "$dir/$1.txt")"; }
top() { echo "--- $2"; go tool pprof -top -nodecount="$3" "${@:4}" "$dir/$1" 2>/dev/null | tail -n +5; }
seconds() { ps -o time= -p $core | awk -F: '{print $1*60+$2}'; }
echo "=== $VERGE_TUN"
sleep 2; size start; peak start; heap idle; size "idle"
node "$dir/net.js" idle 6 & idle=$!
sleep 3; size "300 connections"; heap busy; wait $idle; sleep 1; size "after them"; sleep 11; size "11 s later"
before=$(seconds); start=$(node -p 'Date.now()')
echo "cpu $dir/cpu" >&9
pids=(); for i in 1 2 3 4 5 6 7 8; do curl -fsS -m 60 -o /dev/null http://11.11.11.$i:19191/big & pids+=($!); done
sleep 1; size "8 downloads"
for pid in "${pids[@]}"; do wait "$pid" || { tail -20 "$dir/log"; exit 1; }; done
echo "cpu off" >&9
echo "1.6 GB in $(node -p "((Date.now()-$start)/1000).toFixed(1)") s, $(node -p "($(seconds)-$before).toFixed(1)") s of CPU"
size "after the downloads"; peak downloads
before=$(seconds); start=$(node -p 'Date.now()')
pids=(); for i in 1 2 3 4; do curl -fsS -m 60 -o /dev/null -T "$dir/big" http://11.11.11.$i:19191/up & pids+=($!); done
sleep .7; size "4 uploads"
for pid in "${pids[@]}"; do wait "$pid" || { tail -20 "$dir/log"; exit 1; }; done
echo "0.8 GB up in $(node -p "((Date.now()-$start)/1000).toFixed(1)") s, $(node -p "($(seconds)-$before).toFixed(1)") s of CPU"
size "after the uploads"; peak uploads
if [ $name = concord ]; then
  node -e 'console.log(JSON.stringify({payload:require("fs").readFileSync(process.argv[1],"utf8")}))' "$dir/config.json" > "$dir/put"
  curl -fsS -X PUT -H 'Authorization: Bearer test' -H 'Content-Type: application/json' --data-binary @"$dir/put" 'http://127.0.0.1:19190/configs?force=true'
else
  curl -fsS -X PUT -H 'Authorization: Bearer test' --data-binary @"$dir/config.json" http://127.0.0.1:19190/verge/config
fi
size "second configuration"; peak "second configuration"; heap second
most=$(sudo footprint -p $core | sed -nE "s/.*phys_footprint_peak: ([0-9]+) MB.*/\1/p")
[ "$most" -le 40 ] || { echo "error: $most MB at most, which leaves too little of the 50 MB"; bad=1; }
top idle "what stays" 28 -sample_index=inuse_space
top idle "what stays, by caller" 45 -sample_index=inuse_space -cum
top cpu "CPU" 30
echo "--- package start"; grep "^init " "$dir/log" | sort -t, -k3 -rn | awk '{for(i=1;i<=NF;i++) if($i=="bytes,") print $(i-1), $2}' | sort -rn | head -14
echo "--- regions"; sudo footprint -p $core | sed -n 1,30pname=verge-core
sudo -E GODEBUG=inittrace=1,memprofilerate=4096 build/core/verge-core "$dir" 19190 test < "$dir/in" > "$dir/log" 2>&1 &
exec 9> "$dir/in"
trap 'sudo pkill -x $name; kill $web $proxy 2>/dev/null; true' EXIT
for _ in $(seq 60); do curl -fs -H 'Authorization: Bearer test' http://127.0.0.1:19190/version >/dev/null && break; sleep .5; done
core=$(pgrep -x $name | tail -1)
[ -n "$core" ] || { cat "$dir/log"; exit 1; }
sudo route -qn add -net 11.11.11.0/24 -interface $VERGE_TUN_NAME
size() { echo "$1: $(sudo footprint -p $core | grep -oE "Footprint: [0-9.]+ [KMG]B" | head -1)"; }
peak() { echo "peak, $1: $(sudo footprint -p $core | grep -oE "phys_footprint_peak: .*")"; }
heap() { echo "heap $dir/$1" >&9; sleep 1.5; echo "$1: $(cat "$dir/$1.txt")"; }
top() { echo "--- $2"; go tool pprof -top -nodecount="$3" "${@:4}" "$dir/$1" 2>/dev/null | tail -n +5; }
seconds() { ps -o time= -p $core | awk -F: '{print $1*60+$2}'; }
echo "=== $VERGE_TUN"
sleep 2; size start; peak start; heap idle; size "idle"
node "$dir/net.js" idle 6 & idle=$!
sleep 3; size "300 connections"; heap busy; wait $idle; sleep 1; size "after them"; sleep 11; size "11 s later"
before=$(seconds); start=$(node -p 'Date.now()')
echo "cpu $dir/cpu" >&9
pids=(); for i in 1 2 3 4 5 6 7 8; do curl -fsS -m 60 -o /dev/null http://11.11.11.$i:19191/big & pids+=($!); done
sleep 1; size "8 downloads"
for pid in "${pids[@]}"; do wait "$pid" || { tail -20 "$dir/log"; exit 1; }; done
echo "cpu off" >&9
echo "1.6 GB in $(node -p "((Date.now()-$start)/1000).toFixed(1)") s, $(node -p "($(seconds)-$before).toFixed(1)") s of CPU"
size "after the downloads"; peak downloads
before=$(seconds); start=$(node -p 'Date.now()')
pids=(); for i in 1 2 3 4; do curl -fsS -m 60 -o /dev/null -T "$dir/big" http://11.11.11.$i:19191/up & pids+=($!); done
sleep .7; size "4 uploads"
for pid in "${pids[@]}"; do wait "$pid" || { tail -20 "$dir/log"; exit 1; }; done
echo "0.8 GB up in $(node -p "((Date.now()-$start)/1000).toFixed(1)") s, $(node -p "($(seconds)-$before).toFixed(1)") s of CPU"
size "after the uploads"; peak uploads
if [ $name = concord ]; then
  node -e 'console.log(JSON.stringify({payload:require("fs").readFileSync(process.argv[1],"utf8")}))' "$dir/config.json" > "$dir/put"
  curl -fsS -X PUT -H 'Authorization: Bearer test' -H 'Content-Type: application/json' --data-binary @"$dir/put" 'http://127.0.0.1:19190/configs?force=true'
else
  curl -fsS -X PUT -H 'Authorization: Bearer test' --data-binary @"$dir/config.json" http://127.0.0.1:19190/verge/config
fi
size "second configuration"; peak "second configuration"; heap second
[ $name = verge-core ] || { tail -5 "$dir/log"; exit 0; }
top idle "what stays" 28 -sample_index=inuse_space
top idle "what stays, by caller" 45 -sample_index=inuse_space -cum
top cpu "CPU" 30
echo "--- package start"; grep "^init " "$dir/log" | sort -t, -k3 -rn | awk '{for(i=1;i<=NF;i++) if($i=="bytes,") print $(i-1), $2}' | sort -rn | head -14
echo "--- regions"; sudo footprint -p $core | sed -n 1,30p
exit ${bad:-0}
