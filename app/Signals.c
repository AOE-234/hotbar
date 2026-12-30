// Who asked Hotbar to end? Only a handler like this one learns that. It may do almost nothing, so it passes the news on through a pipe.
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdatomic.h>
#include <unistd.h>

/// SIGINT is the installer's way to close Hotbar for good. SIGTERM counts only from the system (root: logout, shutdown, the login job removed)
/// or when macOS does not say who sent it.
bool dc_obeys(DCSignal s) { return s.number == SIGINT || s.uid == 0 || s.pid <= 0; }

static int out = -1;
static atomic_bool must_end;        // a pipe full of requests that do not count cannot crowd this out
_Static_assert(ATOMIC_BOOL_LOCK_FREE == 2, "a signal handler must never wait for a lock");
bool dc_must_end(void) { return must_end; }
static void heard(int number, siginfo_t *from, void *unused) {
    (void)unused;
    int before = errno;
    DCSignal s = { number, from ? from->si_pid : 0, from ? from->si_uid : 0 };
    if (dc_obeys(s)) must_end = true;       // before the write, which only wakes the reader and tells the log
    (void)!write(out, &s, sizeof s);
    errno = before;
}
int dc_signals(void) {
    int ends[2];
    if (pipe(ends) != 0) return -1;
    for (int i = 0; i < 2; i++) {
        fcntl(ends[i], F_SETFD, FD_CLOEXEC); fcntl(ends[i], F_SETFL, O_NONBLOCK);
        if (!(fcntl(ends[i], F_GETFL) & O_NONBLOCK)) { close(ends[0]); close(ends[1]); return -1; }     // the handler could hang
    }
    out = ends[1];
    struct sigaction a = { .sa_sigaction = heard, .sa_flags = SA_SIGINFO | SA_RESTART };
    sigaction(SIGTERM, &a, 0); sigaction(SIGINT, &a, 0);
    signal(SIGHUP, SIG_IGN);    // listening to it too made macOS lose the sender when it arrived together with a SIGTERM
    return ends[0];
}
