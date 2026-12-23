/* Overlapped reads remain armed while Python is running or idle. */
#include "WolframIOLibraryFunctions.h"
#include <stdatomic.h>
static WolframIOLibrary_Functions notify_io;
#include "llink_events.h"
typedef struct {
    LLinkReader reader;
    mint task;
    _Atomic uint64_t job;
    _Atomic int dead_pid, stopping;
    HANDLE thread, process, stop, pipe;
    OVERLAPPED read;
    CRITICAL_SECTION lock;
    int initialized, pending;
    DWORD pid;
} LLinkNotify;
#define LLINK_NOTIFY_INIT {0}

static void notify_exited(LLinkNotify *n, int pid, uint64_t job, int status, int code)
{
    if (atomic_exchange(&n->dead_pid, pid) != pid && !atomic_load(&n->stopping))
        notify_status(n->task, status == LLINK_CRASHED ? "Crashed" : "Exited", job, status, code, 0);
}
/* Byte-mode pipes can complete any prefix of a header or body. Keep each
 * destination alive until its overlapped read completes or is cancelled. */
static int arm_reply(LLinkNotify *n)
{
    void *buffer;
    size_t length = read_buffer(&n->reader, &buffer);
    DWORD size;
    ResetEvent(n->read.hEvent);
    n->pending = ReadFile(n->pipe, buffer, (DWORD)(length > MAXDWORD ? MAXDWORD : length), &size, &n->read)
                 || GetLastError() == ERROR_IO_PENDING;
    if (!n->pending) SetEvent(n->read.hEvent);
    return n->pending ? 0 : -1;
}

static int read_reply(LLinkNotify *n, LLinkReply *reply)
{
    LLinkReader *r = &n->reader;
    DWORD size;
    int ready = 0;
    EnterCriticalSection(&n->lock);
    if (!(reply && r->has_reply)) {
        if (!n->pending) ready = -1;
        else if (GetOverlappedResult(n->pipe, &n->read, &size, FALSE)) {
            n->pending = 0;
            if (!size || consume_bytes(r, size, n->task) || arm_reply(n)) ready = -1;
        } else if (GetLastError() != ERROR_IO_INCOMPLETE) ready = -1;
    }
    if (reply && r->has_reply) {
        *reply = r->reply;
        r->has_reply = 0;
        ready = 1;
    }
    LeaveCriticalSection(&n->lock);
    return ready;
}
static DWORD WINAPI notify_run(void *opaque)
{
    LLinkNotify *n = opaque;
    HANDLE events[3] = {n->stop, n->read.hEvent, n->process};
    DWORD count = 3;
    for (;;) {
        DWORD which = WaitForMultipleObjects(count, events, FALSE, INFINITE);
        if (which == WAIT_OBJECT_0 || which == WAIT_FAILED) break;
        if (events[which - WAIT_OBJECT_0] == n->process) {
            DWORD code = 0; GetExitCodeProcess(n->process, &code);
            notify_exited(n, (int)n->pid, atomic_load(&n->job),
                          code >= 0x80000000u ? LLINK_CRASHED : LLINK_EXITED, (int)code);
            break;
        }
        if (read_reply(n, NULL) < 0) {
            events[1] = n->process;
            count = 2;
        }
    }
    return 0;
}
static void notify_stop(LLinkNotify *n)
{
    if (n->thread) {
        atomic_store(&n->stopping, 1); SetEvent(n->stop);
        WaitForSingleObject(n->thread, INFINITE); CloseHandle(n->thread); n->thread = NULL;
    }
    if (n->process) { CloseHandle(n->process); n->process = NULL; }
}
static void notify_dispose_io(LLinkNotify *n)
{
    notify_stop(n);
    if (!n->initialized) return;
    if (n->pending) {
        DWORD size;
        CancelIoEx(n->pipe, &n->read);
        GetOverlappedResult(n->pipe, &n->read, &size, TRUE);
    }
    CloseHandle(n->read.hEvent); CloseHandle(n->stop);
    reset_reader(&n->reader, 0);
    DeleteCriticalSection(&n->lock);
    n->initialized = n->pending = 0;
    n->read = (OVERLAPPED){0}; n->stop = n->pipe = NULL;
}
static int notify_prepare(LLinkNotify *n, HANDLE pipe)
{
    InitializeCriticalSection(&n->lock); n->initialized = 1; n->pipe = pipe;
    n->read.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    n->stop = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!n->read.hEvent || !n->stop) { notify_dispose_io(n); return -1; }
    return 0;
}
static int notify_start(LLinkNotify *n, int pid, HANDLE pipe)
{
    (void)pipe;
    notify_stop(n);
    if (!n->task) return 0;
    n->pid = (DWORD)pid;
    n->process = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, n->pid);
    if (!n->process) return -1;
    ResetEvent(n->stop);
    atomic_store(&n->stopping, 0); atomic_store(&n->dead_pid, 0);
    n->thread = CreateThread(NULL, 0, notify_run, n, 0, NULL);
    if (!n->thread) { notify_stop(n); return -1; }
    return 0;
}
static void notify_release(LLinkNotify *n)
{
    notify_stop(n);
    if (n->task) notify_io->removeAsynchronousTask(n->task);
    n->task = 0;
}
