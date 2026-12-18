#ifndef COLLAMA_PROC_H
#define COLLAMA_PROC_H

#include <stddef.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the ABI version of the COllamaProc C supervisor module.
int ollamac_proc_abi_version(void);

/// Locates an executable `ollama` binary, honoring `override_path` if valid.
/// Returns 0 on success and writes a NUL-terminated path into `out_path`, or -1 if not found.
int ollamac_proc_find_binary(const char *override_path, char *out_path, size_t out_size);

/// Counts currently active (non-zombie) Ollama processes on the system.
int ollamac_proc_count_running_ollama(void);

/// Returns 1 if `pid` is alive and not a zombie, 0 otherwise.
int ollamac_proc_pid_is_alive(pid_t pid);

/// Terminates an entire process group (`-pgid`) with SIGTERM, waiting up to `grace_ms`,
/// then escalates to SIGKILL. Returns 0 when no process in the group remains, or -1 on error.
int ollamac_proc_terminate_pgid(pid_t pgid, int grace_ms);

/// Spawns `shell_path -c command` in its own new POSIX process group (`pgid == pid`).
/// Captures stdout and stderr into non-blocking, close-on-exec pipe fds returned to the caller.
/// Returns 0 on success, or -1 on error.
int ollamac_proc_spawn_pgid(
    const char *shell_path,
    const char *command,
    const char *cwd,
    const char *const *envp,
    pid_t *out_pid,
    int *out_stdout_fd,
    int *out_stderr_fd
);

/// Spawns an interactive login shell attached to a new pseudo-terminal (`pgid == pid`).
/// Returns 0 on success and populates `out_pid` and non-blocking `out_master_fd`, or -1 on error.
int ollamac_proc_spawn_pty(
    const char *shell_path,
    const char *cwd,
    const char *const *envp,
    int rows,
    int cols,
    pid_t *out_pid,
    int *out_master_fd
);

/// Updates the window size of a PTY master fd via TIOCSWINSZ.
int ollamac_proc_pty_resize(int master_fd, int rows, int cols);

/// Non-blocking waitpid check. Returns 1 if exited (storing normalized exit code in `out_exit_code`),
/// 0 if still running, or -1 on error.
int ollamac_proc_wait_pid_noblock(pid_t pid, int *out_exit_code);

/// Terminates all matched Ollama processes (excluding `exclude_pid` if > 0) with SIGTERM
/// up to `grace_ms`, then SIGKILL. Returns 0 when zero remain, or -1 if any remain.
int ollamac_proc_terminate_all_ollama(int grace_ms, pid_t exclude_pid);

typedef struct ollamac_supervisor ollamac_supervisor_t;

typedef struct {
    const char *binary_path;       /* NULL/empty => auto-discover ollama */
    const char *watchdog_path;     /* NULL/empty => skip watchdog */
    const char *host;              /* NULL/empty => "127.0.0.1:11434" */
    const char *const *args;       /* NULL => default ["serve"] (NULL-terminated argv after argv[0]) */
    const char *const *extra_env;  /* NULL or NULL-terminated array of "KEY=VALUE" strings */
    int terminate_existing_first;  /* 1 => terminate any pre-existing Ollama before launch */
    int kill_grace_ms;             /* <= 0 => default 2000ms */
} ollamac_start_options_t;

ollamac_supervisor_t *ollamac_supervisor_create(void);
void ollamac_supervisor_destroy(ollamac_supervisor_t *sup);

/// Starts the supervised process (and optional watchdog).
/// Returns 0 on success, or -1 on failure (with diagnostic message written to `err_buf`).
int ollamac_supervisor_start(
    ollamac_supervisor_t *sup,
    const ollamac_start_options_t *opts,
    char *err_buf,
    size_t err_size
);

/// Stops the supervised process group (and watchdog). If `sweep_all_ollama` != 0,
/// also sweeps any remaining Ollama processes on the system.
int ollamac_supervisor_stop(ollamac_supervisor_t *sup, int sweep_all_ollama);

/// Returns 1 if the supervised process is currently alive, 0 otherwise.
int ollamac_supervisor_is_running(ollamac_supervisor_t *sup);

pid_t ollamac_supervisor_pid(ollamac_supervisor_t *sup);
pid_t ollamac_supervisor_watchdog_pid(ollamac_supervisor_t *sup);
int ollamac_supervisor_last_exit_status(ollamac_supervisor_t *sup);

/// Copies the resolved binary path into `out_buf`. Returns 0 on success, -1 if unavailable.
int ollamac_supervisor_resolved_binary(ollamac_supervisor_t *sup, char *out_buf, size_t out_size);

/// Copies up to `out_size - 1` bytes of the recent stdout/stderr ring buffer into `out_buf`.
/// Returns the number of bytes written (excluding the NUL terminator).
size_t ollamac_supervisor_copy_logs(ollamac_supervisor_t *sup, char *out_buf, size_t out_size);

#ifdef __cplusplus
}
#endif

#endif /* COLLAMA_PROC_H */
