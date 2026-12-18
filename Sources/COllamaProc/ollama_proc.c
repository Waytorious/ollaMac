#include "COllamaProc.h"

#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/proc.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <util.h>

extern char **environ;

#define OLLAMAC_LOG_CAP (64 * 1024)
#define OLLAMAC_DEFAULT_GRACE_MS 2000
#define OLLAMAC_DEFAULT_HOST "127.0.0.1:11434"

struct ollamac_supervisor {
    pthread_mutex_t mu;
    pid_t server_pid;
    pid_t server_pgid;
    pid_t watchdog_pid;
    int running;
    int last_exit_status;
    int kill_grace_ms;
    int log_read_fd;
    pthread_t log_thread;
    int log_thread_active;
    char resolved_binary[PATH_MAX];
    char log_ring[OLLAMAC_LOG_CAP];
    size_t log_head;
    size_t log_len;
};

static void write_err(char *err_buf, size_t err_size, const char *msg) {
    if (err_buf && err_size > 0) {
        snprintf(err_buf, err_size, "%s", msg ? msg : "unknown error");
    }
}

static void sleep_ms(int ms) {
    if (ms <= 0) {
        return;
    }
    struct timespec req;
    req.tv_sec = ms / 1000;
    req.tv_nsec = (long)(ms % 1000) * 1000000L;
    while (nanosleep(&req, &req) == -1 && errno == EINTR) {
    }
}

static long long monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
}

static const char *path_basename_c(const char *path) {
    if (!path) {
        return "";
    }
    const char *slash = strrchr(path, '/');
    return slash ? (slash + 1) : path;
}

static int is_pid_zombie(pid_t pid) {
    if (pid <= 0) {
        return 0;
    }
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    struct kinfo_proc kp;
    size_t len = sizeof(kp);
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) {
        return 0;
    }
    return kp.kp_proc.p_stat == SZOMB;
}

int ollamac_proc_pid_is_alive(pid_t pid) {
    if (pid <= 0) {
        return 0;
    }
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    struct kinfo_proc kp;
    size_t len = sizeof(kp);
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) {
        return 0;
    }
    return kp.kp_proc.p_stat != SZOMB ? 1 : 0;
}

static int is_matched_ollama_pid(pid_t pid, pid_t self_pid, pid_t exclude_pid) {
    if (pid <= 1 || pid == self_pid || (exclude_pid > 0 && pid == exclude_pid)) {
        return 0;
    }
    if (is_pid_zombie(pid)) {
        return 0;
    }

    char pathbuf[PROC_PIDPATHINFO_MAXSIZE];
    memset(pathbuf, 0, sizeof(pathbuf));
    int path_len = proc_pidpath(pid, pathbuf, (uint32_t)sizeof(pathbuf));
    if (path_len <= 0) {
        return 0;
    }

    const char *base = path_basename_c(pathbuf);
    if (strcmp(base, "ollama") == 0) {
        return 1;
    }
    if (strcmp(base, "Ollama") == 0 && strstr(pathbuf, "/Ollama.app/") != NULL) {
        return 1;
    }
    if (strcmp(base, "llama-server") == 0 && strstr(pathbuf, "/Ollama.app/") != NULL) {
        return 1;
    }
    return 0;
}

static int collect_matched_ollama_pids(pid_t *out_pids, int max_pids, pid_t exclude_pid) {
    int byte_count = proc_listallpids(NULL, 0);
    if (byte_count <= 0) {
        return 0;
    }
    size_t cap = (size_t)byte_count + 64;
    pid_t *all_pids = (pid_t *)calloc(cap, sizeof(pid_t));
    if (!all_pids) {
        return 0;
    }

    int filled_bytes = proc_listallpids(all_pids, (int)(cap * sizeof(pid_t)));
    int total = filled_bytes > 0 ? filled_bytes / (int)sizeof(pid_t) : 0;
    pid_t self_pid = getpid();
    int count = 0;

    for (int i = 0; i < total && count < max_pids; i++) {
        pid_t pid = all_pids[i];
        if (is_matched_ollama_pid(pid, self_pid, exclude_pid)) {
            out_pids[count++] = pid;
        }
    }

    free(all_pids);
    return count;
}

int ollamac_proc_abi_version(void) {
    return 1;
}

int ollamac_proc_find_binary(const char *override_path, char *out_path, size_t out_size) {
    if (!out_path || out_size == 0) {
        return -1;
    }
    out_path[0] = '\0';

    if (override_path && override_path[0] != '\0') {
        if (access(override_path, X_OK) == 0) {
            snprintf(out_path, out_size, "%s", override_path);
            return 0;
        }
        return -1;
    }

    const char *known_paths[] = {
        "/usr/local/bin/ollama",
        "/opt/homebrew/bin/ollama",
        "/Applications/Ollama.app/Contents/Resources/ollama",
        NULL
    };

    for (int i = 0; known_paths[i] != NULL; i++) {
        if (access(known_paths[i], X_OK) == 0) {
            snprintf(out_path, out_size, "%s", known_paths[i]);
            return 0;
        }
    }

    const char *home = getenv("HOME");
    if (home && home[0] != '\0') {
        char home_candidate[PATH_MAX];
        int n = snprintf(home_candidate, sizeof(home_candidate), "%s/.ollama/bin/ollama", home);
        if (n > 0 && (size_t)n < sizeof(home_candidate) && access(home_candidate, X_OK) == 0) {
            snprintf(out_path, out_size, "%s", home_candidate);
            return 0;
        }
    }

    const char *path_env = getenv("PATH");
    if (path_env && path_env[0] != '\0') {
        char *path_copy = strdup(path_env);
        if (path_copy) {
            char *saveptr = NULL;
            for (char *dir = strtok_r(path_copy, ":", &saveptr); dir != NULL; dir = strtok_r(NULL, ":", &saveptr)) {
                if (dir[0] == '\0') {
                    continue;
                }
                char candidate[PATH_MAX];
                int n = snprintf(candidate, sizeof(candidate), "%s/ollama", dir);
                if (n > 0 && (size_t)n < sizeof(candidate) && access(candidate, X_OK) == 0) {
                    snprintf(out_path, out_size, "%s", candidate);
                    free(path_copy);
                    return 0;
                }
            }
            free(path_copy);
        }
    }

    return -1;
}

int ollamac_proc_count_running_ollama(void) {
    pid_t pids[256];
    return collect_matched_ollama_pids(pids, 256, 0);
}

static int pgid_has_live_process(pid_t pgid) {
    if (pgid <= 0) {
        return 0;
    }
    if (kill(-pgid, 0) == -1 && errno == ESRCH) {
        return 0;
    }
    /* If leader is a zombie and no other members exist, kill(-pgid, 0) can still return 0 until reaped. */
    int byte_count = proc_listpids(PROC_PGRP_ONLY, (uint32_t)pgid, NULL, 0);
    if (byte_count <= 0) {
        return 0;
    }
    size_t cap = (size_t)byte_count / sizeof(pid_t) + 16;
    pid_t *pids = (pid_t *)calloc(cap, sizeof(pid_t));
    if (!pids) {
        return 1;
    }
    int filled = proc_listpids(PROC_PGRP_ONLY, (uint32_t)pgid, pids, (int)(cap * sizeof(pid_t)));
    int count = filled > 0 ? filled / (int)sizeof(pid_t) : 0;
    int alive = 0;
    for (int i = 0; i < count; i++) {
        if (pids[i] > 0 && !is_pid_zombie(pids[i])) {
            alive = 1;
            break;
        }
    }
    free(pids);
    return alive;
}

int ollamac_proc_terminate_pgid(pid_t pgid, int grace_ms) {
    if (pgid <= 1) {
        return -1;
    }
    if (grace_ms <= 0) {
        grace_ms = OLLAMAC_DEFAULT_GRACE_MS;
    }

    if (!pgid_has_live_process(pgid)) {
        return 0;
    }

    if (kill(-pgid, SIGTERM) == -1 && errno == ESRCH) {
        return 0;
    }

    long long deadline = monotonic_ms() + grace_ms;
    while (monotonic_ms() < deadline) {
        if (!pgid_has_live_process(pgid)) {
            return 0;
        }
        sleep_ms(25);
    }

    if (pgid_has_live_process(pgid)) {
        kill(-pgid, SIGKILL);
        long long kill_deadline = monotonic_ms() + 500;
        while (monotonic_ms() < kill_deadline) {
            if (!pgid_has_live_process(pgid)) {
                return 0;
            }
            sleep_ms(20);
        }
    }

    return pgid_has_live_process(pgid) ? -1 : 0;
}

int ollamac_proc_terminate_all_ollama(int grace_ms, pid_t exclude_pid) {
    if (grace_ms <= 0) {
        grace_ms = OLLAMAC_DEFAULT_GRACE_MS;
    }

    pid_t pids[256];
    int count = collect_matched_ollama_pids(pids, 256, exclude_pid);
    if (count == 0) {
        return 0;
    }

    for (int i = 0; i < count; i++) {
        kill(pids[i], SIGTERM);
    }

    long long deadline = monotonic_ms() + grace_ms;
    while (monotonic_ms() < deadline) {
        count = collect_matched_ollama_pids(pids, 256, exclude_pid);
        if (count == 0) {
            return 0;
        }
        sleep_ms(25);
    }

    count = collect_matched_ollama_pids(pids, 256, exclude_pid);
    for (int i = 0; i < count; i++) {
        kill(pids[i], SIGKILL);
    }

    long long kill_deadline = monotonic_ms() + 500;
    while (monotonic_ms() < kill_deadline) {
        count = collect_matched_ollama_pids(pids, 256, exclude_pid);
        if (count == 0) {
            return 0;
        }
        sleep_ms(20);
    }

    return collect_matched_ollama_pids(pids, 256, exclude_pid) == 0 ? 0 : -1;
}

static void ring_append(ollamac_supervisor_t *sup, const char *data, size_t n) {
    if (!sup || !data || n == 0) {
        return;
    }
    pthread_mutex_lock(&sup->mu);
    for (size_t i = 0; i < n; i++) {
        size_t pos = (sup->log_head + sup->log_len) % OLLAMAC_LOG_CAP;
        sup->log_ring[pos] = data[i];
        if (sup->log_len < OLLAMAC_LOG_CAP) {
            sup->log_len++;
        } else {
            sup->log_head = (sup->log_head + 1) % OLLAMAC_LOG_CAP;
        }
    }
    pthread_mutex_unlock(&sup->mu);
}

static void *log_reader_main(void *arg) {
    ollamac_supervisor_t *sup = (ollamac_supervisor_t *)arg;
    char buf[4096];

    for (;;) {
        pthread_mutex_lock(&sup->mu);
        int fd = sup->log_read_fd;
        pthread_mutex_unlock(&sup->mu);

        if (fd < 0) {
            break;
        }

        ssize_t n = read(fd, buf, sizeof(buf));
        if (n > 0) {
            ring_append(sup, buf, (size_t)n);
        } else if (n == 0) {
            break;
        } else if (errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
    return NULL;
}

static void refresh_child_status_locked(ollamac_supervisor_t *sup) {
    if (!sup || sup->server_pid <= 0 || !sup->running) {
        return;
    }
    int status = 0;
    pid_t waited = waitpid(sup->server_pid, &status, WNOHANG);
    if (waited == sup->server_pid) {
        sup->running = 0;
        if (WIFEXITED(status)) {
            sup->last_exit_status = WEXITSTATUS(status);
        } else if (WIFSIGNALED(status)) {
            sup->last_exit_status = 128 + WTERMSIG(status);
        } else {
            sup->last_exit_status = -1;
        }
    } else if (waited == -1 && errno == ECHILD) {
        sup->running = 0;
    }
}

static int env_key_matches(const char *entry, const char *key_eq, size_t key_len_with_eq) {
    return strncmp(entry, key_eq, key_len_with_eq) == 0;
}

static char **build_child_env(const char *host, const char *const *extra_env) {
    size_t count = 0;
    if (environ) {
        while (environ[count] != NULL) {
            count++;
        }
    }

    size_t extra_count = 0;
    if (extra_env) {
        while (extra_env[extra_count] != NULL) {
            extra_count++;
        }
    }

    char **envp = (char **)calloc(count + extra_count + 2, sizeof(char *));
    if (!envp) {
        return NULL;
    }

    size_t out_idx = 0;
    for (size_t i = 0; i < count; i++) {
        if (strncmp(environ[i], "OLLAMA_HOST=", 12) == 0) {
            continue;
        }
        int overridden = 0;
        for (size_t k = 0; k < extra_count; k++) {
            const char *eq = strchr(extra_env[k], '=');
            if (!eq) continue;
            size_t prefix_len = (size_t)(eq - extra_env[k]) + 1;
            if (env_key_matches(environ[i], extra_env[k], prefix_len)) {
                overridden = 1;
                break;
            }
        }
        if (overridden) {
            continue;
        }
        envp[out_idx] = strdup(environ[i]);
        if (!envp[out_idx]) {
            for (size_t j = 0; j < out_idx; j++) {
                free(envp[j]);
            }
            free(envp);
            return NULL;
        }
        out_idx++;
    }

    const char *effective_host = (host && host[0] != '\0') ? host : OLLAMAC_DEFAULT_HOST;
    size_t host_len = strlen("OLLAMA_HOST=") + strlen(effective_host) + 1;
    char *host_entry = (char *)malloc(host_len);
    if (!host_entry) {
        for (size_t j = 0; j < out_idx; j++) {
            free(envp[j]);
        }
        free(envp);
        return NULL;
    }
    snprintf(host_entry, host_len, "OLLAMA_HOST=%s", effective_host);
    envp[out_idx++] = host_entry;

    for (size_t k = 0; k < extra_count; k++) {
        if (strchr(extra_env[k], '=') == NULL) {
            continue;
        }
        envp[out_idx] = strdup(extra_env[k]);
        if (!envp[out_idx]) {
            for (size_t j = 0; j < out_idx; j++) {
                free(envp[j]);
            }
            free(envp);
            return NULL;
        }
        out_idx++;
    }

    envp[out_idx] = NULL;
    return envp;
}

static void free_str_array(char **arr) {
    if (!arr) {
        return;
    }
    for (size_t i = 0; arr[i] != NULL; i++) {
        free(arr[i]);
    }
    free(arr);
}

static void stop_watchdog_locked(ollamac_supervisor_t *sup) {
    if (!sup || sup->watchdog_pid <= 0) {
        return;
    }
    pid_t wpid = sup->watchdog_pid;
    sup->watchdog_pid = -1;

    int status = 0;
    if (waitpid(wpid, &status, WNOHANG) == wpid) {
        return;
    }

    kill(wpid, SIGTERM);
    long long deadline = monotonic_ms() + 500;
    while (monotonic_ms() < deadline) {
        pid_t r = waitpid(wpid, &status, WNOHANG);
        if (r == wpid || (r == -1 && errno == ECHILD)) {
            return;
        }
        sleep_ms(15);
    }

    kill(wpid, SIGKILL);
    waitpid(wpid, &status, 0);
}

ollamac_supervisor_t *ollamac_supervisor_create(void) {
    ollamac_supervisor_t *sup = (ollamac_supervisor_t *)calloc(1, sizeof(ollamac_supervisor_t));
    if (!sup) {
        return NULL;
    }
    pthread_mutex_init(&sup->mu, NULL);
    sup->server_pid = -1;
    sup->server_pgid = -1;
    sup->watchdog_pid = -1;
    sup->running = 0;
    sup->last_exit_status = 0;
    sup->kill_grace_ms = OLLAMAC_DEFAULT_GRACE_MS;
    sup->log_read_fd = -1;
    sup->log_thread_active = 0;
    return sup;
}

void ollamac_supervisor_destroy(ollamac_supervisor_t *sup) {
    if (!sup) {
        return;
    }
    ollamac_supervisor_stop(sup, 0);
    pthread_mutex_destroy(&sup->mu);
    free(sup);
}

int ollamac_supervisor_start(
    ollamac_supervisor_t *sup,
    const ollamac_start_options_t *opts,
    char *err_buf,
    size_t err_size
) {
    if (!sup) {
        write_err(err_buf, err_size, "supervisor handle is NULL");
        return -1;
    }

    ollamac_start_options_t defaults = {0};
    if (!opts) {
        opts = &defaults;
    }

    int grace_ms = opts->kill_grace_ms > 0 ? opts->kill_grace_ms : OLLAMAC_DEFAULT_GRACE_MS;

    pthread_mutex_lock(&sup->mu);
    refresh_child_status_locked(sup);
    if (sup->running) {
        pthread_mutex_unlock(&sup->mu);
        write_err(err_buf, err_size, "supervisor is already running");
        return -1;
    }
    pthread_mutex_unlock(&sup->mu);

    /* Ensure any leftover reader thread or FDs from a previous run are cleaned up. */
    ollamac_supervisor_stop(sup, 0);

    if (opts->terminate_existing_first) {
        ollamac_proc_terminate_all_ollama(grace_ms, 0);
    }

    char binary[PATH_MAX];
    if (ollamac_proc_find_binary(opts->binary_path, binary, sizeof(binary)) != 0) {
        if (opts->binary_path && opts->binary_path[0] != '\0') {
            char msg[PATH_MAX + 64];
            snprintf(msg, sizeof(msg), "Ollama binary is not executable: %s", opts->binary_path);
            write_err(err_buf, err_size, msg);
        } else {
            write_err(err_buf, err_size, "Could not locate the Ollama binary on this Mac");
        }
        return -1;
    }

    int pipefd[2] = {-1, -1};
    if (pipe(pipefd) != 0) {
        write_err(err_buf, err_size, strerror(errno));
        return -1;
    }
    fcntl(pipefd[0], F_SETFD, FD_CLOEXEC);

    /* Build argv: [binary, args..., NULL] or [binary, "serve", NULL] */
    size_t arg_count = 0;
    if (opts->args) {
        while (opts->args[arg_count] != NULL) {
            arg_count++;
        }
    } else {
        arg_count = 1; /* "serve" */
    }

    char **argv = (char **)calloc(arg_count + 2, sizeof(char *));
    if (!argv) {
        close(pipefd[0]);
        close(pipefd[1]);
        write_err(err_buf, err_size, "out of memory");
        return -1;
    }
    argv[0] = binary;
    if (opts->args) {
        for (size_t i = 0; i < arg_count; i++) {
            argv[i + 1] = (char *)opts->args[i];
        }
    } else {
        argv[1] = (char *)"serve";
    }
    argv[arg_count + 1] = NULL;

    char **envp = build_child_env(opts->host, opts->extra_env);
    if (!envp) {
        free(argv);
        close(pipefd[0]);
        close(pipefd[1]);
        write_err(err_buf, err_size, "out of memory building environment");
        return -1;
    }

    posix_spawn_file_actions_t file_actions;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&file_actions);
    posix_spawnattr_init(&attr);

    posix_spawn_file_actions_addopen(&file_actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&file_actions, pipefd[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&file_actions, pipefd[1], STDERR_FILENO);

    short flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT;
    posix_spawnattr_setflags(&attr, flags);
    posix_spawnattr_setpgroup(&attr, 0);

    pid_t child_pid = -1;
    int spawn_rc = posix_spawn(&child_pid, binary, &file_actions, &attr, argv, envp);

    posix_spawn_file_actions_destroy(&file_actions);
    posix_spawnattr_destroy(&attr);
    free(argv);
    free_str_array(envp);
    close(pipefd[1]);

    if (spawn_rc != 0 || child_pid <= 0) {
        close(pipefd[0]);
        write_err(err_buf, err_size, strerror(spawn_rc ? spawn_rc : errno));
        return -1;
    }

    pthread_mutex_lock(&sup->mu);
    sup->server_pid = child_pid;
    sup->server_pgid = child_pid;
    sup->watchdog_pid = -1;
    sup->running = 1;
    sup->last_exit_status = 0;
    sup->kill_grace_ms = grace_ms;
    sup->log_read_fd = pipefd[0];
    sup->log_head = 0;
    sup->log_len = 0;
    snprintf(sup->resolved_binary, sizeof(sup->resolved_binary), "%s", binary);

    if (pthread_create(&sup->log_thread, NULL, log_reader_main, sup) == 0) {
        sup->log_thread_active = 1;
    } else {
        close(pipefd[0]);
        sup->log_read_fd = -1;
    }
    pthread_mutex_unlock(&sup->mu);

    /* Spawn optional kqueue watchdog in its own process group. */
    if (opts->watchdog_path && opts->watchdog_path[0] != '\0' && access(opts->watchdog_path, X_OK) == 0) {
        char parent_str[32];
        char pgid_str[32];
        char grace_str[32];
        const char *sweep_str = opts->terminate_existing_first ? "1" : "0";
        snprintf(parent_str, sizeof(parent_str), "%d", (int)getpid());
        snprintf(pgid_str, sizeof(pgid_str), "%d", (int)child_pid);
        snprintf(grace_str, sizeof(grace_str), "%d", grace_ms);

        char *w_argv[] = {
            (char *)opts->watchdog_path,
            (char *)"--parent-pid", parent_str,
            (char *)"--pgid", pgid_str,
            (char *)"--grace-ms", grace_str,
            (char *)"--sweep-ollama", (char *)sweep_str,
            NULL
        };

        posix_spawn_file_actions_t w_actions;
        posix_spawnattr_t w_attr;
        posix_spawn_file_actions_init(&w_actions);
        posix_spawnattr_init(&w_attr);
        posix_spawn_file_actions_addopen(&w_actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
        posix_spawn_file_actions_addopen(&w_actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
        posix_spawn_file_actions_addopen(&w_actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
        posix_spawnattr_setflags(&w_attr, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT);
        posix_spawnattr_setpgroup(&w_attr, 0);

        pid_t wpid = -1;
        if (posix_spawn(&wpid, opts->watchdog_path, &w_actions, &w_attr, w_argv, environ) == 0 && wpid > 0) {
            pthread_mutex_lock(&sup->mu);
            sup->watchdog_pid = wpid;
            pthread_mutex_unlock(&sup->mu);
        }

        posix_spawn_file_actions_destroy(&w_actions);
        posix_spawnattr_destroy(&w_attr);
    }

    return 0;
}

int ollamac_supervisor_stop(ollamac_supervisor_t *sup, int sweep_all_ollama) {
    if (!sup) {
        return -1;
    }

    pthread_mutex_lock(&sup->mu);
    stop_watchdog_locked(sup);
    pid_t pid = sup->server_pid;
    pid_t pgid = sup->server_pgid;
    int grace_ms = sup->kill_grace_ms > 0 ? sup->kill_grace_ms : OLLAMAC_DEFAULT_GRACE_MS;
    int has_thread = sup->log_thread_active;
    pthread_t thread = sup->log_thread;
    sup->server_pid = -1;
    sup->server_pgid = -1;
    sup->running = 0;
    sup->log_thread_active = 0;
    pthread_mutex_unlock(&sup->mu);

    int pg_rc = 0;
    if (pgid > 1) {
        pg_rc = ollamac_proc_terminate_pgid(pgid, grace_ms);
    }
    if (pid > 0) {
        int status = 0;
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == 0) {
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
        }
        if (WIFEXITED(status)) {
            pthread_mutex_lock(&sup->mu);
            sup->last_exit_status = WEXITSTATUS(status);
            pthread_mutex_unlock(&sup->mu);
        } else if (WIFSIGNALED(status)) {
            pthread_mutex_lock(&sup->mu);
            sup->last_exit_status = 128 + WTERMSIG(status);
            pthread_mutex_unlock(&sup->mu);
        }
    }

    if (sweep_all_ollama != 0) {
        if (ollamac_proc_terminate_all_ollama(grace_ms, 0) != 0) {
            pg_rc = -1;
        }
    }

    /* Close pipe read FD after child group is dead so reader thread hits EOF or EBADF and exits cleanly. */
    pthread_mutex_lock(&sup->mu);
    int fd = sup->log_read_fd;
    sup->log_read_fd = -1;
    pthread_mutex_unlock(&sup->mu);

    if (fd >= 0) {
        close(fd);
    }
    if (has_thread) {
        pthread_join(thread, NULL);
    }

    return pg_rc;
}

int ollamac_supervisor_is_running(ollamac_supervisor_t *sup) {
    if (!sup) {
        return 0;
    }
    pthread_mutex_lock(&sup->mu);
    refresh_child_status_locked(sup);
    int running = sup->running;
    pthread_mutex_unlock(&sup->mu);
    return running;
}

pid_t ollamac_supervisor_pid(ollamac_supervisor_t *sup) {
    if (!sup) {
        return -1;
    }
    pthread_mutex_lock(&sup->mu);
    pid_t pid = sup->server_pid;
    pthread_mutex_unlock(&sup->mu);
    return pid;
}

pid_t ollamac_supervisor_watchdog_pid(ollamac_supervisor_t *sup) {
    if (!sup) {
        return -1;
    }
    pthread_mutex_lock(&sup->mu);
    pid_t pid = sup->watchdog_pid;
    pthread_mutex_unlock(&sup->mu);
    return pid;
}

int ollamac_supervisor_last_exit_status(ollamac_supervisor_t *sup) {
    if (!sup) {
        return -1;
    }
    pthread_mutex_lock(&sup->mu);
    refresh_child_status_locked(sup);
    int status = sup->last_exit_status;
    pthread_mutex_unlock(&sup->mu);
    return status;
}

int ollamac_supervisor_resolved_binary(ollamac_supervisor_t *sup, char *out_buf, size_t out_size) {
    if (!sup || !out_buf || out_size == 0) {
        return -1;
    }
    pthread_mutex_lock(&sup->mu);
    if (sup->resolved_binary[0] == '\0') {
        pthread_mutex_unlock(&sup->mu);
        out_buf[0] = '\0';
        return -1;
    }
    snprintf(out_buf, out_size, "%s", sup->resolved_binary);
    pthread_mutex_unlock(&sup->mu);
    return 0;
}

size_t ollamac_supervisor_copy_logs(ollamac_supervisor_t *sup, char *out_buf, size_t out_size) {
    if (!sup || !out_buf || out_size == 0) {
        return 0;
    }
    pthread_mutex_lock(&sup->mu);
    size_t available = sup->log_len;
    size_t to_copy = available < (out_size - 1) ? available : (out_size - 1);
    size_t skip = available - to_copy;
    for (size_t i = 0; i < to_copy; i++) {
        size_t idx = (sup->log_head + skip + i) % OLLAMAC_LOG_CAP;
        out_buf[i] = sup->log_ring[idx];
    }
    out_buf[to_copy] = '\0';
    pthread_mutex_unlock(&sup->mu);
    return to_copy;
}

static void set_fd_cloexec_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
    int fd_flags = fcntl(fd, F_GETFD, 0);
    if (fd_flags >= 0) {
        fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
    }
}

int ollamac_proc_spawn_pgid(
    const char *shell_path,
    const char *command,
    const char *cwd,
    const char *const *envp,
    pid_t *out_pid,
    int *out_stdout_fd,
    int *out_stderr_fd
) {
    if (!shell_path || shell_path[0] == '\0' || !command || !out_pid || !out_stdout_fd || !out_stderr_fd) {
        return -1;
    }
    *out_pid = -1;
    *out_stdout_fd = -1;
    *out_stderr_fd = -1;

    int out_pipe[2] = {-1, -1};
    int err_pipe[2] = {-1, -1};
    int devnull = -1;

    if (pipe(out_pipe) != 0) {
        return -1;
    }
    if (pipe(err_pipe) != 0) {
        close(out_pipe[0]);
        close(out_pipe[1]);
        return -1;
    }
    devnull = open("/dev/null", O_RDONLY);

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    if (posix_spawn_file_actions_init(&actions) != 0) {
        if (devnull >= 0) close(devnull);
        close(out_pipe[0]); close(out_pipe[1]);
        close(err_pipe[0]); close(err_pipe[1]);
        return -1;
    }
    if (posix_spawnattr_init(&attr) != 0) {
        posix_spawn_file_actions_destroy(&actions);
        if (devnull >= 0) close(devnull);
        close(out_pipe[0]); close(out_pipe[1]);
        close(err_pipe[0]); close(err_pipe[1]);
        return -1;
    }

    if (devnull >= 0) {
        posix_spawn_file_actions_adddup2(&actions, devnull, STDIN_FILENO);
        if (devnull > STDERR_FILENO) {
            posix_spawn_file_actions_addclose(&actions, devnull);
        }
    }
    posix_spawn_file_actions_adddup2(&actions, out_pipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, err_pipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, out_pipe[0]);
    posix_spawn_file_actions_addclose(&actions, out_pipe[1]);
    posix_spawn_file_actions_addclose(&actions, err_pipe[0]);
    posix_spawn_file_actions_addclose(&actions, err_pipe[1]);

    if (cwd && cwd[0] != '\0') {
        posix_spawn_file_actions_addchdir_np(&actions, cwd);
    }

    short sflags = POSIX_SPAWN_SETPGROUP;
    posix_spawnattr_setflags(&attr, sflags);
    posix_spawnattr_setpgroup(&attr, 0);

    char *argv[] = {(char *)shell_path, (char *)"-c", (char *)command, NULL};
    char *const *chosen_env = envp ? (char *const *)envp : environ;

    pid_t pid = -1;
    int rc = posix_spawn(&pid, shell_path, &actions, &attr, argv, chosen_env);

    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    if (devnull >= 0) {
        close(devnull);
    }
    close(out_pipe[1]);
    close(err_pipe[1]);

    if (rc != 0 || pid <= 0) {
        close(out_pipe[0]);
        close(err_pipe[0]);
        return -1;
    }

    set_fd_cloexec_nonblock(out_pipe[0]);
    set_fd_cloexec_nonblock(err_pipe[0]);
    *out_pid = pid;
    *out_stdout_fd = out_pipe[0];
    *out_stderr_fd = err_pipe[0];
    return 0;
}

int ollamac_proc_spawn_pty(
    const char *shell_path,
    const char *cwd,
    const char *const *envp,
    int rows,
    int cols,
    pid_t *out_pid,
    int *out_master_fd
) {
    if (!shell_path || shell_path[0] == '\0' || !out_pid || !out_master_fd) {
        return -1;
    }
    *out_pid = -1;
    *out_master_fd = -1;

    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)(rows > 0 ? rows : 24);
    ws.ws_col = (unsigned short)(cols > 0 ? cols : 80);

    int master_fd = -1;
    int slave_fd = -1;
    if (openpty(&master_fd, &slave_fd, NULL, NULL, &ws) != 0) {
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(master_fd);
        close(slave_fd);
        return -1;
    }

    if (pid == 0) {
        /* Async-signal-safe setup only before execve. */
        close(master_fd);
        setsid();
        ioctl(slave_fd, TIOCSCTTY, 0);
        dup2(slave_fd, STDIN_FILENO);
        dup2(slave_fd, STDOUT_FILENO);
        dup2(slave_fd, STDERR_FILENO);
        if (slave_fd > STDERR_FILENO) {
            close(slave_fd);
        }
        if (cwd && cwd[0] != '\0') {
            if (chdir(cwd) != 0) {
                /* Keep inherited cwd if target cannot be entered. */
            }
        }
        char *argv[] = {(char *)shell_path, (char *)"-l", NULL};
        char *const *chosen_env = envp ? (char *const *)envp : environ;
        execve(shell_path, argv, chosen_env);
        _exit(127);
    }

    close(slave_fd);
    set_fd_cloexec_nonblock(master_fd);
    *out_pid = pid;
    *out_master_fd = master_fd;
    return 0;
}

int ollamac_proc_pty_resize(int master_fd, int rows, int cols) {
    if (master_fd < 0 || rows <= 0 || cols <= 0) {
        return -1;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    return ioctl(master_fd, TIOCSWINSZ, &ws) == 0 ? 0 : -1;
}

int ollamac_proc_wait_pid_noblock(pid_t pid, int *out_exit_code) {
    if (pid <= 0) {
        return -1;
    }
    int status = 0;
    pid_t res = waitpid(pid, &status, WNOHANG);
    if (res == 0) {
        return 0;
    }
    if (res < 0) {
        return -1;
    }
    if (out_exit_code) {
        if (WIFEXITED(status)) {
            *out_exit_code = WEXITSTATUS(status);
        } else if (WIFSIGNALED(status)) {
            *out_exit_code = 128 + WTERMSIG(status);
        } else {
            *out_exit_code = status;
        }
    }
    return 1;
}
