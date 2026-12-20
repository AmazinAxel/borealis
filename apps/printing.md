# printing

CUPS over IPP Everywhere, no driver packages and no network discovery. Printer config persists.

```fish
sudo lpadmin -p office -E -v ipp://192.168.1.50/ipp/print -m everywhere  # add, by IP
lpoptions -d office                                                      # make default
lp somefile.pdf                                                          # print
lpstat -v                                                                # list printers
sudo lpadmin -x office                                                   # remove
```

The web UI is at <http://localhost:631>.
