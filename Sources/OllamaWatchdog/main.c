#include "COllamaProc.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/time.h>
#include <sys/types.h>
#include <unistd.h>

static const char *kWatchdogVersion = "1.0";
static volatile sig_atomic_t g_clean_shutdown = 0;

static void handle_clean_signal(int sig) {
    (void)sig;
    g_clean_shutdown = 1;
}

static int parse_int_arg(const char *str, long *out_val) {
    if (!str || str[0] == '\0') {
        return -1;
    }
    char *endptr = NULL;
    errno = 0;
    long val = strtol(str, &endptr, 10);
    if (errno != 0 || endptr == str || *endptr != '\0') {
        return -1;
    }
    *out_val = val;
    return 0;
}

int main(int argc, const char *argv[]) {
    if (argc >= 2 && strcmp(argv[1], "--version") == 0) {
        printf("ollama-watchdog %s\n", kWatchdogVersion);
        return 0;
    }

    pid_t parent_pid = -1;
    pid_t target_pgid = -1;
    int grace_ms = 2000;
    int sweep_ollama = 1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--parent-pid") == 0 && i + 1 < argc) {
            long val = 0;
            if (parse_int_arg(argv[++i], &val) != 0 || val <= 1) {
                fprintf(stderr, "Invalid --parent-pid value\n");
                return 2;
            }
            parent_pid = (pid_t)val;
        } else if (strcmp(argv[i], "--pgid") == 0 && i + 1 < argc) {
            long val = 0;
            if (parse_int_arg(argv[++i], &val) != 0 || val <= 1) {
                fprintf(stderr, "Invalid --pgid value\n");
                return 2;
            }
            target_pgid = (pid_t)val;
        } else if (strcmp(argv[i], "--grace-ms") == 0 && i + 1 < argc) {
            long val = 0;
            if (parse_int_arg(argv[++i], &val) != 0 || val <= 0) {
                fprintf(stderr, "Invalid --grace-ms value\n");
                return 2;
            }
            grace_ms = (int)val;
        } else if (strcmp(argv[i], "--sweep-ollama") == 0 && i + 1 < argc) {
            long val = 0;
            if (parse_int_arg(argv[++i], &val) != 0) {
                fprintf(stderr, "Invalid --sweep-ollama value\n");
                return 2;
            }
            sweep_ollama = (val != 0) ? 1 : 0;
        } else {
            fprintf(stderr, "Unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (parent_pid <= 1 || target_pgid <= 1) {
        fprintf(stderr, "Usage: ollama-watchdog --version | --parent-pid <pid> --pgid <pgid> [--grace-ms <ms>] [--sweep-ollama <0|1>]\n");
        return 2;
    }

    signal(SIGPIPE, SIG_IGN);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_clean_signal;
    sigemptyset(&sa.sa_mask);
    /* Do NOT set SA_RESTART so kevent() wakes up immediately with EINTR. */
    sa.sa_flags = 0;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    int kq = kqueue();
    if (kq < 0) {
        perror("kqueue");
        return 1;
    }

    struct kevent change;
    EV_SET(&change, (uintptr_t)parent_pid, EVFILT_PROC, EV_ADD | EV_ENABLE | EV_ONESHOT, NOTE_EXIT, 0, NULL);

    int parent_exited = 0;
    if (kevent(kq, &change, 1, NULL, 0, NULL) == -1) {
        if (errno == ESRCH) {
            /* Parent already exited before kqueue registration completed. */
            parent_exited = 1;
        } else if (errno == EINTR && g_clean_shutdown) {
            close(kq);
            return 0;
        } else {
            perror("kevent register");
            close(kq);
            return 1;
        }
    }

    while (!parent_exited && !g_clean_shutdown) {
        if (kill(parent_pid, 0) == -1 && errno == ESRCH) {
            parent_exited = 1;
            break;
        }

        struct kevent event;
        int nev = kevent(kq, NULL, 0, &event, 1, NULL);
        if (nev > 0) {
            if ((event.filter == EVFILT_PROC) && (event.fflags & NOTE_EXIT)) {
                parent_exited = 1;
                break;
            }
        } else if (nev == -1) {
            if (errno == EINTR) {
                continue;
            }
            break;
        }
    }

    close(kq);

    if (g_clean_shutdown && !parent_exited) {
        return 0;
    }

    ollamac_proc_terminate_pgid(target_pgid, grace_ms);
    if (sweep_ollama) {
        ollamac_proc_terminate_all_ollama(grace_ms, getpid());
    }

    return 0;
}
