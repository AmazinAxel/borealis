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
  local log c st fp sub
  log=$(g log --format='%H %G? %GP %GF' "$1") || return 1 # a failed walk is not an empty range
  [ -n "$log" ] || return 0
  while read -r c st fp sub; do
    case "$st" in G | U) ;; *) echo "pass-sync: commit $c has no good signature ($st)" >&2; return 1 ;; esac
    case " $signers " in *" $fp "* | *" $sub "*) ;; *) echo "pass-sync: commit $c is signed by $fp, not by borealis.passSync.signers" >&2; return 1 ;; esac
  done <<<"$log"
}

rebase() { # a conflict or a cancelled signature must not leave the store mid-rebase: the next `pass insert` would land on no branch
  g rebase --quiet "$@" && return
  g rebase --abort 2>/dev/null || true
  echo "pass-sync: rebase failed, store left as it was. An entry changed on both sides? Settle it with: pass git rebase" >&2
  exit 1
}

g fetch --quiet --no-tags # a tag from the remote could shadow a branch name
up=$(g rev-parse '@{u}')
if ! signed "HEAD..$up"; then
  echo "pass-sync: not pulling. Inspect with: pass git log --show-signature HEAD..@{u}" >&2
  exit 1
fi
base=$(g merge-base HEAD "$up")
ids=(':(glob)**/.gpg-id' ':(glob)**/.gpg-id.sig') # pathspecs, not a grep of names: git quotes non-ascii ones and hides a rename's old one
if ! g diff --quiet "$base" "$up" -- "${ids[@]}"; then
  echo "pass-sync: the pull changes who passwords are encrypted to:" >&2
  g diff "$base" "$up" -- "${ids[@]}" >&2
  ans=
  [ -t 0 ] && read -r -p "accept? [y/N] " ans
  case "$ans" in y | Y | yes) ;; *) echo "pass-sync: not pulling" >&2; exit 1 ;; esac
fi
rebase "$up" # the commit just verified, not whatever @{u} is by now
# ours unsigned (made before signing was on): re-signed on the way out
signed "$up..HEAD" 2>/dev/null || rebase --force-rebase --gpg-sign="${signers%% *}" "$up"
if [ "$(g rev-list --count "$up..HEAD")" -gt 0 ]; then g push --quiet; fi
