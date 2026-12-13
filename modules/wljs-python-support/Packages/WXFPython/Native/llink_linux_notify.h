static void *notify_run(void *opaque)
{
    LLinkNotify *n = opaque;
    while (!atomic_load(&n->stopping)) {
        struct epoll_event event;
        int count = epoll_wait(n->queue, &event, 1, -1);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0 || atomic_load(&n->stopping)) break;
        if (event.data.fd == n->wake) break;
        if (event.data.fd == n->pidfd) {
            /* Observe without reaping: only the kernel thread owns waitpid. */
            siginfo_t info = {0};
            if (!waitid(P_PID, n->pid, &info, WEXITED | WNOWAIT)) {
                int crashed = info.si_code == CLD_KILLED || info.si_code == CLD_DUMPED;
                notify_exited(n, n->pid, atomic_load(&n->job),
                              crashed ? LLINK_CRASHED : LLINK_EXITED, info.si_status);
            }
            break;
        }
        if (event.data.fd == n->socket) {
            LLinkReply message;
            ssize_t count = recv(n->socket, &message, sizeof(message), MSG_PEEK | MSG_DONTWAIT);
            if (count == sizeof(message) && message.magic == LLINK_MAGIC && message.request_id)
                notify_completed(n, &message);
        }
    }
    return NULL;
}
static void notify_stop(LLinkNotify *n)
{
    if (n->running) {
        atomic_store(&n->stopping, 1);
        uint64_t one = 1;
        (void)write(n->wake, &one, sizeof(one));
        pthread_join(n->thread, NULL);
        n->running = 0;
    }
    if (n->queue >= 0) close(n->queue);
    if (n->socket >= 0) close(n->socket);
    if (n->wake >= 0) close(n->wake);
    if (n->pidfd >= 0) close(n->pidfd);
    n->queue = n->socket = n->wake = n->pidfd = -1;
}
static int notify_start(LLinkNotify *n, pid_t pid, int socket)
{
    notify_stop(n);
    if (!n->task) return 0;
    n->pid = pid;
    n->queue = epoll_create1(EPOLL_CLOEXEC);
    n->socket = fcntl(socket, F_DUPFD_CLOEXEC, 10);
    n->wake = eventfd(0, EFD_CLOEXEC);
    n->pidfd = (int)syscall(SYS_pidfd_open, pid, 0);
    if (n->queue < 0 || n->socket < 0 || n->wake < 0 || n->pidfd < 0) { notify_stop(n); return -1; }
    int fds[3] = {n->socket, n->wake, n->pidfd};
    for (int i = 0; i < 3; ++i) {
        struct epoll_event event = {.events = EPOLLIN | EPOLLET, .data.fd = fds[i]};
        if (epoll_ctl(n->queue, EPOLL_CTL_ADD, fds[i], &event)) { notify_stop(n); return -1; }
    }
    atomic_store(&n->stopping, 0); atomic_store(&n->dead_pid, 0);
    if (pthread_create(&n->thread, NULL, notify_run, n)) { notify_stop(n); return -1; }
    n->running = 1;
    return 0;
}
