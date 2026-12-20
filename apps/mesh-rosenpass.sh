# mesh-rosenpass <rosenpass config> <peer table> <key dir> [stale seconds]   (borealis apps/mesh.nix, apps/mesh.md)
# Runs rosenpass and owns every mesh WireGuard peer's preshared key:
#   post-quantum key: the pair's last Rosenpass key (which has the static pair key mixed in), for up to <stale> seconds
#                     after it was made, by the boot clock (counts suspend; Rosenpass's own clock doesn't)
#   static pair key:  every other time (no exchange yet, stale, peer without Rosenpass), so a pair whose Rosenpass is
#                     down still has today's key on both ends instead of a dead link
# Table lines: <peer> <wireguard pubkey> <managed 0|1> <static key file> <dev>...
# <key dir>/<peer>: rosenpass's key out (base64); <key dir>/.state: each peer's state, for `mesh-rp status`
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
  k=$(head -c 44 "$f" 2>/dev/null) || return 0
  [ "${#k}" = 44 ] || return 0 # mid-write or missing: next pass
  for d in ${devs[$n]}; do
    c=$(current "$d" "${pub[$n]}")
    [ -n "$c" ] || continue # not a peer there (or the device is down/recreating): wg set would add it
    [ "$c" = "$k" ] && continue
    wg set "$d" peer "${pub[$n]}" preshared-key "$f" || echo "mesh-rosenpass: $n on $d: wg set failed" >&2
  done
}

saved=
save() { # rewrites .state only when a peer's state changed
  local n s=
  for n in "${!state[@]}"; do s+="$n ${state[$n]}"$'\n'; done
  [ "$s" = "$saved" ] && return 0
  printf '%s' "$s" > "$out/.state.new" && mv -f "$out/.state.new" "$out/.state" && saved=$s
}

last=0
reconcile() {
  local t n
  t=$(now) last=$t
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

exec 3< <(exec rosenpass exchange-config "$cfg")
reconcile
while :; do
  if read -r -t 5 -u 3 tag _ _ _ f why _; then
    [ "$tag" = output-key ] || continue # rosenpass prints "output-key peer <id> key-file "<file>" exchanged|stale"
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
    apply "$n"; save
    [ $(($(now) - last)) -lt 5 ] || reconcile # a busy stream never times out
  else
    [ $? -gt 128 ] || { echo "mesh-rosenpass: rosenpass exited" >&2; exit 1; } # EOF: rosenpass died, systemd restarts us
    reconcile
  fi
done
