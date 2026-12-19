#!/bin/sh
# Probe the Fastly media hosts from this line and publish the addresses that
# actually complete a handshake. The GitHub runner reads media-ips.txt and
# prefers these addresses, because it cannot see the SNI blocking from here.
# Installed on the ImmortalWrt router; runs from cron twice an hour.
#
# v2 (2026-12-19): pbs/video are selected using real X media resources (not
# only the root path), old pins are kept unless a new edge is clearly better,
# and a successful media-ips push waits for Pages to publish the new pins and
# asks the omo AdGuard Home to refresh immediately.
TOKEN_FILE=/root/.gh_token
REPO=PlumCraneCwC/x-anycast-sub
FILE=media-ips.txt
LOG=/root/xcom-media-probe.log
STATE=/root/xcom-media-last.sha256
SELECTED=/root/xcom-media-selected.txt
AGH_CRED=/root/.agh_auth
AGH_REFRESH_URL=https://omo.plum.ccwu.cc/adg/control/filtering/refresh
PAGES_MEDIA=https://PlumCraneCwC.github.io/x-anycast-sub/xcom-media.txt
MEDIA_HOSTS="abs.twimg.com pbs.twimg.com video.twimg.com ton.twimg.com cdn.syndication.twimg.com prod-fastly-p.video.pscp.tv"
# Keep a static candidate list: these names are already rewritten by AdGuard
# Home, so resolving them here would return the current pin, not a real edge.
V6_CANDIDATES="2a04:4e42::159 2a04:4e42:400::159 2a04:4e42:c00::159 2a04:4e42:800::159 2a04:4e42:a00::159"
CANDIDATES="140.248.166.164 140.248.128.158 140.248.128.159 140.248.132.159 140.248.144.158 140.248.144.159 140.248.160.159 140.248.164.158 140.248.164.159 146.75.44.157 146.75.104.159 146.75.112.159 151.101.0.159 151.101.64.159 151.101.128.159 151.101.160.158 151.101.160.159 199.232.148.159 199.232.160.159"
TRIES=2
REAL_TRIES=3
MIN_OK=1
IMG_URL='https://pbs.twimg.com/media/HZz5VDPaMAAhR6E?format=jpg&name=large'
IMG_MIN_BYTES=100000
IMG_TOP=6
VIDEO_URL='https://video.twimg.com/ext_tw_video/1444247208514113546/pu/vid/1280x720/6rw0rzMWMSk39eoz.mp4?tag=12'
VIDEO_RANGE='0-1048575'
VIDEO_MIN_BYTES=262144
VIDEO_TOP=8
# Keep the old pin unless the new best is >25% faster (time metrics) or the
# old pin runs at less than 80% of the new best throughput (video).
HYST_TIME=1.25
HYST_SPEED=0.80
PAGE_WAIT_TRIES=30

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

median() {
  sort -n | awk '{a[NR]=$1} END{
    if (NR==0) exit 1;
    if (NR%2==1) printf "%.3f\n", a[(NR+1)/2];
    else printf "%.3f\n", (a[NR/2]+a[NR/2+1])/2;
  }'
}

if [ ! -f "$TOKEN_FILE" ]; then log "FATAL token file missing"; exit 1; fi
TOKEN=$(cat "$TOKEN_FILE")

if [ -f "$LOG" ]; then
  tail -n 400 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
fi

# Average seconds over the attempts that returned any HTTP status line.
root_metric() {
  rhost=$1
  rip=$2
  rfam=$3
  ok=0
  total=0
  i=1
  if [ "$rfam" = 6 ]; then raddr="[$rip]"; else raddr="$rip"; fi
  while [ "$i" -le "$TRIES" ]; do
    out=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 4 --resolve "$rhost:443:$raddr" "https://$rhost/" 2>/dev/null)
    set -- $out
    code=${1:-000}
    t=${2:-9}
    case "$code" in
      2*|3*|4*|5*) ok=$((ok+1)); total=$(awk -v a="$total" -v b="$t" 'BEGIN{printf "%.3f", a+b}');;
    esac
    i=$((i+1))
  done
  [ "$ok" -ge "$MIN_OK" ] && awk -v t="$total" -v n="$ok" 'BEGIN{printf "%.3f", t/n}'
}

# Real media probe. Returns:
#   video: median KB/s (higher is better)
#   image: "<median total seconds> <median TTFB seconds>" (lower is better)
probe_real() {
  phost=$1
  pip=$2
  pfam=$3
  pmode=$4
  ok=0
  : > /tmp/xcom-rp.a.$$
  : > /tmp/xcom-rp.b.$$
  if [ "$pfam" = 6 ]; then paddr="[$pip]"; else paddr="$pip"; fi
  i=1
  while [ "$i" -le "$REAL_TRIES" ]; do
    if [ "$pmode" = video ]; then
      out=$(curl -s -o /dev/null -w '%{http_code} %{time_total} %{time_starttransfer} %{size_download}' --max-time 8 -r "$VIDEO_RANGE" --resolve "$phost:443:$paddr" "$VIDEO_URL" 2>/dev/null)
    else
      out=$(curl -s -o /dev/null -w '%{http_code} %{time_total} %{time_starttransfer} %{size_download}' --max-time 8 --resolve "$phost:443:$paddr" "$IMG_URL" 2>/dev/null)
    fi
    set -- $out
    code=${1:-000}
    t=${2:-0}
    ttfb=${3:-0}
    size=${4:-0}
    case "$code" in
      200|206)
        if [ "$pmode" = video ]; then
          if [ "${size%.*}" -ge "$VIDEO_MIN_BYTES" ] 2>/dev/null; then
            awk -v s="$size" -v t="$t" 'BEGIN{if(t>0) printf "%.3f\n", s/t/1024}' >> /tmp/xcom-rp.a.$$
            ok=$((ok+1))
          fi
        else
          if [ "${size%.*}" -ge "$IMG_MIN_BYTES" ] 2>/dev/null; then
            printf '%s\n' "$t" >> /tmp/xcom-rp.a.$$
            printf '%s\n' "$ttfb" >> /tmp/xcom-rp.b.$$
            ok=$((ok+1))
          fi
        fi
        ;;
    esac
    i=$((i+1))
  done
  if [ "$ok" -ge 2 ]; then
    if [ "$pmode" = video ]; then
      median < /tmp/xcom-rp.a.$$
    else
      echo "$(median < /tmp/xcom-rp.a.$$) $(median < /tmp/xcom-rp.b.$$)"
    fi
  fi
  rm -f /tmp/xcom-rp.a.$$ /tmp/xcom-rp.b.$$
}

# Shortlist: top root-path candidates, plus the current pin when it passed the
# root probe so hysteresis can keep it even if it was not in the top list.
real_shortlist() {
  sf=$1
  sn=$2
  sold=$3
  short=$(sort -k2 -n "$sf" | awk -v n="$sn" 'NR<=n{print $1}')
  if [ -n "$sold" ]; then
    if awk -v ip="$sold" '$1==ip{f=1} END{exit !f}' "$sf"; then
      if ! printf '%s\n' "$short" | grep -qxF "$sold"; then
        short="$sold $short"
      fi
    fi
  fi
  printf '%s\n' "$short" | awk '!seen[$0]++'
}

# Pick the best candidate with hysteresis. $mode: root|image|video.
# Output: "<ip> <score> <SELECT|KEEP> <extra>"
pick_metric() {
  pf=$1
  pold=$2
  pmode=$3
  if [ "$pmode" = video ]; then
    pbest=$(sort -k2 -n -r "$pf" | head -1)
  else
    pbest=$(sort -k2 -n "$pf" | head -1)
  fi
  pbestip=${pbest%% *}
  prest=${pbest#* }
  pbestscore=${prest%% *}
  pbestextra=""
  case "$prest" in *" "*) pbestextra=${prest#* };; esac
  keep=0
  if [ -n "$pold" ]; then
    poldscore=$(awk -v ip="$pold" '$1==ip{print $2}' "$pf")
    if [ -n "$poldscore" ]; then
      if [ "$pmode" = video ]; then
        if awk -v o="$poldscore" -v b="$pbestscore" 'BEGIN{exit !(o >= b*0.80)}'; then keep=1; fi
      else
        if awk -v o="$poldscore" -v b="$pbestscore" 'BEGIN{exit !(o <= b*1.25)}'; then keep=1; fi
      fi
    fi
  fi
  if [ "$keep" = 1 ]; then
    pold_extra=$(awk -v ip="$pold" '$1==ip{print $3}' "$pf")
    echo "$pold $poldscore KEEP $pold_extra"
  else
    echo "$pbestip $pbestscore SELECT $pbestextra"
  fi
}

page_has_selection() {
  ppage=$(curl -s --max-time 8 "$PAGES_MEDIA?ts=$(date +%s)" 2>/dev/null)
  echo "$ppage" | grep -q 'Generated:' || return 1
  for ph in $MEDIA_HOSTS; do
    pline=$(printf '%s\n' "$selbody" | awk -v h="$ph" '$1==h{print $0}')
    [ -z "$pline" ] && continue
    set -- $pline
    phost=$1
    pv4=$2
    pv6=${3:-}
    printf '%s' "$ppage" | grep -qF "|${phost}|\$dnstype=A,dnsrewrite=NOERROR;A;${pv4}" || return 1
    if [ -n "$pv6" ]; then
      printf '%s' "$ppage" | grep -qF "|${phost}|\$dnstype=AAAA,dnsrewrite=NOERROR;AAAA;${pv6}" || return 1
    fi
  done
  return 0
}

refresh_agh() {
  tries=0
  ready=0
  while [ "$tries" -lt "$PAGE_WAIT_TRIES" ]; do
    tries=$((tries+1))
    if page_has_selection; then ready=1; log "PAGES updated (attempt $tries)"; break; fi
    sleep 8
  done
  [ "$ready" = 1 ] || log "PAGES wait timeout; refreshing AGH once anyway"
  if [ ! -f "$AGH_CRED" ]; then log "AGH skip: credentials missing"; return 0; fi
  code=$(curl -sk -o /tmp/xcom-agh-refresh.json -w '%{http_code}' --max-time 20 -u "$(cat "$AGH_CRED")" -H 'Content-Type: application/json' -d '{"whitelist":false}' "$AGH_REFRESH_URL" 2>/dev/null)
  log "AGH refresh ($code) $(head -c 160 /tmp/xcom-agh-refresh.json 2>/dev/null)"
}

log "media probe start"

body=""
selbody=""
failed=0
for h in $MEDIA_HOSTS; do
  old4=$(awk -v h="$h" '$1==h{print $2}' "$SELECTED" 2>/dev/null)
  old6=$(awk -v h="$h" '$1==h{print $3}' "$SELECTED" 2>/dev/null)
  mode=root
  [ "$h" = "video.twimg.com" ] && mode=video
  [ "$h" = "pbs.twimg.com" ] && mode=image

  : > /tmp/xcom-pool4.$$
  for ip in $CANDIDATES; do
    t=$(root_metric "$h" "$ip" 4)
    [ -n "$t" ] && echo "$ip $t" >> /tmp/xcom-pool4.$$
  done
  if [ ! -s /tmp/xcom-pool4.$$ ]; then
    log "FAIL $h: no v4 candidate passed root probe"
    failed=1
    rm -f /tmp/xcom-pool4.$$ /tmp/xcom-pool6.$$ /tmp/xcom-real4.$$ /tmp/xcom-real6.$$
    continue
  fi

  if [ "$mode" = root ]; then
    res4=$(pick_metric /tmp/xcom-pool4.$$ "$old4" root)
  else
    topn=$VIDEO_TOP
    [ "$mode" = image ] && topn=$IMG_TOP
    : > /tmp/xcom-real4.$$
    for ip in $(real_shortlist /tmp/xcom-pool4.$$ "$topn" "$old4"); do
      rr=$(probe_real "$h" "$ip" 4 "$mode")
      if [ -n "$rr" ]; then
        if [ "$mode" = video ]; then
          echo "$ip $rr" >> /tmp/xcom-real4.$$
          log "VIDEO $h $ip median=${rr} KB/s"
        else
          set -- $rr
          echo "$ip $1 $2" >> /tmp/xcom-real4.$$
          log "IMAGE $h $ip total=$1 ttfb=$2"
        fi
      fi
    done
    if [ -s /tmp/xcom-real4.$$ ]; then
      res4=$(pick_metric /tmp/xcom-real4.$$ "$old4" "$mode")
    else
      log "WARN $h: v4 real probe failed; falling back to root"
      res4=$(pick_metric /tmp/xcom-pool4.$$ "$old4" root)
    fi
    rm -f /tmp/xcom-real4.$$
  fi
  set -- $res4
  best4=$1
  score4=$2
  action4=$3
  extra4=$4
  log "$action4 $h -> $best4 ($score4 $extra4)"

  : > /tmp/xcom-pool6.$$
  for ip in $V6_CANDIDATES; do
    t=$(root_metric "$h" "$ip" 6)
    [ -n "$t" ] && echo "$ip $t" >> /tmp/xcom-pool6.$$
  done
  best6=""
  if [ -s /tmp/xcom-pool6.$$ ]; then
    if [ "$mode" = root ]; then
      res6=$(pick_metric /tmp/xcom-pool6.$$ "$old6" root)
    else
      : > /tmp/xcom-real6.$$
      for ip in $(real_shortlist /tmp/xcom-pool6.$$ 5 "$old6"); do
        rr=$(probe_real "$h" "$ip" 6 "$mode")
        if [ -n "$rr" ]; then
          if [ "$mode" = video ]; then
            echo "$ip $rr" >> /tmp/xcom-real6.$$
            log "VIDEO6 $h $ip median=${rr} KB/s"
          else
            set -- $rr
            echo "$ip $1 $2" >> /tmp/xcom-real6.$$
            log "IMAGE6 $h $ip total=$1 ttfb=$2"
          fi
        fi
      done
      if [ -s /tmp/xcom-real6.$$ ]; then
        res6=$(pick_metric /tmp/xcom-real6.$$ "$old6" "$mode")
      else
        log "WARN $h: v6 real probe failed; falling back to root"
        res6=$(pick_metric /tmp/xcom-pool6.$$ "$old6" root)
      fi
      rm -f /tmp/xcom-real6.$$
    fi
    set -- $res6
    best6=$1
    score6=$2
    action6=$3
    extra6=$4
    log "V6 $action6 $h -> $best6 ($score6 $extra6)"
  fi

  if [ -n "$best6" ]; then
    body="${body}${h} ${best4} ${best6}
"
    selbody="${selbody}${h} ${best4} ${best6}
"
  else
    body="${body}${h} ${best4}
"
    selbody="${selbody}${h} ${best4}
"
  fi
  rm -f /tmp/xcom-pool4.$$ /tmp/xcom-pool6.$$
done

if [ "$failed" -ne 0 ]; then
  log "ABORT keeping previous media-ips.txt"
  exit 1
fi

newhash=$(printf '%s' "$body" | sha256sum | awk '{print $1}')
if [ -f "$STATE" ] && [ "$(cat "$STATE")" = "$newhash" ]; then
  printf '%s' "$selbody" > "$SELECTED"
  log "no change"
  exit 0
fi

content="# Auto-generated by /root/xcom-media-probe.sh on the ImmortalWrt router.
# Fastly edges that completed a handshake from this line on $(date '+%Y-%m-%d %H:%M').
${body}"
resp=$(curl -s --max-time 20 -H "Authorization: Bearer $TOKEN" "https://api.github.com/repos/$REPO/contents/$FILE")
sha=$(printf '%s' "$resp" | grep -o '"sha": *"[0-9a-f]*"' | head -1 | sed 's/.*"\([0-9a-f]\{40\}\)".*/\1/')
b64=$(printf '%s' "$content" | openssl base64 -A)
if [ -n "$sha" ]; then
  json=$(printf '{"message":"Router: refresh the Fastly media edge report","content":"%s","sha":"%s","branch":"main"}' "$b64" "$sha")
else
  json=$(printf '{"message":"Router: add the Fastly media edge report","content":"%s","branch":"main"}' "$b64")
fi
code=$(curl -s -o /tmp/xcom-media-put.json -w '%{http_code}' -X PUT --max-time 25 \
  -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
  -H "Content-Type: application/json" -d "$json" \
  "https://api.github.com/repos/$REPO/contents/$FILE")
if [ "$code" = "200" ] || [ "$code" = "201" ]; then
  printf '%s' "$newhash" > "$STATE"
  printf '%s' "$selbody" > "$SELECTED"
  log "UPDATED ($code)"
else
  log "PUT failed ($code) $(head -c 160 /tmp/xcom-media-put.json)"
  exit 1
fi

refresh_agh
exit 0
