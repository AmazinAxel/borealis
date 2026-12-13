// mesh-connect PORT TIMEOUT_MS ADDR...: ssh's ProxyCommand (with ProxyUseFdpass) for mesh hosts. Connects to every
// address at once (direct wg0, relay wg1), hands ssh the first socket that connects and exits: no wait for a dead
// path, no process left in the data path. IPv4 only (the mesh's 10.77.x addresses).
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static int dial(const char *ip, int port) {
  struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
  if (inet_pton(AF_INET, ip, &a.sin_addr) != 1) return -1;
  int s = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
  if (s < 0) return -1;
  if (connect(s, (struct sockaddr *)&a, sizeof a) == 0 || errno == EINPROGRESS) return s;
  close(s); // e.g. wg0 has no peer for it yet: ENOKEY at once
  return -1;
}

// the socket to ssh over the socketpair it gave as stdout
static int pass(int fd) {
  char b = 0;
  struct iovec v = { &b, 1 };
  union { struct cmsghdr h; char buf[CMSG_SPACE(sizeof(int))]; } c;
  memset(&c, 0, sizeof c);
  struct msghdr m = { .msg_iov = &v, .msg_iovlen = 1, .msg_control = c.buf, .msg_controllen = sizeof c.buf };
  struct cmsghdr *h = CMSG_FIRSTHDR(&m);
  h->cmsg_level = SOL_SOCKET;
  h->cmsg_type = SCM_RIGHTS;
  h->cmsg_len = CMSG_LEN(sizeof(int));
  memcpy(CMSG_DATA(h), &fd, sizeof fd);
  return sendmsg(1, &m, 0) == 1 ? 0 : -1;
}

static long long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

int main(int argc, char **argv) {
  if (argc < 4) { fputs("usage: mesh-connect PORT TIMEOUT_MS ADDR...\n", stderr); return 2; }
  int port = atoi(argv[1]), n = argc - 3, live = 0;
  long long deadline = now_ms() + atoi(argv[2]);
  struct pollfd p[n];
  for (int i = 0; i < n; i++) {
    p[i].fd = dial(argv[i + 3], port);
    p[i].events = POLLOUT;
    live += p[i].fd >= 0;
  }
  while (live) {
    long long left = deadline - now_ms();
    if (left <= 0 || poll(p, n, (int)left) <= 0) break;
    for (int i = 0; i < n; i++) {
      if (p[i].fd < 0 || !p[i].revents) continue;
      int err = 0;
      socklen_t len = sizeof err;
      getsockopt(p[i].fd, SOL_SOCKET, SO_ERROR, &err, &len);
      if (!err) {
        fcntl(p[i].fd, F_SETFL, fcntl(p[i].fd, F_GETFL) & ~O_NONBLOCK);
        return pass(p[i].fd) ? 1 : 0; // exiting closes the losers
      }
      close(p[i].fd);
      p[i].fd = -1;
      live--;
    }
  }
  fprintf(stderr, "mesh-connect: no path to port %d\n", port);
  return 1;
}
