#ifdef _WIN32
#include "llink_windows.h"
#else
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
/* POSIX LibraryLink host. Only whole interior ByteArray payload pages are
 * shared. macOS exports Mach memory entries; Linux replaces those pages with
 * memfd mappings once at bind time, retaining their contents and addresses. */
#include "llink_ipc.h"
#include "WolframLibrary.h"
#include "WolframNumericArrayLibrary.h"
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <sys/event.h>
#include <sys/mman.h>
#include <sys/stat.h>
#else
#include <sys/mman.h>
#include <sys/syscall.h>
#include <poll.h>
#include <stdio.h>
#endif
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include "llink_notify.h"

extern char **environ;

static int ll_page_size(void)
{
	return (int)sysconf(_SC_PAGESIZE);
}

/* Only the kernel thread selects/changes host contexts. Each observer receives
 * its own LLinkNotify pointer and never consults this selector. Context zero
 * preserves the original low-level single-worker interface. */
typedef struct Host {
	MNumericArray arrays[2];
#ifdef __APPLE__
	mach_port_t entries[2];
#else
	int entries[2];
#endif
	uint64_t byte_count, loaded_length, output_length;
	unsigned char *input_data;
	uint64_t request_id, expected_reply;
	int reserved;
	pid_t child;
	int channel, queue, state, detail;
	LLinkReply reply;
	size_t reply_used;
	LLinkNotify notify;
	mint id;
	struct Host *next;
} Host;
#ifdef __linux__
#define HOST_ENTRIES .entries = {-1, -1},
#else
#define HOST_ENTRIES
#endif
#define HOST_INIT                                                                                  \
	{HOST_ENTRIES.child = -1, .channel = -1, .queue = -1, .state = LLINK_STOPPED,                  \
	 .notify = LLINK_NOTIFY_INIT}
static Host default_host = HOST_INIT;
static Host *current = &default_host, *hosts;
static mint next_context;

/* Errors are LibraryFunctionError[..., code]. Status/detail are separate. */
enum {
	E_STATE = 1001,
	E_SIZE,
	E_MEMORY,
	E_SYSTEM,
	E_PROTOCOL,
	E_TIMEOUT,
	E_ARGUMENT
};

static void close_transport(void)
{
	if (current->channel >= 0)
		close(current->channel);
	if (current->queue >= 0)
		close(current->queue);
	current->channel = current->queue = -1;
	current->reply_used = 0;
}

static void stop_child(void)
{
	notify_stop(&current->notify);
	if (current->child > 0) {
		/* Kill before releasing shared pages, including when a job hangs. */
		(void)kill(current->child, SIGKILL);
		while (waitpid(current->child, NULL, 0) < 0 && errno == EINTR) {
		}
		current->child = -1;
	}
	close_transport();
	current->state = LLINK_STOPPED;
	current->reserved = 0;
	current->output_length = 0;
}

static void release_binding(WolframLibraryData lib)
{
	stop_child();
	notify_release(&current->notify);
	for (int i = 0; i < 2; ++i) {
#ifdef __APPLE__
		if (current->entries[i])
			mach_port_deallocate(mach_task_self(), current->entries[i]);
		current->entries[i] = MACH_PORT_NULL;
#else
		/* The shared mapping remains owned by the ByteArray, including after
         * disown when WL keeps an alias. Closing the fd does not unmap it. */
		if (current->entries[i] >= 0)
			close(current->entries[i]);
		current->entries[i] = -1;
#endif
		if (current->arrays[i])
			lib->numericarrayLibraryFunctions->MNumericArray_disown(current->arrays[i]);
		current->arrays[i] = NULL;
	}
	current->byte_count = current->loaded_length = current->output_length = 0;
	current->input_data = NULL;
}

static int reap(void)
{
	if (current->child <= 0)
		return 0;
	int status;
	pid_t p;
	do {
		p = waitpid(current->child, &status, WNOHANG);
	} while (p < 0 && errno == EINTR);
	if (p == 0)
		return 0;
	if (p < 0 && errno != ECHILD)
		return E_SYSTEM;
	if (p < 0) {
		current->state = LLINK_EXITED;
		current->detail = -1;
	} else if (WIFSIGNALED(status)) {
		current->state = LLINK_CRASHED;
		current->detail = WTERMSIG(status);
	} else {
		current->state = LLINK_EXITED;
		current->detail = WEXITSTATUS(status);
	}
	notify_exited(&current->notify, current->child, atomic_load(&current->notify.job),
	              current->state, current->detail);
	current->child = -1;
	current->output_length = 0;
	close_transport();
	return 0;
}

static int64_t milliseconds(void)
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static int wait_worker(WolframLibraryData lib, mint timeout)
{
	if (timeout < -1 || timeout > INT_MAX)
		return E_ARGUMENT;
	int64_t deadline = milliseconds() + (timeout < 0 ? 0 : timeout);
	for (;;) {
		int err = reap();
		if (err || current->child <= 0)
			return err;
		if (current->state != LLINK_BUSY)
			return 0;
		ssize_t n = recv(current->channel, (char *)&current->reply + current->reply_used,
		                 sizeof(current->reply) - current->reply_used, MSG_DONTWAIT);
		if (n > 0) {
			current->reply_used += (size_t)n;
			if (current->reply_used == sizeof(current->reply)) {
				current->reply_used = 0;
				if (current->reply.magic != LLINK_MAGIC ||
				    current->reply.request_id != current->expected_reply ||
				    current->reply.output_length > current->byte_count) {
					stop_child();
					return E_PROTOCOL;
				}
				__sync_synchronize();
				current->detail = current->reply.result;
				current->output_length = current->reply.output_length;
				current->state = LLINK_DONE;
				if (current->reply.request_id)
					notify_completed(&current->notify, &current->reply);
				return 0;
			}
		} else if (n == 0) {
			/* EOF can precede waitpid readiness. Disable the readable socket
             * and block on the process-exit event instead of spinning on EOF. */
#ifdef __APPLE__
			struct kevent ev;
			EV_SET(&ev, current->channel, EVFILT_READ, EV_DELETE, 0, 0, NULL);
			(void)kevent(current->queue, &ev, 1, NULL, 0, NULL);
#endif
		} else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
			stop_child();
			return E_SYSTEM;
		}
		int64_t remaining = timeout < 0 ? 100 : deadline - milliseconds();
		if (timeout >= 0 && remaining <= 0)
			return 0;
		if (lib->AbortQ())
			return LIBRARY_FUNCTION_ERROR;
		/* Sleeping event wait; a 100 ms ceiling only services WL aborts. */
		if (remaining > 100)
			remaining = 100;
#ifdef __APPLE__
		struct timespec delay = {0, (long)remaining * 1000000};
		struct kevent event;
		int count = kevent(current->queue, NULL, 0, &event, 1, &delay);
#else
		struct pollfd events[2] = {{current->channel, POLLIN, 0}, {current->queue, POLLIN, 0}};
		/* A closed socket stays readable; pidfd is the authoritative exit. */
		if (n == 0)
			events[0].fd = -1;
		int count = poll(events, 2, (int)remaining);
#endif
		if (count < 0 && errno != EINTR) {
			stop_child();
			return E_SYSTEM;
		}
	}
}

DLLEXPORT int llBind(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 3)
		return E_ARGUMENT;
	WolframNumericArrayLibrary_Functions f = lib->numericarrayLibraryFunctions;
	MNumericArray incoming[2] = {MArgument_getMNumericArray(args[0]),
	                             MArgument_getMNumericArray(args[1])};
#ifdef __APPLE__
	mach_port_t ports[2] = {MACH_PORT_NULL, MACH_PORT_NULL};
#else
	int ports[2] = {-1, -1};
#endif
	mint requested = MArgument_getInteger(args[2]);
	mint offsets[2];
	int err = 0;
	MTensor range = NULL;
	uint64_t page = (uint64_t)ll_page_size();
	uint64_t mapped = requested > 0 ? ((uint64_t)requested + page - 1) / page * page : 0;
	if (current->arrays[0]) {
		err = E_STATE;
		goto fail;
	}
	if (!mapped || incoming[0] == incoming[1]) {
		err = E_ARGUMENT;
		goto fail;
	}
	for (int i = 0; i < 2; ++i) {
		if (f->MNumericArray_getType(incoming[i]) != MNumericArray_Type_UBit8 ||
		    f->MNumericArray_getRank(incoming[i]) != 1) {
			err = E_ARGUMENT;
			goto fail;
		}
		uintptr_t data = (uintptr_t)f->MNumericArray_getData(incoming[i]);
		uint64_t length = (uint64_t)f->MNumericArray_getFlattenedLength(incoming[i]);
		offsets[i] = (mint)((page - data % page) % page);
		if (length < (uint64_t)offsets[i] || mapped > length - (uint64_t)offsets[i]) {
			err = E_SIZE;
			goto fail;
		}
#ifdef __APPLE__
		memory_object_size_t size = mapped;
		vm_prot_t protection = VM_PROT_READ | (i == 1 ? VM_PROT_WRITE : 0);
		kern_return_t kr =
		    mach_make_memory_entry_64(mach_task_self(), &size, data + (uintptr_t)offsets[i],
		                              protection | MAP_MEM_VM_SHARE, &ports[i], MACH_PORT_NULL);
		if (kr != KERN_SUCCESS || size != mapped) {
			err = E_MEMORY;
			goto fail;
		}
#else
		ports[i] = memfd_create("llink", MFD_CLOEXEC | MFD_ALLOW_SEALING);
		if (ports[i] < 0 || ftruncate(ports[i], (off_t)mapped)) {
			err = E_MEMORY;
			goto fail;
		}
		/* Initialize the backing before replacing only whole interior payload
         * pages. No allocator header, neighboring object, or virtual address
         * is changed. mmap failure leaves the existing allocation intact. */
		void *staging = mmap(NULL, mapped, PROT_READ | PROT_WRITE, MAP_SHARED, ports[i], 0);
		if (staging == MAP_FAILED) {
			err = E_MEMORY;
			goto fail;
		}
		memcpy(staging, (void *)(data + offsets[i]), mapped);
		void *shared = mmap((void *)(data + offsets[i]), mapped, PROT_READ | PROT_WRITE,
		                    MAP_SHARED | MAP_FIXED, ports[i], 0);
		munmap(staging, mapped);
		if (shared == MAP_FAILED) {
			err = E_MEMORY;
			goto fail;
		}
		if (fcntl(ports[i], F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW)) {
			err = E_MEMORY;
			goto fail;
		}
		if (i == 0) {
			char name[64];
			snprintf(name, sizeof(name), "/proc/self/fd/%d", ports[i]);
			int readonly = open(name, O_RDONLY | O_CLOEXEC);
			if (readonly < 0) {
				err = E_SYSTEM;
				goto fail;
			}
			close(ports[i]);
			ports[i] = readonly;
		}
#endif
	}
	mint dimension = 3;
	err = lib->MTensor_new(MType_Integer, 1, &dimension, &range);
	if (err)
		goto fail;
	mint *values = lib->MTensor_getIntegerData(range);
	values[0] = offsets[0] + 1;
	values[1] = offsets[1] + 1;
	values[2] = requested;
	for (int i = 0; i < 2; ++i) {
		current->arrays[i] = incoming[i];
		current->entries[i] = ports[i];
	}
	current->byte_count = (uint64_t)requested;
	current->input_data =
	    (unsigned char *)f->MNumericArray_getData(current->arrays[0]) + offsets[0];
	current->loaded_length = current->output_length = 0;
	current->detail = 0;
	MArgument_setMTensor(result, range);
	return 0; /* Retain both Shared references until llRelease/uninitialize. */
fail:
	for (int i = 0; i < 2; ++i) {
#ifdef __APPLE__
		if (ports[i])
			mach_port_deallocate(mach_task_self(), ports[i]);
#else
		if (ports[i] >= 0)
			close(ports[i]);
#endif
		f->MNumericArray_disown(incoming[i]);
	}
	return err;
}

#ifdef __APPLE__
/* Exported by libSystem but not declared by the public spawn.h. */
extern int posix_spawnattr_set_registered_ports_np(posix_spawnattr_t *, mach_port_t [], uint32_t);

/* Previously compiled workers only understand the bootstrap-port handshake.
 * Detect the new command-line option without executing user initializers twice. */
static int accepts_registered_port(const char *path)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
	if (fd < 0)
		return 0;
	struct stat st;
	void *image = MAP_FAILED;
	if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0)
		image = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
	close(fd);
	if (image == MAP_FAILED)
		return 0;
	int found = memmem(image, (size_t)st.st_size, LLINK_REGISTERED_PORT_ARG,
	                   sizeof(LLINK_REGISTERED_PORT_ARG)) != NULL;
	munmap(image, (size_t)st.st_size);
	return found;
}

static int handoff(mach_port_t rendezvous)
{
	LLinkMachMessage msg = {0};
	kern_return_t kr = mach_msg(&msg.hello, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof(msg),
	                            rendezvous, 5000, MACH_PORT_NULL);
	if (kr != KERN_SUCCESS)
		return E_TIMEOUT;
	if (msg.hello.msgh_id != LLINK_MAGIC || msg.hello.msgh_size != sizeof(mach_msg_header_t) ||
	    (msg.hello.msgh_bits & MACH_MSGH_BITS_COMPLEX) || !msg.hello.msgh_remote_port) {
		mach_msg_destroy(&msg.hello);
		return E_PROTOCOL;
	}
	mach_port_t reply_port = msg.hello.msgh_remote_port;
	mach_port_t bootstrap = MACH_PORT_NULL;
	kr = task_get_bootstrap_port(mach_task_self(), &bootstrap);
	if (kr != KERN_SUCCESS) {
		mach_port_deallocate(mach_task_self(), reply_port);
		return E_SYSTEM;
	}
	memset(&msg, 0, sizeof(msg));
	msg.mapping.header.msgh_bits =
	    MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | MACH_MSGH_BITS_COMPLEX;
	msg.mapping.header.msgh_size = sizeof(LLinkMapping);
	msg.mapping.header.msgh_remote_port = reply_port;
	msg.mapping.header.msgh_id = LLINK_MAGIC;
	msg.mapping.body.msgh_descriptor_count = 3;
	mach_msg_port_descriptor_t *descriptors[3] = {&msg.mapping.input, &msg.mapping.output,
	                                              &msg.mapping.bootstrap};
	mach_port_t names[3] = {current->entries[0], current->entries[1], bootstrap};
	for (int i = 0; i < 3; ++i) {
		descriptors[i]->name = names[i];
		descriptors[i]->disposition = MACH_MSG_TYPE_COPY_SEND;
		descriptors[i]->type = MACH_MSG_PORT_DESCRIPTOR;
	}
	msg.mapping.size = current->byte_count;
	kr = mach_msg(&msg.hello, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof(LLinkMapping), 0,
	              MACH_PORT_NULL, 5000, MACH_PORT_NULL);
	mach_port_deallocate(mach_task_self(), bootstrap);
	if (kr != KERN_SUCCESS) {
		mach_port_deallocate(mach_task_self(), reply_port);
		return E_SYSTEM;
	}
	return 0;
}

static int start_worker(WolframLibraryData lib, char *path, const char *capture, MArgument result)
{
	int err = 0, sockets[2] = {-1, -1}, source = -1;
	mach_port_t rendezvous = MACH_PORT_NULL;
	posix_spawnattr_t attr;
	posix_spawn_file_actions_t actions;
	int have_attr = 0, have_actions = 0;
	err = reap();
	if (err)
		goto finish;
	if (!current->arrays[0] || current->child > 0 || current->reserved) {
		err = E_STATE;
		goto finish;
	}
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets)) {
		err = E_SYSTEM;
		goto finish;
	}
	int one = 1;
	if (setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one))) {
		err = E_SYSTEM;
		goto finish;
	}
	source = fcntl(sockets[1], F_DUPFD_CLOEXEC, 10);
	if (source < 0) {
		err = E_SYSTEM;
		goto finish;
	}
	close(sockets[1]);
	sockets[1] = -1;
	if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &rendezvous) !=
	        KERN_SUCCESS ||
	    mach_port_insert_right(mach_task_self(), rendezvous, rendezvous, MACH_MSG_TYPE_MAKE_SEND) !=
	        KERN_SUCCESS) {
		err = E_SYSTEM;
		goto finish;
	}
	if (posix_spawnattr_init(&attr)) {
		err = E_SYSTEM;
		goto finish;
	}
	have_attr = 1;
	if (posix_spawn_file_actions_init(&actions)) {
		err = E_SYSTEM;
		goto finish;
	}
	have_actions = 1;
	/* CLOEXEC_DEFAULT prevents the worker inheriting unrelated kernel files. */
	sigset_t empty, defaults;
	sigemptyset(&empty);
	sigemptyset(&defaults);
	sigaddset(&defaults, SIGSEGV);
	sigaddset(&defaults, SIGBUS);
	sigaddset(&defaults, SIGTERM);
	int registered = accepts_registered_port(path);
	if (posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK |
	                                        POSIX_SPAWN_SETSIGDEF) ||
	    posix_spawnattr_setsigmask(&attr, &empty) ||
	    posix_spawnattr_setsigdefault(&attr, &defaults) ||
	    (registered ? posix_spawnattr_set_registered_ports_np(&attr, &rendezvous, 1) :
	                  posix_spawnattr_setspecialport_np(&attr, rendezvous, TASK_BOOTSTRAP_PORT)) ||
	    posix_spawn_file_actions_adddup2(&actions, source, LLINK_FD)) {
		err = E_SYSTEM;
		goto finish;
	}
	if (capture && posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, capture, O_WRONLY, 0)) {
		err = E_SYSTEM;
		goto finish;
	}
	char *argv[4] = {path};
	int n = 1;
	if (registered)
		argv[n++] = LLINK_REGISTERED_PORT_ARG;
	if (capture)
		argv[n] = LLINK_CAPTURE_ARG;
	if (posix_spawn(&current->child, path, &actions, &attr, argv, environ)) {
		current->child = -1;
		err = E_SYSTEM;
		goto finish;
	}
	current->channel = sockets[0];
	sockets[0] = -1;
	(void)fcntl(current->channel, F_SETFD, FD_CLOEXEC);
	current->queue = kqueue();
	if (current->queue < 0) {
		err = E_SYSTEM;
		goto finish;
	}
	struct kevent events[2];
	EV_SET(&events[0], current->channel, EVFILT_READ, EV_ADD, 0, 0, NULL);
	EV_SET(&events[1], current->child, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
	if (kevent(current->queue, events, 2, NULL, 0, NULL) < 0) {
		err = E_SYSTEM;
		goto finish;
	}
	err = handoff(rendezvous);
	if (err)
		goto finish;
	current->state = LLINK_BUSY;
	current->detail = 0;
	current->reply_used = 0;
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
		atomic_store(&current->notify.job, 0);
		MArgument_setInteger(result, current->child);
	}
finish:
	if (have_actions)
		posix_spawn_file_actions_destroy(&actions);
	if (have_attr)
		posix_spawnattr_destroy(&attr);
	if (source >= 0)
		close(source);
	for (int i = 0; i < 2; ++i)
		if (sockets[i] >= 0)
			close(sockets[i]);
	if (rendezvous) {
		mach_port_mod_refs(mach_task_self(), rendezvous, MACH_PORT_RIGHT_RECEIVE, -1);
		mach_port_deallocate(mach_task_self(), rendezvous);
	}
	/* A rejected duplicate Start must not stop the existing worker. */
	if (err && err != E_STATE)
		stop_child();
	return err;
}

#else
#include "llink_linux_start.h"
#endif

static int submit_job(mint operation, mint value, mint delay)
{
	int err = reap();
	if (err)
		return err;
	if (current->child <= 0 || current->reserved || current->state == LLINK_BUSY)
		return E_STATE;
	if (operation < LLINK_ADD || operation > LLINK_WXF || value < 0 || delay < 0 || delay > INT_MAX)
		return E_ARGUMENT;
	if (operation == LLINK_WXF) {
		if (!value || (uint64_t)value != current->loaded_length ||
		    (uint64_t)value > current->byte_count)
			return E_SIZE;
	} else if (value > 255)
		return E_ARGUMENT;
	if (current->request_id == INT64_MAX)
		return E_STATE;
	current->expected_reply = ++current->request_id;
	LLinkCommand command = {LLINK_MAGIC, (uint32_t)operation, (uint64_t)value, (uint64_t)delay,
	                        current->request_id};
	atomic_store(&current->notify.job, current->request_id);
	__sync_synchronize();
	/* The kernel never waits for the worker here, including socket backpressure.
     * A partial stream write invalidates the transport instead of blocking. */
	ssize_t sent;
	do {
		sent = send(current->channel, &command, sizeof(command),
		            MSG_DONTWAIT
#ifdef __linux__
		                | MSG_NOSIGNAL
#endif
		);
	} while (sent < 0 && errno == EINTR);
	if (sent != sizeof(command)) {
		stop_child();
		return E_SYSTEM;
	}
	current->reserved = 1;
	current->state = LLINK_BUSY;
	current->detail = 0;
	current->reply_used = 0;
	current->output_length = 0;
	return 0;
}

#include "llink_api.h"

#endif
