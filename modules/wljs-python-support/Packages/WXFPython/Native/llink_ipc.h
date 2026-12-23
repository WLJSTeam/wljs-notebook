#ifndef LLINK_IPC_H
#define LLINK_IPC_H
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif
#include <errno.h>
#include <stdint.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_vm.h>
#endif
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
/* One reader waits for commands. Python serializes all writers, including
 * timer threads, so each direction can reuse its own completion event. */
typedef struct { HANDLE pipe, read_event, write_event; } llink_channel;
#else
#include <sys/socket.h>
#include <unistd.h>
typedef int llink_channel;
#endif

#define LLINK_FD 3
#define LLINK_MAGIC 0x4c4c4934u
#define LLINK_EVENT_MAGIC 0x45565434u
/* First aligned word of the input mapping holds the cancelled native ID.
 * Only the host writes it. A delayed wakeup cannot interrupt the next job. */
#define LLINK_HEADER 8u
/* Command results use shared memory. Event headers precede a separate WXF body. */
typedef struct { uint32_t magic, operation; uint64_t value, request_id; } LLinkCommand;
typedef struct { uint32_t magic; int32_t result; uint64_t request_id, output_length; } LLinkReply;
enum { LLINK_WXF = 6 };
enum { LLINK_READY = 0, LLINK_BUSY = 1, LLINK_DONE = 2,
       LLINK_EXITED = 3, LLINK_CRASHED = 4, LLINK_STOPPED = 5 };
static inline int llink_send(llink_channel fd, const void *buf, size_t size)
{
    const char *p = buf;
    while (size) {
#ifdef _WIN32
        DWORD n;
        OVERLAPPED op = {.hEvent = fd.write_event};
        if (!WriteFile(fd.pipe, p, (DWORD)(size > MAXDWORD ? MAXDWORD : size), NULL, &op) &&
            GetLastError() != ERROR_IO_PENDING) return -1;
        if (!GetOverlappedResult(fd.pipe, &op, &n, TRUE)) return -1;
#else
        ssize_t n = send(fd, p, size,
#ifdef __linux__
                         MSG_NOSIGNAL
#else
                         0
#endif
        );
        if (n < 0 && errno == EINTR) continue;
#endif
        if (n <= 0) return -1;
        p += n; size -= (size_t)n;
    }
    return 0;
}
static inline int llink_receive(llink_channel fd, void *buf, size_t size)
{
    char *p = buf;
    while (size) {
#ifdef _WIN32
        DWORD n;
        OVERLAPPED op = {.hEvent = fd.read_event};
        if (!ReadFile(fd.pipe, p, (DWORD)(size > MAXDWORD ? MAXDWORD : size), NULL, &op) &&
            GetLastError() != ERROR_IO_PENDING) return -1;
        if (!GetOverlappedResult(fd.pipe, &op, &n, TRUE)) return -1;
#else
        ssize_t n = read(fd, p, size);
        if (n < 0 && errno == EINTR) continue;
#endif
        if (n <= 0) return -1;
        p += n; size -= (size_t)n;
    }
    return 0;
}
#endif
