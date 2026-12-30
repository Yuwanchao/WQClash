#define _DARWIN_C_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <unistd.h>

// Unprivileged lifetime guard. We only start the adjacent bundled executable,
// in the caller's private working directory, and only signal our unreaped child.
// A forced quit of the GUI cannot leave a mixed port listening indefinitely.
static volatile sig_atomic_t stopping;
static void stop_handler(int number) {
    (void)number;
    stopping = 1;
}

static int collect(pid_t child) {
    int status = 0;
    pid_t result;
    do { result = waitpid(child, &status, WNOHANG); } while (result == -1 && errno == EINTR);
    if (result == 0) return -1;
    if (result != child || !WIFEXITED(status)) return 1;
    return WEXITSTATUS(status);
}

int main(int argc, char **argv, char **environment) {
    pid_t parent = getppid();
    char expected[32];
    snprintf(expected, sizeof(expected), "%d", parent);
    if (argc != 3 || parent <= 1 || strcmp(expected, argv[1]) != 0) return 2;
    const int test = !strcmp(argv[2], "check");
    if (!test && strcmp(argv[2], "run") != 0) return 2;
    char core[PATH_MAX];
    uint32_t length = sizeof(core);
    if (_NSGetExecutablePath(core, &length) != 0) return 2;
    char *leaf = strrchr(core, '/');
    if (!leaf) return 2;
    const size_t capacity = sizeof(core) - (size_t)(leaf + 1 - core);
    if (strlcpy(leaf + 1, "mihomo", capacity) >= capacity) return 2;
    char *args[] = {core, "-d", ".", "-f", "runtime.yaml", test ? "-t" : NULL, NULL};

    struct sigaction action = {0};
    action.sa_handler = stop_handler;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGTERM, &action, NULL) || sigaction(SIGINT, &action, NULL)
        || sigaction(SIGHUP, &action, NULL)) return 2;
    int queue = kqueue();
    if (queue < 0 || fcntl(queue, F_SETFD, FD_CLOEXEC) < 0) return 2;
    struct kevent changes[4];
    EV_SET(&changes[0], (uintptr_t)parent, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    EV_SET(&changes[1], SIGTERM, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    EV_SET(&changes[2], SIGINT, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    EV_SET(&changes[3], SIGHUP, EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
    if (kevent(queue, changes, 4, NULL, 0, NULL) != 0 || stopping || getppid() != parent) return 2;
    posix_spawnattr_t attr;
    if (posix_spawnattr_init(&attr) != 0) return 2;
    if (posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) != 0) {
        posix_spawnattr_destroy(&attr);
        return 2;
    }
    pid_t child;
    const int spawned = posix_spawn(&child, core, NULL, &attr, args, environment);
    posix_spawnattr_destroy(&attr);
    if (spawned != 0) return 2;
    EV_SET(&changes[0], (uintptr_t)child, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    if (kevent(queue, changes, 1, NULL, 0, NULL) != 0) stopping = 1;
    while (!stopping && getppid() == parent) {
        int code = collect(child);
        if (code >= 0) return code;
        struct kevent event;
        if (kevent(queue, NULL, 0, &event, 1, NULL) < 0) {
            if (errno != EINTR) break;
        } else if (event.filter == EVFILT_SIGNAL || event.ident == (uintptr_t)parent) break;
    }

    int code = collect(child);
    if (code >= 0) return code;
    kill(child, SIGTERM);
    for (int i = 0; i < 12; ++i) {
        code = collect(child);
        if (code >= 0) return code;
        struct kevent event;
        struct timespec wait_slice = {0, 50000000L};
        if (kevent(queue, NULL, 0, &event, 1, &wait_slice) > 0 && event.ident == (uintptr_t)child) {
            code = collect(child);
            if (code >= 0) return code;
            break;
        }
    }
    kill(child, SIGKILL);
    while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
    return 1;
}
