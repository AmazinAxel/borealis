# NTS-authenticated time, for hosts with an RTC (every desktop): strict DoT resolves the NTS names at boot. Those without
# one (the Pis) keep timesyncd: DoT's certificate checks need the clock first
{ config, lib, ... }: {
  services.chrony = {
    enable = true;
    enableNTS = true;
    servers = [ "time.cloudflare.com" "nts.netnod.se" "ptbtime1.ptb.de" ];
    makestep = { threshold = 1; limit = 3; }; # step a large boot offset instead of slewing for hours
    # a dead RTC: skip the NTS certificates' validity check until the first clock update (else no NTS source ever syncs);
    # the pinned address below still resolves while the wrong date breaks strict DoT. No plain NTP server as a last
    # resort: authselectmode mix never selects one while no NTS source answers
    extraConfig = "nocerttimecheck 1";
  };
  networking.hosts = lib.genAttrs [ "162.159.200.123" "162.159.200.1" ] (_: [ "time.cloudflare.com" ]);
  environment.persistence."/persist".directories = [
    { directory = "/var/lib/chrony"; user = toString config.ids.uids.chrony; group = toString config.ids.gids.chrony; mode = "0750"; } # drift, NTS cookies; by number: activation creates it before userborn adds the user
  ];
}
