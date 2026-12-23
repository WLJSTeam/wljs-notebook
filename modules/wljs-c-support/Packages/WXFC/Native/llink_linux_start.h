/* Linux >= 5.3 (pidfd), glibc >= 2.34 (spawn closefrom). */
static int start_worker(WolframLibraryData lib, char *path, const char *capture, MArgument result)
{
	int err = reap(), sockets[2] = {-1, -1}, descriptors[3] = {-1, -1, -1};
	posix_spawn_file_actions_t actions;
	posix_spawnattr_t attr;
	int have_actions = 0, have_attr = 0;
	if (err)
		goto finish;
	if (!current->arrays[0] || current->child > 0 || current->reserved) {
		err = E_STATE;
		goto finish;
	}
	if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sockets)) {
		err = E_SYSTEM;
		goto finish;
	}
	int originals[3] = {sockets[1], current->entries[0], current->entries[1]};
	for (int i = 0; i < 3; ++i) {
		descriptors[i] = fcntl(originals[i], F_DUPFD_CLOEXEC, 10);
		if (descriptors[i] < 0) {
			err = E_SYSTEM;
			goto finish;
		}
	}
	if (posix_spawn_file_actions_init(&actions)) {
		err = E_SYSTEM;
		goto finish;
	}
	have_actions = 1;
	for (int i = 0; i < 3; ++i)
		if (posix_spawn_file_actions_adddup2(&actions, descriptors[i], LLINK_FD + i)) {
			err = E_SYSTEM;
			goto finish;
		}
	if (capture) {
		/* Keep the stdout the child would ordinarily inherit for later cRun calls. */
		int flags = fcntl(STDOUT_FILENO, F_GETFD);
		int save = flags >= 0 && !(flags & FD_CLOEXEC)
		               ? posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, LLINK_SAVED_STDOUT)
		               : posix_spawn_file_actions_addopen(&actions, LLINK_SAVED_STDOUT, "/dev/null", O_WRONLY, 0);
		if (save || posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, capture, O_WRONLY, 0)) {
			err = E_SYSTEM;
			goto finish;
		}
	}
	if (posix_spawn_file_actions_addclosefrom_np(&actions, capture ? LLINK_SAVED_STDOUT + 1 : LLINK_FD + 3)) {
		err = E_SYSTEM;
		goto finish;
	}
	if (posix_spawnattr_init(&attr)) {
		err = E_SYSTEM;
		goto finish;
	}
	have_attr = 1;
	sigset_t empty, defaults;
	sigemptyset(&empty);
	sigemptyset(&defaults);
	sigaddset(&defaults, SIGSEGV);
	sigaddset(&defaults, SIGBUS);
	sigaddset(&defaults, SIGTERM);
	if (posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF) ||
	    posix_spawnattr_setsigmask(&attr, &empty) ||
	    posix_spawnattr_setsigdefault(&attr, &defaults)) {
		err = E_SYSTEM;
		goto finish;
	}
	char capacity[32];
	snprintf(capacity, sizeof(capacity), "%llu", (unsigned long long)current->byte_count);
	char *argv[] = {path, capacity, capture ? LLINK_CAPTURE_ARG : NULL, NULL};
	if (posix_spawn(&current->child, path, &actions, &attr, argv, environ)) {
		current->child = -1;
		err = E_SYSTEM;
		goto finish;
	}
	current->channel = sockets[0];
	sockets[0] = -1;
	close(sockets[1]);
	sockets[1] = -1;
	current->queue = (int)syscall(SYS_pidfd_open, current->child, 0);
	if (current->queue < 0) {
		err = E_SYSTEM;
		goto finish;
	}
	current->state = LLINK_BUSY;
	current->detail = 0;
	notify_stop(&current->notify);
	current->notify.used = current->notify.has_reply = 0;
	atomic_store(&current->notify.stopping, 0);
	current->expected_reply = 0;
	err = wait_worker(lib, 5000);
	if (!err && current->state != LLINK_DONE)
		err = E_TIMEOUT;
	if (!err && capture && current->detail != LLINK_STDOUT_CLOSED)
		err = E_PROTOCOL;
	atomic_store(&current->notify.job, 0);
	if (!err && notify_start(&current->notify, current->child, current->channel))
		err = E_SYSTEM;
	if (!err) {
		current->state = LLINK_READY;
		MArgument_setInteger(result, current->child);
	}
finish:
	if (have_actions)
		posix_spawn_file_actions_destroy(&actions);
	if (have_attr)
		posix_spawnattr_destroy(&attr);
	for (int i = 0; i < 3; ++i)
		if (descriptors[i] >= 0)
			close(descriptors[i]);
	for (int i = 0; i < 2; ++i)
		if (sockets[i] >= 0)
			close(sockets[i]);
	if (err && err != E_STATE)
		stop_child();
	return err;
}
