# mesh-rosenpass <rosenpass config> <peer table> <key dir> [stale seconds]   (borealis apps/mesh.nix, apps/mesh.md)
# Runs rosenpass and owns every mesh WireGuard peer's preshared key:
#   post-quantum key: the pair's last Rosenpass key (which has the static pair key mixed in), for up to <stale> seconds
#                     after it was made, by the boot clock (counts suspend; Rosenpass's own clock doesn't)
#   static pair key:  every other time (no exchange yet, stale, peer without Rosenpass), so a pair whose Rosenpass is
#                     down still has today's key on both ends instead of a dead link
# Table lines: <peer> <wireguard pubkey> <managed 0|1> <static key file> <dev>...
# <key dir>/<peer>: rosenpass's key out (base64); <key dir>/.state: each peer's state, for `mesh-rp status`
# Nothing runs on a fixed tick. It wakes for: a rosenpass key event; a link event (rtnetlink) on one of the peer
# devices, since a device made again gets networkd's static keys back (networkd never rewrites an existing one); the
# moment the oldest post-quantum key goes stale; and, only after a key could not be set, a retry 5 s later.
set -u
cfg=$1 table=$2 out=$3 stale=${4:-180}
declare -A pub mgd stf devs state since
now() { local u; read -r u _ < /proc/uptime; echo "${u%.*}"; }
start=$(now)
while read -r n p m f d; do
  [ -n "$n" ] || continue
  pub[$n]=$p mgd[$n]=$m stf[$n]=$f devs[$n]=$d
  state[$n]=unknown since[$n]=$start
done < "$table"

# what the kernel holds for one peer on one device
current() { wg show "$1" preshared-keys 2>/dev/null | while read -r k v; do [ "$k" = "$2" ] && { echo "$v"; break; }; done; }

apply() { # peer: put the key its state wants on each of its devices
  local n=$1 f k d c
  case ${state[$n]} in
    pq) f=$out/$n ;;
    static) f=${stf[$n]} ;;
    *) return 0 ;; # unknown: leave the kernel's key until an exchange or the stale timeout settles it
  esac
  k=$(head -c 44 "$f" 2>/dev/null) || return 0 # missing (static key not pushed yet: networkd left the peer out too)
  [ "${#k}" = 44 ] || { retry=1; return 0; } # mid-write: again in 5 s
  for d in ${devs[$n]}; do
    c=$(current "$d" "${pub[$n]}")
    [ -n "$c" ] || continue # not a peer there (or the device is down/recreating): wg set would add it; its link event comes back here
    [ "$c" = "$k" ] && continue
    wg set "$d" peer "${pub[$n]}" preshared-key "$f" || { echo "mesh-rosenpass: $n on $d: wg set failed" >&2; retry=1; }
  done
}

saved=
save() { # rewrites .state only when a peer's state changed
  local n s=
  for n in "${!state[@]}"; do s+="$n ${state[$n]}"$'\n'; done
  [ "$s" = "$saved" ] && return 0
  printf '%s' "$s" > "$out/.state.new" && mv -f "$out/.state.new" "$out/.state" && saved=$s
}

retry=
reconcile() {
  local t n
  t=$(now) retry=
  for n in "${!state[@]}"; do
    if [ "${mgd[$n]}" = 0 ]; then
      state[$n]=static
    elif [ "${state[$n]}" != static ] && [ $((t - since[$n])) -ge "$stale" ]; then
      [ "${state[$n]}" = pq ] && echo "mesh-rosenpass: $n: no post-quantum key for ${stale}s, back to the static key" >&2
      state[$n]=static
    fi
    apply "$n"
  done
  save
}

wait_for() { # to = seconds until the next thing due (a key going stale, a retry), empty when nothing is
  local n d t
  t=$(now) to=
  [ -n "$retry" ] && to=5
  for n in "${!state[@]}"; do
    [ "${mgd[$n]}" = 1 ] && [ "${state[$n]}" != static ] || continue
    d=$((since[$n] + stale - t))
    if [ -z "$to" ] || [ "$d" -lt "$to" ]; then to=$d; fi
  done
}

declare -A ours # devices with a peer here: their link events are ours
for n in "${!devs[@]}"; do for d in ${devs[$n]}; do ours[$d]=1; done; done

# one stream: rosenpass's key events and every link event; either side exiting closes it (systemd restarts us)
exec 3< <(
  ip -o monitor link & m=$!
  rosenpass exchange-config "$cfg" & r=$!
  wait -n
  kill "$m" "$r" 2>/dev/null
)
reconcile
while :; do
  wait_for
  if [ -n "$to" ] && [ "$to" -le 0 ]; then reconcile; continue; fi
  if read -r ${to:+-t "$to"} -u 3 line; then
    case $line in
      output-key\ *) # rosenpass prints "output-key peer <id> key-file "<file>" exchanged|stale"
        read -r _ _ _ _ f why _ <<<"$line"
        f=${f//\"/}; n=${f##*/}
        [ -n "${state[$n]+x}" ] || continue
        case $why in
          exchanged)
            [ "${state[$n]}" = pq ] || echo "mesh-rosenpass: $n: post-quantum key in place" >&2
            state[$n]=pq since[$n]=$(now) ;;
          stale)
            [ "${state[$n]}" = static ] || echo "mesh-rosenpass: $n: exchange expired, back to the static key" >&2
            state[$n]=static ;;
        esac
        apply "$n"; save ;;
      [0-9]*) # "<index>: <dev>[@<link>]: <flags> ...": a device of ours made or changed, put its peers' keys back
        d=${line#*: } d=${d%%:*} d=${d%%@*}
        [ -n "${ours[$d]+x}" ] || continue
        for n in "${!state[@]}"; do case " ${devs[$n]} " in *" $d "*) apply "$n" ;; esac; done ;;
    esac # anything else (a "Deleted" link, rosenpass's other output) changes nothing here
  else
    [ $? -gt 128 ] || { echo "mesh-rosenpass: rosenpass or the link monitor exited" >&2; exit 1; } # EOF: systemd restarts us
    reconcile # a key went stale, or a retry is due
  fi
done
