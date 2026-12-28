// Keeps a terminal running after EasyClaude quits.
//   keeper open <socket> <program> [args]   start a program in the background and show it here
//   keeper attach <socket>                  show one that's already running
//   keeper check <socket>                   exit 0 if it's running
//   keeper kill <socket>                    end it
// The background half owns the program's terminal and remembers its recent output. The half the app runs just passes
// bytes both ways, so it can come and go. The two can be from different versions of the app: don't change the messages.
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <util.h>

// Every message is a type, a 4-byte length and that many bytes.
// To the background half: 'h' hello + size, 'w' new size, 'd' typed, 'k' kill. Back: 'r' earlier output, 'e' end of it, 'd' output, 'x' exit code.
enum { HEAD = 5, CHUNK = 32768, KEEP = 1 << 20, DROP = 1 << 18, FULL = 1 << 18 };

typedef struct { char *p; size_t n, cap; } Buf;
static void add(Buf *b, const void *p, size_t n) {
  if (b->n + n > b->cap) {
    b->cap = (b->n + n) * 2;
    if (!(b->p = realloc(b->p, b->cap))) _exit(1);
  }
  memcpy(b->p + b->n, p, n);
  b->n += n;
}
static void cut(Buf *b, size_t n) { memmove(b->p, b->p + n, b->n -= n); }
static void message(Buf *b, char type, const void *p, uint32_t n) {
  add(b, &type, 1); add(b, &n, 4); add(b, p, n);
}
// The first whole message in b: its length, or -1 if more bytes are needed.
static ssize_t whole(Buf *b) {
  uint32_t n;
  if (b->n < HEAD) return -1;
  memcpy(&n, b->p + 1, 4);
  if (n > CHUNK * 4) _exit(1);
  return b->n < HEAD + n ? -1 : (ssize_t)n;
}
// Both return -1 once the other side is gone, 0 if there's nothing to do right now.
static ssize_t fill(int fd, Buf *b) {
  char t[CHUNK];
  ssize_t n = read(fd, t, sizeof t);
  if (n > 0) add(b, t, n);
  return n > 0 ? n : n < 0 && (errno == EAGAIN || errno == EINTR) ? 0 : -1;
}
static ssize_t drain(int fd, Buf *b) {
  if (!b->n) return 0;
  ssize_t n = write(fd, b->p, b->n);
  if (n > 0) cut(b, n);
  return n >= 0 ? n : errno == EAGAIN || errno == EINTR ? 0 : -1;
}
static void nonblocking(int fd) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); }
static long now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }

static struct sockaddr_un address(const char *path) {
  struct sockaddr_un a = { .sun_family = AF_UNIX };
  if (strlcpy(a.sun_path, path, sizeof a.sun_path) >= sizeof a.sun_path) { fprintf(stderr, "The path is too long: %s\n", path); exit(1); }
  return a;
}
static int dial(const char *path) {
  struct sockaddr_un a = address(path);
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  if (connect(s, (struct sockaddr *)&a, sizeof a) == 0) return s;
  close(s);
  return -1;
}

// ---- Background half

// Old output is dropped from the front, but the modes it switched on (full screen, mouse, paste) still apply,
// so they're collected as it goes and sent first.
static struct { int id; char on; } modes[64];
static int modeCount;
static void remember(const char *p, size_t n) {
  for (size_t i = 0; i + 3 < n; i++) {
    if (p[i] != 27 || p[i + 1] != '[' || p[i + 2] != '?') continue;
    int ids[16], count = 0, id = 0;
    size_t j = i + 3;
    for (; j < n && ((p[j] >= '0' && p[j] <= '9') || p[j] == ';'); j++) {
      if (p[j] == ';') { if (count < 15) ids[count++] = id; id = 0; } else if (id < 100000) id = id * 10 + p[j] - '0';
    }
    ids[count++] = id;
    if (j == n || (p[j] != 'h' && p[j] != 'l')) continue;
    for (int k = 0; k < count; k++) {
      int m = 0;
      while (m < modeCount && modes[m].id != ids[k]) m++;
      if (m == 64) continue;
      if (m == modeCount) modeCount++;
      modes[m].id = ids[k];
      modes[m].on = p[j];
    }
  }
}

static void hold(const char *path, char **argv, struct winsize size, int ready) {
  char pidfile[1100];
  snprintf(pidfile, sizeof pidfile, "%s.pid", path);
  struct sockaddr_un a = address(path);
  int door = socket(AF_UNIX, SOCK_STREAM, 0), tty;
  umask(077); // only this user can connect
  unlink(path);
  if (bind(door, (struct sockaddr *)&a, sizeof a) || listen(door, 8)) _exit(1);
  nonblocking(door);
  fcntl(door, F_SETFD, FD_CLOEXEC);
  fcntl(ready, F_SETFD, FD_CLOEXEC);
  pid_t child = forkpty(&tty, NULL, NULL, &size);
  if (child < 0) { unlink(path); _exit(1); }
  if (child == 0) {
    signal(SIGPIPE, SIG_DFL); signal(SIGHUP, SIG_DFL);
    umask(022);
    execv(argv[0], argv);
    perror(argv[0]);
    _exit(127);
  }
  fcntl(tty, F_SETFD, FD_CLOEXEC);
  nonblocking(tty);
  FILE *f = fopen(pidfile, "w");
  if (f) { fprintf(f, "%d\n", child); fclose(f); }
  if (chdir("/")) {} // don't keep a disk busy
  write(ready, "", 1);
  close(ready);

  Buf past = {0}, typed = {0}, out = {0};
  struct { int fd; Buf in; } guest[8];
  int guests = 0, viewer = -1, dropped = 0, status = 0, ended = 0;
  long killAt = 0, nudgeAt = 0, waitUntil = now() + 5000;
  for (;;) {
    struct pollfd p[10] = { { door, guests < 8 ? POLLIN : 0, 0 }, { ended ? -1 : tty, (viewer < 0 || out.n < FULL ? POLLIN : 0) | (typed.n ? POLLOUT : 0), 0 } };
    for (int i = 0; i < guests; i++)
      p[i + 2] = (struct pollfd){ guest[i].fd, (typed.n < FULL ? POLLIN : 0) | (guest[i].fd == viewer && out.n ? POLLOUT : 0), 0 };
    int polled = guests;
    poll(p, polled + 2, killAt || nudgeAt || ended ? 50 : 1000);

    if (!ended && waitpid(child, &status, WNOHANG) == child) ended = 1;
    if (killAt && now() > killAt) { kill(child, SIGKILL); killAt = now() + 1000; }
    if (nudgeAt && now() > nudgeAt) { ioctl(tty, TIOCSWINSZ, &size); nudgeAt = 0; }

    if ((p[1].revents & (POLLIN | POLLHUP)) || ended) {
      // Once the program has ended, take what's left and stop, even if something it started still has the terminal open.
      for (int rounds = 0; rounds < (ended ? 64 : 1); rounds++) {
        size_t from = past.n;
        ssize_t n = fill(tty, &past);
        if (n <= 0) { if (n < 0 && !ended) usleep(10000); break; }
        if (viewer >= 0) message(&out, 'd', past.p + from, n);
        if (past.n > KEEP) {
          size_t at = DROP;
          while (at < past.n - 1 && past.p[at] != '\n') at++; // not in the middle of a colour code
          remember(past.p, at);
          cut(&past, at);
          dropped = 1;
        }
      }
    }
    if (p[1].revents & POLLOUT) drain(tty, &typed);

    for (int i = polled - 1; i >= 0; i--) {
      int fd = guest[i].fd, gone = 0;
      if (p[i + 2].revents & (POLLIN | POLLHUP | POLLERR)) gone = fill(fd, &guest[i].in) < 0;
      ssize_t n;
      while ((n = whole(&guest[i].in)) >= 0) {
        char type = guest[i].in.p[0], *body = guest[i].in.p + HEAD;
        if (type == 'h' && viewer >= 0) { gone = 1; break; } // already on screen somewhere
        if ((type == 'h' || (type == 'w' && fd == viewer)) && n == sizeof size) {
          struct winsize old = size;
          memcpy(&size, body, sizeof size);
          struct winsize first = size;
          if (type == 'h') {
            viewer = fd;
            waitUntil = 0;
            out.n = 0;
            for (int m = 0; m < modeCount; m++) {
              char s[32];
              message(&out, 'r', s, snprintf(s, sizeof s, "\033[?%d%c", modes[m].id, modes[m].on));
            }
            for (size_t at = 0; at < past.n; at += CHUNK) message(&out, 'r', past.p + at, past.n - at < CHUNK ? past.n - at : CHUNK);
            message(&out, 'e', "", 0);
            // With only part of the output left, a full-screen program has to draw itself again. A changed size makes it.
            if (dropped && old.ws_row == size.ws_row && old.ws_col == size.ws_col && size.ws_row > 2) { first.ws_row--; nudgeAt = now() + 150; }
          }
          ioctl(tty, TIOCSWINSZ, &first);
        }
        if (type == 'd' && fd == viewer) add(&typed, body, n);
        if (type == 'k' && !killAt) {
          pid_t front = tcgetpgrp(tty);
          if (front > 0) killpg(front, SIGHUP);
          kill(child, SIGHUP);
          killAt = now() + 1000;
        }
        cut(&guest[i].in, HEAD + n);
      }
      if (!gone && fd == viewer) gone = drain(fd, &out) < 0;
      if (gone) {
        close(fd);
        free(guest[i].in.p);
        if (fd == viewer) { viewer = -1; out.n = 0; }
        guest[i] = guest[--guests];
      }
    }
    if ((p[0].revents & POLLIN) && guests < 8) {
      int fd = accept(door, NULL, NULL);
      if (fd >= 0) {
        nonblocking(fd);
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        guest[guests].fd = fd;
        guest[guests++].in = (Buf){0};
      }
    }
    // Something that ends at once can beat the app here, and its message still has to be seen.
    if (ended && now() > waitUntil) break;
  }
  unlink(path);
  unlink(pidfile);
  if (viewer >= 0) {
    unsigned char code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    message(&out, 'x', &code, 1);
    fcntl(viewer, F_SETFL, fcntl(viewer, F_GETFL) & ~O_NONBLOCK);
    while (out.n && drain(viewer, &out) >= 0) {}
  }
  _exit(0);
}

static void start(const char *path, char **argv, struct winsize size) {
  int ready[2];
  char c;
  if (pipe(ready)) exit(1);
  pid_t p = fork();
  if (p == 0) {
    // Its own session, and not our child, so nothing that ends the app reaches it.
    setsid();
    if (fork()) _exit(0);
    int null = open("/dev/null", O_RDWR);
    for (int i = 0; i < 3; i++) dup2(null, i);
    for (int i = 3; i < 256; i++) if (i != ready[1]) close(i);
    hold(path, argv, size, ready[1]);
  }
  close(ready[1]);
  waitpid(p, NULL, 0);
  if (read(ready[0], &c, 1) != 1) { fprintf(stderr, "Couldn't start the terminal.\n"); exit(1); }
  close(ready[0]);
}

// ---- The half the app runs

static struct termios before;
static int raw;
static void restore(void) { if (raw) tcsetattr(0, TCSANOW, &before); }
static void onResize(int s) {} // only to wake up poll

static int show(int s, struct winsize size, int returning) {
  struct termios t;
  if (tcgetattr(0, &before) == 0) {
    t = before;
    cfmakeraw(&t);
    raw = 1;
    tcsetattr(0, TCSANOW, &t);
    atexit(restore);
  }
  struct sigaction w = { .sa_handler = onResize };
  sigaction(SIGWINCH, &w, NULL);
  Buf in = {0}, out = {0}, typed = {0};
  message(&out, 'h', &size, sizeof size);
  nonblocking(s);
  // Earlier output can hold questions for the terminal ("where's the cursor?"). It answers them again, and the program
  // would take that for typing. So ask one more, and ignore everything until that is answered. A new program's first
  // questions are still waiting for their answers, so this is only for coming back to one.
  static const char ask[] = "\033[5n", reply[] = "\033[0n";
  int asked = 1, replaying = returning, matched = 0;
  long giveUp = 0;
  for (;;) {
    struct pollfd p[2] = { { 0, out.n < FULL ? POLLIN : 0, 0 }, { s, POLLIN | (out.n ? POLLOUT : 0), 0 } };
    poll(p, 2, replaying ? 50 : 1000);
    struct winsize new;
    if (ioctl(0, TIOCGWINSZ, &new) == 0 && memcmp(&new, &size, sizeof size)) {
      size = new;
      message(&out, 'w', &size, sizeof size);
    }
    if (p[0].revents & (POLLIN | POLLHUP)) {
      typed.n = 0;
      if (fill(0, &typed) < 0) return 0; // the app has gone
      size_t from = 0;
      for (; replaying && from < typed.n; from++) {
        matched = typed.p[from] == reply[matched] ? matched + 1 : typed.p[from] == reply[0];
        if (matched == 4) { matched = 0; if (--asked == 0) replaying = 0; }
      }
      if (from < typed.n) message(&out, 'd', typed.p + from, typed.n - from);
    }
    if (giveUp && now() > giveUp) replaying = 0;
    if ((p[1].revents & (POLLIN | POLLHUP)) && fill(s, &in) < 0) return 0;
    ssize_t n;
    while ((n = whole(&in)) >= 0) {
      char type = in.p[0], *body = in.p + HEAD;
      if (type == 'x') return (unsigned char)body[0];
      if (type == 'r') for (ssize_t i = 0; i + 4 <= n; i++) if (!memcmp(body + i, ask, 4)) asked++;
      if (type == 'e' && returning) {
        body = (char *)ask;
        giveUp = now() + 3000;
      }
      for (size_t at = 0, len = type == 'e' && returning ? 4 : n; at < len;) {
        ssize_t w = write(1, body + at, len - at);
        if (w > 0) at += w; else if (errno != EINTR) return 0;
      }
      cut(&in, HEAD + n);
    }
    if (drain(s, &out) < 0) return 0;
  }
}

int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: keeper open|attach|check|kill <socket> [program args]\n"); return 2; }
  signal(SIGPIPE, SIG_IGN);
  const char *what = argv[1], *path = argv[2];
  struct winsize size = { 24, 80, 0, 0 };
  ioctl(0, TIOCGWINSZ, &size);
  if (!strcmp(what, "open") && argc > 3) start(path, argv + 3, size);
  int s = dial(path);
  if (s < 0) return 1;
  if (!strcmp(what, "check")) return 0;
  if (!strcmp(what, "kill")) {
    Buf b = {0};
    char c;
    message(&b, 'k', "", 0);
    while (b.n && drain(s, &b) >= 0) {}
    while (read(s, &c, 1) > 0) {} // until it has ended
    return 0;
  }
  return show(s, size, !strcmp(what, "attach"));
}
