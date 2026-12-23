if test (id -u) -ne 0
    echo "use sudo persist-prune" >&2
    exit 1
end
set -l persist /persist

# what impermanence bind-mounts out of $persist: every other mount of its device, by its root in it
set -l roots (awk -v m=$persist '
    { dev[NR] = $3; root[NR] = $4 }
    $5 == m && $4 == "/" && d == "" { d = $3 }
    END {
        if (d == "") exit 1
        for (i = 1; i <= NR; i++) if (dev[i] == d && root[i] != "/") print substr(root[i], 2)
    }' /proc/self/mountinfo)
or begin
    echo "$persist is not mounted" >&2
    exit 1
end
# mountinfo writes space, tab and backslash as octal escapes: a persisted "My Games" must not look stale
set -q roots[1]; and set roots (string replace -a -- '\040' ' ' $roots | string replace -a -- '\011' \t | string replace -a -- '\134' '\\')
# etc/ssh: host keys sshd reads in place (services.openssh.hostKeys in tmpfs-root.nix), not bind-mounted
set -g __pp_keep $roots nix swapfile lost+found etc/ssh $__pp_extra # extra: borealis.persistKeep
set -g __pp_stale

# by path relative to $persist (no substitution per entry): a kept path is skipped whole, so nothing under one is ever
# reached; a dir holding kept paths is walked; anything else is stale. Symlinks are never followed or deleted.
function __pp_walk -a pre
    for rel in $pre{*,.*}
        test -L $rel; and continue
        if contains -- $rel $__pp_keep
            continue
        else if string match -qr -- '^'(string escape --style=regex -- $rel)/ $__pp_keep # regex-escaped: a name with * ? [ is no wildcard
            __pp_walk $rel/
        else
            set -a __pp_stale $rel
        end
    end
end

cd $persist; or exit 1
__pp_walk ""

if not set -q __pp_stale[1]
    echo clean
    exit 0
end
set -l stale $persist/$__pp_stale

echo
du -sh $stale 2>/dev/null | string replace -ra '[\x00-\x08\x0a-\x1f\x7f]' ?
echo

read -l -P "Delete "(count $stale)" path(s)? [y/N] " ans
switch $ans
    case y Y yes YES
        # root deletes paths a user may own: each from inside its real parent (checked after the cd, so a parent swapped
        # for a symlink since the listing can't point the delete elsewhere), by one name (a symlink there is removed,
        # not followed), GNU rm (its tree walk never follows links), never onto another mount (a user's FUSE)
        for p in $stale
            set -l dir (path dirname -- $p)
            if not cd -- $dir 2>/dev/null; or test (pwd -P) != $dir
                echo "skipped "(string replace -ra '[[:cntrl:]]' ? -- $p)": its parent moved" >&2
                continue
            end
            set -l name (path basename -- $p)
            test -L $name; or chattr -R -i -- $name 2>/dev/null # never follow a link swapped in since listing
            $__pp_rm -rf --one-file-system -- $name
            test -e $name; or test -L $name; or echo "removed "(string replace -ra '[[:cntrl:]]' ? -- $p) # a path rm couldn't remove still exists and is not reported
        end
    case '*'
        echo aborted
end
