#ifndef LLINK_NOTIFY_H
#define LLINK_NOTIFY_H
/* The observer reads control frames and event bytes. The kernel thread owns
 * the shared command/result buffers and reaps the child. */
#include "WolframIOLibraryFunctions.h"
#include <pthread.h>
#include <stdatomic.h>
#ifdef __linux__
#include <sys/epoll.h>
#include <sys/eventfd.h>
#endif

static WolframIOLibrary_Functions notify_io;
#include "llink_events.h"
typedef struct {
    LLinkReader reader;
    mint task;
    _Atomic uint64_t job;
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

static void notify_exited(LLinkNotify *n, pid_t pid, uint64_t job, int status, int code)
{
    if (atomic_exchange(&n->dead_pid, (int)pid) != (int)pid && !atomic_load(&n->stopping))
        notify_status(n->task, status == LLINK_CRASHED ? "Crashed" : "Exited", job, status, code, 0);
}
static pthread_mutex_t reader_lock = PTHREAD_MUTEX_INITIALIZER;
enum { READ_ERROR = -2, READ_EOF = -1, READ_WAIT, READ_PROGRESS, READ_REPLY };

static int read_frame(LLinkNotify *n, int fd, LLinkReply *reply)
{
    LLinkReader *r = &n->reader;
    int result = READ_WAIT;
    pthread_mutex_lock(&reader_lock);
    if (r->broken) result = READ_ERROR;
    else if (!(reply && r->has_reply)) {
        void *buffer;
        size_t length = read_buffer(r, &buffer);
        ssize_t count;
        do { count = recv(fd, buffer, length, MSG_DONTWAIT); } while (count < 0 && errno == EINTR);
        if (count > 0) result = consume_bytes(r, (size_t)count, n->task) ? READ_ERROR : READ_PROGRESS;
        else if (!count) result = READ_EOF;
        else if (errno != EAGAIN && errno != EWOULDBLOCK) result = READ_ERROR;
    }
    if (reply && r->has_reply) {
        *reply = r->reply;
        r->has_reply = 0;
        result = READ_REPLY;
    }
    pthread_mutex_unlock(&reader_lock);
    return result;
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
            while (read_frame(n, n->socket, NULL) == READ_PROGRESS) {}
            int status = (int)event.data;
            int crashed = WIFSIGNALED(status);
            notify_exited(n, (pid_t)event.ident, atomic_load(&n->job),
                          crashed ? LLINK_CRASHED : LLINK_EXITED,
                          crashed ? WTERMSIG(status) : WEXITSTATUS(status));
            break;
        }
        if (event.filter == EVFILT_READ) {
            if (read_frame(n, n->socket, NULL) < 0) {
                EV_SET(&event, n->socket, EVFILT_READ, EV_DELETE, 0, 0, NULL);
                (void)kevent(n->queue, &event, 1, NULL, 0, NULL);
            }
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
    EV_SET(&events[0], n->socket, EVFILT_READ, EV_ADD, 0, 0, NULL);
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
