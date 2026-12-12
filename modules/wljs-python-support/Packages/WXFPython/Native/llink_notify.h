#ifndef LLINK_NOTIFY_H
#define LLINK_NOTIFY_H
/* A notification-only thread: it never reads/writes NumericArrays, evaluates WL,
 * consumes socket replies, or reaps the child. Those remain kernel-thread work. */
#include "WolframIOLibraryFunctions.h"
#include <pthread.h>
#include <stdatomic.h>
#ifdef __linux__
#include <sys/epoll.h>
#include <sys/eventfd.h>
#endif

static WolframIOLibrary_Functions notify_io;
typedef struct {
    mint task;
    _Atomic uint64_t job, last_reply;
    _Atomic int dead_pid, stopping;
    pthread_t thread;
    int running, queue, socket;
#ifdef __linux__
    int wake, pidfd;
    pid_t pid;
#endif
} LLinkNotify;
#ifdef __linux__
#define LLINK_NOTIFY_INIT {.queue = -1, .socket = -1, .wake = -1, .pidfd = -1}
#else
#define LLINK_NOTIFY_INIT {.queue = -1, .socket = -1}
#endif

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
/* Both the observer and kernel-thread polling path publish through these
 * gates: polling cannot steal a notification or cause duplicate delivery. */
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
static void notify_exited(LLinkNotify *n, pid_t pid, uint64_t job, int status, int code)
{
    if (atomic_exchange(&n->dead_pid, (int)pid) != (int)pid)
        notify_emit(n, status == LLINK_CRASHED ? "Crashed" : "Exited", job, status, code, 0);
}
#ifdef __APPLE__
static void *notify_run(void *unused)
{
    LLinkNotify *n = unused;
    while (!atomic_load(&n->stopping)) {
        struct kevent event;
        int count = kevent(n->queue, NULL, 0, &event, 1, NULL);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0 || atomic_load(&n->stopping)) break;
        if (event.filter == EVFILT_PROC) {
            int status = (int)event.data;
            int crashed = WIFSIGNALED(status);
            notify_exited(n, (pid_t)event.ident, atomic_load(&n->job),
                          crashed ? LLINK_CRASHED : LLINK_EXITED,
                          crashed ? WTERMSIG(status) : WEXITSTATUS(status));
            break;
        }
        if (event.filter == EVFILT_READ) {
            LLinkReply message;
            ssize_t count = recv(n->socket, &message, sizeof(message), MSG_PEEK | MSG_DONTWAIT);
            if (count == sizeof(message) && message.magic == LLINK_MAGIC &&
                message.request_id)
                notify_completed(n, &message);
            /* EV_CLEAR waits for new socket activity even while the reply is
             * unread. EOF is handled by NOTE_EXIT with its actual signal/code. */
        }
    }
    return NULL;
}
static void notify_stop(LLinkNotify *n)
{
    if (n->running) {
        atomic_store(&n->stopping, 1);
        struct kevent event;
        EV_SET(&event, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
        (void)kevent(n->queue, &event, 1, NULL, 0, NULL);
        pthread_join(n->thread, NULL);
        n->running = 0;
    }
    if (n->queue >= 0) close(n->queue);
    if (n->socket >= 0) close(n->socket);
    n->queue = n->socket = -1;
}
static int notify_start(LLinkNotify *n, pid_t pid, int socket)
{
    notify_stop(n);
    if (!n->task) return 0;
    n->queue = kqueue();
    n->socket = fcntl(socket, F_DUPFD_CLOEXEC, 10);
    if (n->queue < 0 || n->socket < 0) { notify_stop(n); return -1; }
    struct kevent events[3];
    EV_SET(&events[0], n->socket, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, NULL);
    EV_SET(&events[1], pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT | NOTE_EXITSTATUS, 0, NULL);
    EV_SET(&events[2], 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
    if (kevent(n->queue, events, 3, NULL, 0, NULL) < 0) { notify_stop(n); return -1; }
    atomic_store(&n->stopping, 0);
    atomic_store(&n->dead_pid, 0);
    if (pthread_create(&n->thread, NULL, notify_run, n)) { notify_stop(n); return -1; }
    n->running = 1;
    return 0;
}
#else
#include "llink_linux_notify.h"
#endif
static void notify_release(LLinkNotify *n)
{
    notify_stop(n);
    if (n->task) notify_io->removeAsynchronousTask(n->task);
    n->task = 0;
}
#endif
