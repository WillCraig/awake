#define _GNU_SOURCE

#include "awake_platform.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/un.h>
#endif

double awake_monotonic_seconds(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

int awake_peer_credential(int fd, uint32_t *uid, int32_t *pid) {
    if (uid == NULL || pid == NULL) {
        return -1;
    }
#if defined(__APPLE__)
    uid_t euid = 0;
    gid_t egid = 0;
    if (getpeereid(fd, &euid, &egid) != 0) {
        return -1;
    }
    pid_t peer = 0;
    socklen_t len = (socklen_t)sizeof(peer);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &len) != 0) {
        return -1;
    }
    *uid = (uint32_t)euid;
    *pid = (int32_t)peer;
    return 0;
#elif defined(__linux__)
    struct ucred cred;
    memset(&cred, 0, sizeof(cred));
    socklen_t len = (socklen_t)sizeof(cred);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) {
        return -1;
    }
    *uid = (uint32_t)cred.uid;
    *pid = (int32_t)cred.pid;
    return 0;
#else
    (void)fd;
    return -1;
#endif
}

int awake_proc_lookup(
    int32_t pid,
    int *alive,
    int64_t *start_sec,
    int64_t *start_usec,
    char *path,
    int path_len
) {
    if (alive == NULL || start_sec == NULL || start_usec == NULL || path == NULL || path_len <= 0) {
        return -1;
    }
    path[0] = 0;
    *alive = 0;
    *start_sec = 0;
    *start_usec = 0;
    if (pid <= 0) {
        return -1;
    }
#if defined(__APPLE__)
    struct proc_bsdinfo info;
    memset(&info, 0, sizeof(info));
    int n = proc_pidinfo((int)pid, PROC_PIDTBSDINFO, 0, &info, (int)sizeof(info));
    if (n != (int)sizeof(info)) {
        return 0;
    }
    *alive = 1;
    *start_sec = (int64_t)info.pbi_start_tvsec;
    *start_usec = (int64_t)info.pbi_start_tvusec;
    int rc = proc_pidpath((int)pid, path, (uint32_t)path_len);
    if (rc <= 0) {
        path[0] = 0;
    }
    return 0;
#elif defined(__linux__)
    char linkbuf[64];
    snprintf(linkbuf, sizeof(linkbuf), "/proc/%d/exe", pid);
    ssize_t n = readlink(linkbuf, path, (size_t)path_len - 1);
    if (n < 0) {
        return 0;
    }
    path[n] = 0;
    *alive = 1;

    char statpath[64];
    snprintf(statpath, sizeof(statpath), "/proc/%d/stat", pid);
    FILE *file = fopen(statpath, "r");
    if (file != NULL) {
        char line[4096];
        if (fgets(line, (int)sizeof(line), file) != NULL) {
            char *rparen = strrchr(line, ')');
            if (rparen != NULL) {
                int field = 2;
                char *save = NULL;
                char *tok = strtok_r(rparen + 1, " ", &save);
                while (tok != NULL) {
                    field++;
                    if (field == 22) {
                        *start_sec = (int64_t)strtoll(tok, NULL, 10);
                        *start_usec = 0;
                        break;
                    }
                    tok = strtok_r(NULL, " ", &save);
                }
            }
        }
        fclose(file);
    }
    return 0;
#else
    return -1;
#endif
}

int awake_stat(
    const char *path,
    int *exists,
    int *readable,
    int *is_dir,
    int64_t *size,
    int64_t *mtime_sec,
    int64_t *mtime_nsec
) {
    if (path == NULL || exists == NULL || readable == NULL || is_dir == NULL || size == NULL || mtime_sec == NULL || mtime_nsec == NULL) {
        return -1;
    }
    *exists = 0;
    *readable = 1;
    *is_dir = 0;
    *size = 0;
    *mtime_sec = 0;
    *mtime_nsec = 0;

    struct stat st;
    if (stat(path, &st) != 0) {
        if (errno == EACCES || errno == EPERM) {
            *exists = 1;
            *readable = 0;
        } else {
            *exists = 0;
            *readable = 1;
        }
        return -1;
    }
    *exists = 1;
    *readable = 1;
    *is_dir = S_ISDIR(st.st_mode) ? 1 : 0;
    *size = (int64_t)st.st_size;
#if defined(__APPLE__)
    *mtime_sec = (int64_t)st.st_mtimespec.tv_sec;
    *mtime_nsec = (int64_t)st.st_mtimespec.tv_nsec;
#else
    *mtime_sec = (int64_t)st.st_mtim.tv_sec;
    *mtime_nsec = (int64_t)st.st_mtim.tv_nsec;
#endif
    return 0;
}

char *awake_realpath(const char *path) {
    if (path == NULL) {
        return NULL;
    }
    return realpath(path, NULL);
}

int awake_mode_bits(const char *path) {
    struct stat st;
    if (path == NULL || stat(path, &st) != 0) {
        return -1;
    }
    return (int)(st.st_mode & 0777);
}

void awake_ignore_sigpipe(void) {
    signal(SIGPIPE, SIG_IGN);
}

void awake_ignore_signal(int32_t signo) {
    signal((int)signo, SIG_IGN);
}
