/* Windows completion observer. No WL array access occurs on this thread. */
#include "WolframIOLibraryFunctions.h"
#include <stdatomic.h>
static WolframIOLibrary_Functions notify_io;
typedef struct {
    mint task;
    _Atomic uint64_t job, last_reply;
    _Atomic int dead_pid, stopping;
    HANDLE thread, process, stop, rearm, pipe;
    OVERLAPPED read;
    CRITICAL_SECTION lock;
    int initialized, pending;
    DWORD pid;
    LLinkReply reply;
} LLinkNotify;
#define LLINK_NOTIFY_INIT {0}

static void notify_emit(LLinkNotify *n, char *event, uint64_t job, int status, int code, uint64_t length)
{
    if (!n->task || atomic_load(&n->stopping) || !notify_io->asynchronousTaskAliveQ(n->task)) return;
    DataStore data = notify_io->createDataStore();
    if (!data) return;
    notify_io->DataStore_addInteger(data, (mint)job);
    notify_io->DataStore_addInteger(data, status);
    notify_io->DataStore_addInteger(data, code);
    notify_io->DataStore_addInteger(data, (mint)length);
    notify_io->raiseAsyncEvent(n->task, event, data);
}
static void notify_completed(LLinkNotify *n, const LLinkReply *message)
{
    uint64_t previous = atomic_load(&n->last_reply);
    while (message->request_id > previous) {
        if (atomic_compare_exchange_weak(&n->last_reply, &previous, message->request_id)) {
            notify_emit(n, "Completed", message->request_id, LLINK_DONE, message->result, message->output_length);
            break;
        }
    }
}
static void notify_exited(LLinkNotify *n, int pid, uint64_t job, int status, int code)
{
    if (atomic_exchange(&n->dead_pid, pid) != pid)
        notify_emit(n, status == LLINK_CRASHED ? "Crashed" : "Exited", job, status, code, 0);
}
/* A protected copy of the small control reply, never of the payload. */
static int read_reply(LLinkNotify *n, LLinkReply *reply)
{
    DWORD size = 0;
    int ready = 0;
    EnterCriticalSection(&n->lock);
    if (n->pending) {
        if (GetOverlappedResult(n->pipe, &n->read, &size, FALSE)) {
            if (size == sizeof(*reply)) { *reply = n->reply; ready = 1; }
            else ready = -1;
        } else if (GetLastError() != ERROR_IO_INCOMPLETE) ready = -1;
    }
    LeaveCriticalSection(&n->lock);
    return ready;
}
static DWORD WINAPI notify_run(void *opaque)
{
    LLinkNotify *n = opaque;
    int delivered = 0;
    for (;;) {
        HANDLE events[3] = {n->stop, n->process, delivered ? n->rearm : n->read.hEvent};
        DWORD which = WaitForMultipleObjects(3, events, FALSE, INFINITE);
        if (which == WAIT_OBJECT_0 || which == WAIT_FAILED) break;
        if (which == WAIT_OBJECT_0 + 1) {
            DWORD code = 0; GetExitCodeProcess(n->process, &code);
            notify_exited(n, (int)n->pid, atomic_load(&n->job),
                          code >= 0x80000000u ? LLINK_CRASHED : LLINK_EXITED, (int)code);
            break;
        }
        if (delivered) { delivered = 0; continue; }
        LLinkReply reply;
        if (read_reply(n, &reply) == 1 && reply.magic == LLINK_MAGIC && reply.request_id)
            notify_completed(n, &reply);
        delivered = 1;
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
    CloseHandle(n->read.hEvent); CloseHandle(n->stop); CloseHandle(n->rearm);
    DeleteCriticalSection(&n->lock);
    n->initialized = n->pending = 0;
    n->read = (OVERLAPPED){0}; n->stop = n->rearm = n->pipe = NULL;
}
static int notify_prepare(LLinkNotify *n, HANDLE pipe)
{
    InitializeCriticalSection(&n->lock); n->initialized = 1; n->pipe = pipe;
    n->read.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    n->stop = CreateEventW(NULL, TRUE, FALSE, NULL);
    n->rearm = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!n->read.hEvent || !n->stop || !n->rearm) { notify_dispose_io(n); return -1; }
    return 0;
}
static int arm_reply(LLinkNotify *n)
{
    int err = 0;
    EnterCriticalSection(&n->lock);
    ResetEvent(n->read.hEvent);
    memset(&n->reply, 0, sizeof(n->reply));
    DWORD size;
    if (!ReadFile(n->pipe, &n->reply, sizeof(n->reply), &size, &n->read) && GetLastError() != ERROR_IO_PENDING)
        err = -1;
    n->pending = !err;
    LeaveCriticalSection(&n->lock);
    SetEvent(n->rearm);
    return err;
}
static int notify_start(LLinkNotify *n, int pid, HANDLE pipe)
{
    (void)pipe;
    notify_stop(n);
    if (!n->task) return 0;
    n->pid = (DWORD)pid;
    n->process = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, n->pid);
    if (!n->process) return -1;
    ResetEvent(n->stop); ResetEvent(n->rearm);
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
