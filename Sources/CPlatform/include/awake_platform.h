#ifndef AWAKE_PLATFORM_H
#define AWAKE_PLATFORM_H

#include <stdint.h>

double awake_monotonic_seconds(void);

/* 0 on success. uid and pid are the peer of a Unix-domain socket. */
int awake_peer_credential(int fd, uint32_t *uid, int32_t *pid);

/* 0 on success. alive is 1 when the pid is live. path is NUL-terminated. */
int awake_proc_lookup(
    int32_t pid,
    int *alive,
    int64_t *start_sec,
    int64_t *start_usec,
    char *path,
    int path_len);

/*
 * 0 when stat succeeded. On failure, exists/readable still describe errno:
 * ENOENT → exists 0, readable 1; EACCES/EPERM → exists 1, readable 0.
 */
int awake_stat(
    const char *path,
    int *exists,
    int *readable,
    int *is_dir,
    int64_t *size,
    int64_t *mtime_sec,
    int64_t *mtime_nsec);

/* malloc'd canonical path, or NULL. Caller frees. */
char *awake_realpath(const char *path);

/* st_mode & 0777, or -1 if the path cannot be stat'd. */
int awake_mode_bits(const char *path);

void awake_ignore_sigpipe(void);

/* SIG_IGN for one signal, so a dispatch signal source can observe it. */
void awake_ignore_signal(int32_t signo);

#endif
