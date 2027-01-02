# mesh-rosenpass <rosenpass config, no peers> <peer table> <key dir> <stale seconds> <strict 0|1>   (borealis apps/mesh.nix)
# Runs rosenpass (all capabilities dropped) and owns every mesh WireGuard peer's preshared key:
#   post-quantum key: the pair's last Rosenpass key (which has the static pair key mixed in), for up to <stale> seconds
#                     after it was made, by the boot clock (counts suspend; Rosenpass's own clock doesn't)
#   static pair key:  peers without Rosenpass, and the fallback for a managed pair with no fresh key (logged at err),
#                     so a pair whose Rosenpass is down still has today's key on both ends instead of a dead link.
#                     strict=1: no fallback: a random key only this end knows (<key dir>/.drop-<peer>, new per fallback)
#                     replaces it on wgr only, so the sealed relay to that peer is really down (removing the key would
#                     leave plain WireGuard on both ends). wg0, wg1 and wgx keep the static fallback: see apply
# Table lines: <peer> <wireguard pubkey> <static key file> <rosenpass public key|-> <endpoint|-> <dev>...
# <key dir>/<peer>: rosenpass's key out (base64); <key dir>/.state: each peer's state, for `mesh-rp status`;
# <key dir>/.since: each peer's last exchange and state, kept over restarts: a key still good goes back in place, and
# rosenpass exits on any send error, so a restart loop that began each peer's <stale> seconds again would hold a dead
# key forever
# rosenpass runs as the same user, so it can write all of <key dir>: whatever is read back from there is checked first
# (bash runs what it finds inside $(( )) and array subscripts)
# Nothing runs on a fixed tick. It wakes for: a rosenpass key event (checks every peer: it's one wg call); a link event
# (rtnetlink) on one of the peer devices, since a device made again gets networkd's static keys; the moment the oldest
# post-quantum key goes stale; 5 s after its start and after a key could not be set. networkd puts the static keys back on
# existing devices too when it starts, with no event: the unit restarts this with it (partOf)
set -u
cfg=$1 table=$2 out=$3 stale=${4:-180} strict=${5:-0}
declare -A pub mgd stf devs state since kern seen
key='^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$' num='^[1-9][0-9]{0,9}$' name='^[a-z0-9][a-z0-9-]*$'
now() { read -r now _ < /proc/uptime; now=${now%.*}; } # sets $now: no fork
err() { echo "<3>mesh-rosenpass: $*" >&2; } # journald priority err
now
toml=$(<"$cfg")
while read -r n p f pk ep d; do
  [ -n "$n" ] || continue
  pub[$n]=$p mgd[$n]=1 stf[$n]=$f devs[$n]=$d
  state[$n]=unknown since[$n]=$now
  [ "$pk" != - ] || { mgd[$n]=0; continue; }
  # rosenpass exits on a peer it can't load, for all of them: leave that one out (it falls back like any other)
  k=; [ ! -r "$f" ] || read -r k < "$f"
  [[ $k =~ $key ]] || { err "$n: no static key (mesh-psk push), left out"; continue; }
  h=$(sha256sum < "$pk") sz=$(stat -Lc %s "$pk")
  [ "$sz" = 524160 ] && [ -z "${seen[$h]+x}" ] || { err "$n: bad or duplicate rosenpass public key, left out"; continue; }
  seen[$h]=1
  toml+=$'\n\n[[peers]]\n'"public_key = \"$pk\""$'\n'"pre_shared_key = \"$f\""$'\n'"key_out = \"$out/$n\""
  [ "$ep" = - ] || toml+=$'\n'"endpoint = \"$ep\""
done < "$table"
printf '%s\n' "$toml" > "$out/.toml"
[ ! -r "$out/.since" ] || while read -r n t st; do
  [[ $n =~ $name && $t =~ $num ]] && [ -n "${state[$n]+x}" ] && [ "$t" -le "$now" ] || continue
  since[$n]=$t; [ "$st" != pq ] || [ "${mgd[$n]}" = 0 ] || state[$n]=pq
done < "$out/.since"
mark() { local n s=; for n in "${!since[@]}"; do s+="$n ${since[$n]} ${state[$n]}"$'\n'; done; printf '%s' "$s" > "$out/.since"; }
mark

# what the kernel holds, every device and peer in one call: this runs on every event, on a Pi Zero too
load() { local d p k; kern=(); while read -r d p k; do kern[$d $p]=$k; done < <(wg show all preshared-keys 2>/dev/null); }

apply() { # peer (after load): put the key its state wants on each of its devices
  local n=$1 f k= g= kg= d c df dk
  case ${state[$n]} in
    pq) f=$out/$n ;;
    static) f=${stf[$n]} ;;
    # strict: a random key only this end knows (g) on wgr, the sealed relay: what crosses the internet and the hub between
    # two hosts never goes on the static key alone. Every other link keeps the static key (f), because the exchange that
    # brings the post-quantum key back travels over them: to the peer's relay address through wg0 while a direct link is
    # up, else through wg1 (the hub; Rosenpass skips wgr's table). A random key on wg1/wgx would cut every exchange for
    # good; on wg0 a hub outage plus a reboot or a suspend would cut a LAN pair until both ends restart networkd. Either
    # would leave a host unreachable
    fallback) f=${stf[$n]}; if [ "$strict" = 1 ]; then g=$out/.drop-$n; [ -s "$g" ] || drop "$n"; fi ;;
    *) return 0 ;; # unknown: leave the kernel's key until an exchange or the stale timeout settles it
  esac
  [ -r "$f" ] || return 0 # static key not pushed yet: networkd left the peer out too
  read -r k < "$f" # no newline in rosenpass's: read fails but sets k
  [[ $k =~ $key ]] || { retry=1; return 0; } # mid-write: again in 5 s
  if [ -n "$g" ]; then
    [ ! -r "$g" ] || read -r kg < "$g"
    [[ $kg =~ $key ]] || { kg=; retry=1; } # a random key that couldn't be made: again in 5 s (the other links still get theirs)
  fi
  for d in ${devs[$n]}; do
    c=${kern[$d ${pub[$n]}]-}
    [ -n "$c" ] || continue # not a peer there (or the device is down/recreating): wg set would add it; its link event comes back here
    df=$f dk=$k
    if [ -n "$g" ] && [ "$d" = wgr ]; then [ -n "$kg" ] || continue; df=$g dk=$kg; fi
    [ "$c" = "$dk" ] && continue
    wg set "$d" peer "${pub[$n]}" preshared-key "$df" || { err "$n on $d: wg set failed"; retry=1; }
  done
}

drop() { # peer: a fresh random key for this fallback (runtime dir, umask 0077: 0600)
  (umask 077; head -c 32 /dev/urandom | base64 > "$out/.drop-$1.new" && mv -f "$out/.drop-$1.new" "$out/.drop-$1") || err "$1: random key failed"
}

saved=
save() { # rewrites .state only when a peer's state changed
  local n s= v
  for n in "${!state[@]}"; do
    v=${state[$n]}
    [ "$v" = fallback ] && { if [ "$strict" = 1 ]; then v="static (fallback; strict: sealed relay down)"; else v="static (fallback)"; fi; }
    s+="$n $v"$'\n'
  done
  [ "$s" = "$saved" ] && return 0
  printf '%s' "$s" > "$out/.state.new" && mv -f "$out/.state.new" "$out/.state" && saved=$s
}

fall() { # peer, reason: a managed pair lost its post-quantum key
  [ "${state[$1]}" = fallback ] || { [ "$strict" = 1 ] && drop "$1"; err "$1: $2, $([ "$strict" = 1 ] && echo "static key on wg0 and the hub links, sealed relay (wgr) down (strict)" || echo "falling back to the static key")"; }
  state[$1]=fallback; mark
}

retry=
reconcile() {
  local n
  now; retry=
  load
  for n in "${!state[@]}"; do
    if [ "${mgd[$n]}" = 0 ]; then
      state[$n]=static
    elif [ "${state[$n]}" != fallback ] && [ $((now - since[$n])) -ge "$stale" ]; then
      fall "$n" "no post-quantum key for ${stale}s"
    fi
    apply "$n"
  done
  save
}

wait_for() { # to = seconds until the next thing due (a key going stale, a retry), empty when nothing is
  local n d
  now; to=
  [ -n "$retry" ] && to=5
  for n in "${!state[@]}"; do
    [ "${mgd[$n]}" = 1 ] && [ "${state[$n]}" != fallback ] || continue
    d=$((since[$n] + stale - now))
    if [ -z "$to" ] || [ "$d" -lt "$to" ]; then to=$d; fi
  done
}

declare -A ours # devices with a peer here: their link events are ours
for n in "${!devs[@]}"; do for d in ${devs[$n]}; do ours[$d]=1; done; done

# at boot wg1 shows up moments before networkd gives it the address rosenpass listens on, and a failed bind costs a restart
# (5 s, and on a Pi the seconds rosenpass takes to load). Up to 5 s: then it fails as it would have
[[ $toml =~ listen\ =\ \[\"([0-9.]+): ]] && for ((i = 0; i < 25; i++)); do
  [ -z "$(ip -o -4 address show to "${BASH_REMATCH[1]}")" ] || break
  sleep 0.2
done

# one stream: rosenpass's key events and every link event; either side exiting closes it (systemd restarts us).
# rosenpass parses every peer's packets: no capabilities (only this loop's wg set needs CAP_NET_ADMIN)
exec 3< <(
  ip -o monitor link & m=$!
  setpriv --inh-caps=-all --ambient-caps=-all -- rosenpass exchange-config "$out/.toml" & r=$!
  wait -n
  kill "$m" "$r" 2>/dev/null
)
reconcile
retry=1 # once more in 5 s: networkd may still be setting its devices up
while :; do
  wait_for
  if [ -n "$to" ] && [ "$to" -le 0 ]; then reconcile; continue; fi
  if read -r ${to:+-t "$to"} -u 3 line; then
    case $line in
      output-key\ *) # rosenpass prints "output-key peer <id> key-file "<file>" exchanged|stale"
        read -r _ _ _ _ f why _ <<<"$line"
        f=${f//\"/}; n=${f##*/}
        [[ $n =~ $name ]] && [ -n "${state[$n]+x}" ] || continue
        case $why in
          exchanged)
            [ "${state[$n]}" = pq ] || echo "mesh-rosenpass: $n: post-quantum key in place" >&2
            now; state[$n]=pq since[$n]=$now; mark ;;
          stale) fall "$n" "exchange expired" ;;
        esac
        load; for n in "${!state[@]}"; do apply "$n"; done; save ;;
      [0-9]*) # "<index>: <dev>[@<link>]: <flags> ...": a device of ours made or changed, put its peers' keys back
        d=${line#*: } d=${d%%:*} d=${d%%@*}
        [ -n "${ours[$d]+x}" ] || continue
        load
        for n in "${!state[@]}"; do case " ${devs[$n]} " in *" $d "*) apply "$n" ;; esac; done ;;
    esac # anything else (a "Deleted" link, rosenpass's other output) changes nothing here
  else
    [ $? -gt 128 ] || { err "rosenpass or the link monitor exited"; exit 1; } # EOF: systemd restarts us
    reconcile # a key went stale, or a retry is due
  fi
done
