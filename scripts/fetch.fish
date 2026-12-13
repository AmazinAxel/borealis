set -l blue \e'[0;34m'
set -l cyan \e'[0;36m'
set -l white \e'[39m'
set -l lblue \e'[94m'
read -l -a s </proc/stat # cpu user nice system idle iowait irq softirq steal, since boot
set -l m (string match -rg '^(?:MemTotal|MemAvailable): +(\d+)' < /proc/meminfo) # KiB
set -l root /
test -d /persist; and set root /persist # tmpfs-root hosts: / is ram, state is on /persist
set -l d (string split ' ' (stat -f -c '%b %f %a %S' $root)) # blocks free avail blocksize: statfs, skips df's mount table parse
set -l busy (math $s[2] + $s[3] + $s[4] + $s[7] + $s[8] + $s[9])
set -l used (math $d[1] - $d[2])
# % cpu, disk (df Use%: reserved blocks excluded), memory; 1 decimal only below 10
set -l p (math $busy / \($busy + $s[5] + $s[6]\) x 100) (math $used / \($used + $d[3]\) x 100) (math 100 - $m[2] / $m[1] x 100)
for i in 1 2 3
    set p[$i] (printf %.1f $p[$i])
    string match -qr '^\d\.' $p[$i]; or set p[$i] (printf %.0f $p[$i])
end
set -l total (math $d[1] x $d[4] / 1e9)
set total (printf %.1f $total)
string match -qr '^\d\.' $total; or set total (printf %.0f $total)
# installed ram: MemTotal minus firmware/GPU/kernel reserve, rounded up to the next module size
# (512MiB, 1, 2, 3, 4, 6, 8, 12, 16, 24... GiB): Pi Zero 2W 0.4 -> 0.5, 16GiB desktop 14.8 -> 16
set -l mib (math $m[1] / 1024)
set -l ram 512
while test $ram -lt $mib
    if test $ram -ge 2048; and test (math $ram x 1.5) -ge $mib
        set ram (math $ram x 1.5)
        break
    end
    set ram (math $ram x 2)
end
set -l disk (printf "%.1fGB$cyan/$white%sGB ($cyan$p[2]%%$white)" (math $used x $d[4] / 1e9) $total)
set -l memory (printf "%.1fGB$cyan/$white%sGB ($cyan$p[3]%%$white)" (math \($m[1] - $m[2]\) / 1048576) (math $ram / 1024))

printf '\r\e[K'
printf '%s\n' \
    "$blue  ▗▄   $cyan▗▄ ▄▖    $white┌───────────────────────────┐" \
    "$blue ▄▄🬸█▄▄▄$cyan🬸█▛ $blue▃" \
    "$cyan   ▟▛    ▜$blue▃▟🬕    $cyan CPU:  $white$p[1]%" \
    "$cyan🬋🬋🬫█      $blue█🬛🬋🬋   $cyan Disk: $white$disk" \
    "$cyan 🬷▛🮃$blue▙    ▟▛      $cyan Mem:  $white$memory" \
    "$cyan 🮃$blue ▟█🬴$cyan▀▀▀█🬴▀▀" \
    "$blue  ▝▀ ▀▘   $cyan▀▘    $white└───────────────────────────┘"
