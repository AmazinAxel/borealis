// contain <socket> <app id> <x11> <command...>: runs command with <socket> as its own way to sway, on which sway offers
// only the ordinary protocols: no screen capture, virtual keyboard, clipboard manager or layer shell (security-context-v1).
// The socket stops taking clients when the last process of command is gone.
// Unless <x11> is 1, command reaches no abstract socket outside: Xwayland listens on one too, which no mount hides
#include <errno.h>
#include <linux/landlock.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <unistd.h>
#include "security-context-v1.h"

static struct wp_security_context_manager_v1 *manager;
static void global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t v) {
  if (!strcmp(iface, wp_security_context_manager_v1_interface.name)) manager = wl_registry_bind(r, name, &wp_security_context_manager_v1_interface, 1);
}
static void gone(void *d, struct wl_registry *r, uint32_t name) {}
static int die(const char *what) { fprintf(stderr, "contain: %s: %s\n", what, strerror(errno)); return 1; }
// bwrap sets no_new_privs itself. A kernel without Landlock or older than 6.12 (ABI 6) can't: it runs without
static int no_abstract_sockets(void) {
  if (syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION) < 6) return 0;
  struct landlock_ruleset_attr r = { .scoped = LANDLOCK_SCOPE_ABSTRACT_UNIX_SOCKET };
  int fd = syscall(SYS_landlock_create_ruleset, &r, sizeof r, 0);
  return fd < 0 || prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) || syscall(SYS_landlock_restrict_self, fd, 0) || close(fd);
}

int main(int argc, char **argv) {
  struct sockaddr_un a = { .sun_family = AF_UNIX };
  if (argc < 5 || strlen(argv[1]) >= sizeof a.sun_path) return die("usage: contain <socket> <app id> <x11> <command...>");
  strcpy(a.sun_path, argv[1]);
  int s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0), alive[2]; // alive: its write end stays open in command
  unlink(argv[1]); // an earlier run's; an app still using it keeps its mount
  if (s < 0 || bind(s, (void *)&a, sizeof a) || listen(s, 128) || pipe(alive)) return die(argv[1]);

  struct wl_display *d = wl_display_connect(NULL);
  if (!d) return die("no wayland compositor");
  wl_registry_add_listener(wl_display_get_registry(d), &(struct wl_registry_listener){ global, gone }, NULL);
  wl_display_roundtrip(d);
  if (!manager) return die("the compositor has no security-context-v1"); // never fall back to the full socket
  struct wp_security_context_v1 *c = wp_security_context_manager_v1_create_listener(manager, s, alive[0]);
  wp_security_context_v1_set_sandbox_engine(c, "borealis.contain");
  wp_security_context_v1_set_app_id(c, argv[2]);
  wp_security_context_v1_commit(c);
  if (wl_display_roundtrip(d) < 0) return die("security-context-v1");
  wl_display_disconnect(d);
  close(alive[0]);
  if (strcmp(argv[3], "1") && no_abstract_sockets()) return die("landlock");
  execvp(argv[4], argv + 4);
  return die(argv[4]);
}
