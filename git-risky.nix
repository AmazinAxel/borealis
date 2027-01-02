# Repo config that names a program or pulls in another file (filter/diff drivers, core.sshCommand/pager/editor, include):
# git is never run on its own in a repo with any of these (yazi's git plugin, the Claude statusline)
"^(filter|diff)\\.|^core\\.(fsmonitor|sshcommand|pager|editor|hookspath|askpass|gitproxy)$|^include(if)?\\."
