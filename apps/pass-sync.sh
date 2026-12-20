# pass-sync: pull the pass store from its remote, take only commits signed by one of $signers, then push ours.
# The remote may be an untrusted host: whoever owns it could commit a file a sync script installs into
# ~/.ssh, or a new .gpg-id that every later `pass insert` encrypts to. Here an unsigned or foreign-signed commit stops
# the pull, a .gpg-id change waits for a yes, and PASSWORD_STORE_SIGNING_KEY (apps/pass-sync.nix) has pass itself refuse a
# .gpg-id without a valid signature. One gpg verify per new commit.
# $signers: 40-hex primary fingerprints, from borealis.passSync.signers (apps/pass-sync.nix)
store=${PASSWORD_STORE_DIR:-$HOME/.password-store}
g() { git -C "$store" "$@"; }

if [ -z "$signers" ]; then
  echo "pass-sync: no signing key set (borealis.passSync.signers): not pulling unverified commits" >&2
  exit 1
fi
# what pass commits through git is signed too (idempotent, local config only)
g config commit.gpgsign true
g config user.signingkey "${signers%% *}"

signed() { # every commit in the range signed by one of $signers (good signature; primary or subkey fingerprint)
  local c st fp sub
  for c in $(g rev-list "$1"); do
    read -r st fp sub < <(g log -1 --format='%G? %GP %GF' "$c")
    case "$st" in G | U) ;; *) echo "pass-sync: commit $c has no good signature ($st)" >&2; return 1 ;; esac
    case " $signers " in *" $fp "* | *" $sub "*) ;; *) echo "pass-sync: commit $c is signed by $fp, not by borealis.passSync.signers" >&2; return 1 ;; esac
  done
}

g fetch --quiet
up=$(g rev-parse '@{u}')
if ! signed "HEAD..$up"; then
  echo "pass-sync: not pulling. Inspect with: pass git log --show-signature HEAD..@{u}" >&2
  exit 1
fi
base=$(g merge-base HEAD "$up")
mapfile -t changed < <(g diff --name-only "$base" "$up" | grep -E '(^|/)\.gpg-id(\.sig)?$' || true)
if [ "${#changed[@]}" -gt 0 ]; then
  echo "pass-sync: the pull changes who passwords are encrypted to:" >&2
  g diff "$base" "$up" -- "${changed[@]}" >&2
  ans=
  [ -t 0 ] && read -r -p "accept? [y/N] " ans
  case "$ans" in y | Y | yes) ;; *) echo "pass-sync: not pulling" >&2; exit 1 ;; esac
fi
g rebase --quiet "$up" # the commit just verified, not whatever @{u} is by now
# ours unsigned (made before signing was on): re-signed on the way out
signed "$up..HEAD" 2>/dev/null || g rebase --quiet --force-rebase --gpg-sign="${signers%% *}" "$up"
if [ "$(g rev-list --count "$up..HEAD")" -gt 0 ]; then g push --quiet; fi
