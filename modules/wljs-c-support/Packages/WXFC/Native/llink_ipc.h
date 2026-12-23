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
/* This header also precedes user C cells. Import the base APIs without
 * introducing Win32 drawing and window names such as Rectangle or CloseWindow. */
#include <windef.h>
#include <winbase.h>
typedef HANDLE llink_channel;
#else
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
typedef int llink_channel;
#endif

#define LLINK_FD 3
#define LLINK_SAVED_STDOUT (LLINK_FD + 3)
#define LLINK_CAPTURE_ARG "--capture-startup-stdout"
#define LLINK_STDOUT_CLOSED 1
#define LLINK_MAGIC 0x4c4c4932u

/* One outstanding command; socket messages contain no ByteArray payload. */
typedef struct {
	uint32_t magic, operation;
	uint64_t value, delay_ms, request_id;
} LLinkCommand;

typedef struct {
	uint32_t magic;
	int32_t result;
	uint64_t request_id, output_length;
} LLinkReply;

/* A signal is one header followed by output_length bytes of UTF-8 event ID. */
#define LLINK_EVENT_MAGIC 0x4c4c4531u
#define LLINK_EVENT_ID_MAX 1024
typedef struct {
	LLinkReply header;
	char name[LLINK_EVENT_ID_MAX + 1];
} LLinkFrame;

enum {
	LLINK_ADD = 1,
	LLINK_FILL = 2,
	LLINK_CRASH = 3,
	LLINK_EXIT = 4,
	LLINK_WRITE_INPUT = 5,
	LLINK_WXF = 6
};

enum {
	LLINK_READY = 0,
	LLINK_BUSY = 1,
	LLINK_DONE = 2,
	LLINK_EXITED = 3,
	LLINK_CRASHED = 4,
	LLINK_STOPPED = 5
};

/* New macOS workers accept this argument to receive the rendezvous separately from bootstrap. */
#ifdef __APPLE__
#define LLINK_REGISTERED_PORT_ARG "--llink-registered-rendezvous-v1"
typedef struct {
	mach_msg_header_t header;
	mach_msg_body_t body;
	mach_msg_port_descriptor_t input;
	mach_msg_port_descriptor_t output;
	mach_msg_port_descriptor_t bootstrap;
	uint64_t size;
} LLinkMapping;

typedef union {
	mach_msg_header_t hello;
	LLinkMapping mapping;
	unsigned char storage[sizeof(LLinkMapping) + MAX_TRAILER_SIZE];
} LLinkMachMessage;
#endif

static inline int llink_send(llink_channel fd, const void *buf, size_t size)
{
	const char *p = buf;
	while (size) {
#ifdef _WIN32
		DWORD n;
		if (!WriteFile(fd, p, (DWORD)size, &n, NULL))
			return -1;
#else
		ssize_t n = send(fd, p, size,
#ifdef __linux__
		                 MSG_NOSIGNAL
#else
		                 0
#endif
		);
		if (n < 0 && errno == EINTR)
			continue;
#endif
		if (n <= 0)
			return -1;
		p += n;
		size -= (size_t)n;
	}
	return 0;
}

/*
 * Non-blocking check.
 * Returns  1: a read will make progress (data, or EOF to be reported)
 *          0: nothing there yet
 *         -1: error
 */
static inline int llink_pending(llink_channel fd)
{
#ifdef _WIN32
	DWORD available;
	if (!PeekNamedPipe(fd, NULL, 0, NULL, &available, NULL))
		return -1;
	return available != 0;
#else
	struct pollfd pfd = { .fd = fd, .events = POLLIN };
	int r;

	do {
		r = poll(&pfd, 1, 0);		/* 0 ms: return immediately */
	} while (r < 0 && errno == EINTR);

	if (r < 0 || (pfd.revents & POLLNVAL))
		return -1;
	return r > 0;
#endif
}

static inline int llink_receive(llink_channel fd, void *buf, size_t size)
{
	char *p = buf;
	while (size) {
#ifdef _WIN32
		DWORD n;
		if (!ReadFile(fd, p, (DWORD)size, &n, NULL))
			return -1;
#else
		ssize_t n = read(fd, p, size);
		if (n < 0 && errno == EINTR)
			continue;
#endif
		if (n <= 0)
			return -1;
		p += n;
		size -= (size_t)n;
	}
	return 0;
}

#endif
