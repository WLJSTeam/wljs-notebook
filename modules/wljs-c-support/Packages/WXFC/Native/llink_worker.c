#include "llink_ipc.h"
#include "wxfc.h"
#ifndef LLINK_BINDINGS_HEADER
#define LLINK_BINDINGS_HEADER "wxfc_examples.h"
#endif
#include LLINK_BINDINGS_HEADER
#ifdef __APPLE__
#include <bootstrap.h>
#elif defined(__linux__)
#include <sys/mman.h>
#endif
#include <stdio.h>
#ifdef _WIN32
#include <io.h>
#endif
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <sys/resource.h>
#endif
#include <time.h>

#ifdef __APPLE__
static int get_mapping(int registered, mach_vm_address_t *input, mach_vm_address_t *output, uint64_t *size)
{
	mach_port_t rendezvous = MACH_PORT_NULL, reply = MACH_PORT_NULL;
	if (registered) {
		mach_port_array_t ports;
		mach_msg_type_number_t count;
		if (mach_ports_lookup(mach_task_self(), &ports, &count) != KERN_SUCCESS)
			return -1;
		if (count)
			rendezvous = ports[0];
		for (mach_msg_type_number_t i = 1; i < count; ++i)
			if (MACH_PORT_VALID(ports[i]))
				mach_port_deallocate(mach_task_self(), ports[i]);
		vm_deallocate(mach_task_self(), (vm_address_t)ports, count * sizeof(*ports));
		if (!MACH_PORT_VALID(rendezvous))
			return -1;
	} else if (task_get_bootstrap_port(mach_task_self(), &rendezvous) != KERN_SUCCESS) {
		return -1;
	}
	if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply) != KERN_SUCCESS) {
		mach_port_deallocate(mach_task_self(), rendezvous);
		return -1;
	}
	LLinkMachMessage msg = {0};
	msg.hello.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
	msg.hello.msgh_size = sizeof(mach_msg_header_t);
	msg.hello.msgh_remote_port = rendezvous;
	msg.hello.msgh_local_port = reply;
	msg.hello.msgh_id = LLINK_MAGIC;
	kern_return_t kr = mach_msg(&msg.hello, MACH_SEND_MSG | MACH_SEND_TIMEOUT, msg.hello.msgh_size,
	                            0, MACH_PORT_NULL, 5000, MACH_PORT_NULL);
	mach_port_deallocate(mach_task_self(), rendezvous);
	if (kr == KERN_SUCCESS)
		kr = mach_msg(&msg.hello, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof(msg), reply, 5000,
		              MACH_PORT_NULL);
	mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
	if (kr != KERN_SUCCESS)
		return -1;
	if (!(msg.hello.msgh_bits & MACH_MSGH_BITS_COMPLEX) ||
	    msg.hello.msgh_size != sizeof(LLinkMapping) || msg.hello.msgh_id != LLINK_MAGIC ||
	    msg.mapping.body.msgh_descriptor_count != 3 || !msg.mapping.size) {
		mach_msg_destroy(&msg.hello);
		return -1;
	}
	/* A v7 host borrowed bootstrap for the rendezvous. A v8 host left it intact. */
	if (!registered)
		kr = task_set_bootstrap_port(mach_task_self(), msg.mapping.bootstrap.name);
	if (kr == KERN_SUCCESS) {
		if (!registered) {
			mach_port_deallocate(mach_task_self(), bootstrap_port);
			bootstrap_port = msg.mapping.bootstrap.name;
			msg.mapping.bootstrap.name = MACH_PORT_NULL; /* Global owns this right. */
		}
		*input = 0;
		*output = 0;
		*size = msg.mapping.size;
		kr = mach_vm_map(mach_task_self(), input, *size, 0, VM_FLAGS_ANYWHERE,
		                 msg.mapping.input.name, 0, FALSE, VM_PROT_READ, VM_PROT_READ,
		                 VM_INHERIT_NONE);
		if (kr == KERN_SUCCESS) {
			kr = mach_vm_map(mach_task_self(), output, *size, 0, VM_FLAGS_ANYWHERE,
			                 msg.mapping.output.name, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
			                 VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
			if (kr != KERN_SUCCESS)
				mach_vm_deallocate(mach_task_self(), *input, *size);
		}
	}
	mach_msg_destroy(&msg.hello);
	return kr == KERN_SUCCESS ? 0 : -1;
}

#endif

void delay(unsigned long milliseconds)
{
#ifdef _WIN32
	/* Sleep reserves the largest DWORD for an infinite wait. */
	if (milliseconds == INFINITE) {
		Sleep(INFINITE - 1);
		milliseconds = 1;
	}
	Sleep(milliseconds);
#else
	struct timespec remaining = {(time_t)(milliseconds / 1000), (long)(milliseconds % 1000) * 1000000};
	while (nanosleep(&remaining, &remaining) && errno == EINTR) {
	}
#endif
}

/* Demonstration callback makes nonblocking execution observable in WL. */
static WxfValue my_delay(WxfArgs *args, uint32_t argc)
{
	if (argc != 2)
		abort();
	int64_t ms = wxf_next_int(args);
	if (ms < 0 || ms > 60000)
		abort();
	delay((unsigned long)ms);
	return wxf_next(args);
}

static llink_channel worker_channel;
static int channel_ready;

int wxf_pending(void)
{
	return channel_ready ? llink_pending(worker_channel) : -1;
}

int wxf_raise(const char *event_id)
{
	if (!channel_ready || !event_id)
		return -1;
	size_t length = strlen(event_id);
	if (!length || length > LLINK_EVENT_ID_MAX)
		return -1;
	LLinkFrame frame = {.header = {.magic = LLINK_EVENT_MAGIC, .output_length = length}};
	memcpy(frame.name, event_id, length);
	return llink_send(worker_channel, &frame, sizeof(frame.header) + length);
}

int main(int argc, char **argv)
{
	WxfBinding worker_bindings[sizeof(bindings) / sizeof(bindings[0]) + 2];
	size_t binding_count = 0;
	for (size_t i = 0; i < sizeof(bindings) / sizeof(bindings[0]); ++i) {
#ifdef LLINK_AUTOMATIC_BINDINGS
		/* Skip incompatible helpers and the sentinel used for an empty fragment. */
		if (!bindings[i].function)
			continue;
#endif
		worker_bindings[binding_count++] = bindings[i];
	}
#ifdef LLINK_DESCRIBE_BINDINGS
	if (argc == 2 && !strcmp(argv[1], "--list-bindings")) {
		/* cCompile runs this in its private build directory. Keep arbitrary
		 * output from C initializers separate from the UTF-8 binding names. */
		FILE *names = fopen("binding-names", "wb");
		if (!names)
			return 1;
		for (size_t i = 0; i < binding_count; ++i)
			if (fputs(worker_bindings[i].head, names) == EOF || fputc(0, names) == EOF)
				return 1;
		return fclose(names) != 0;
	}
#endif
	worker_bindings[binding_count++] = (WxfBinding){"Global`MyDelay", my_delay};
	worker_bindings[binding_count++] = (WxfBinding){"MyDelay", my_delay};
#ifndef _WIN32
	/* No core files for the deliberate crash demonstration. */
	struct rlimit core = {0, 0};
	(void)setrlimit(RLIMIT_CORE, &core);
#endif
	int capture = argc > 1 && !strcmp(argv[argc - 1], LLINK_CAPTURE_ARG);
	if (capture)
		--argc;
	uintptr_t input, output;
	uint64_t size;
	llink_channel channel;
#ifdef __APPLE__
	channel = LLINK_FD;
	int one = 1;
	if (setsockopt(LLINK_FD, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)))
		return 10;
	mach_vm_address_t in_address, out_address;
	int registered = argc == 2 && !strcmp(argv[1], LLINK_REGISTERED_PORT_ARG);
	if (get_mapping(registered, &in_address, &out_address, &size))
		return 11;
	input = (uintptr_t)in_address;
	output = (uintptr_t)out_address;
#elif defined(__linux__)
	if (argc != 2 || !(size = strtoull(argv[1], NULL, 10)))
		return 11;
	channel = LLINK_FD;
	input = (uintptr_t)mmap(NULL, size, PROT_READ, MAP_SHARED, LLINK_FD + 1, 0);
	output = (uintptr_t)mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, LLINK_FD + 2, 0);
	close(LLINK_FD + 1);
	close(LLINK_FD + 2);
	if ((void *)input == MAP_FAILED || (void *)output == MAP_FAILED)
		return 11;
#elif defined(_WIN32)
	SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
	if (argc != 5 || !(size = strtoull(argv[4], NULL, 10)))
		return 11;
	channel = (HANDLE)(uintptr_t)strtoull(argv[1], NULL, 10);
	HANDLE in_map = (HANDLE)(uintptr_t)strtoull(argv[2], NULL, 10);
	HANDLE out_map = (HANDLE)(uintptr_t)strtoull(argv[3], NULL, 10);
	input = (uintptr_t)MapViewOfFile(in_map, FILE_MAP_READ, 0, 0, (SIZE_T)size);
	output = (uintptr_t)MapViewOfFile(out_map, FILE_MAP_WRITE, 0, 0, (SIZE_T)size);
	CloseHandle(in_map);
	CloseHandle(out_map);
	if (!input || !output)
		return 11;
#else
#error Unsupported worker platform
#endif
	const volatile unsigned char *source = (const volatile unsigned char *)(uintptr_t)input;
	volatile unsigned char *destination = (volatile unsigned char *)(uintptr_t)output;
	/* Allocate once, reuse across all invocations. Checked WXF parsing confines
     * malformed input / output overflow failures to this process. */
	const size_t scratch_capacity = 64u * 1024u * 1024u;
	void *scratch = malloc(scratch_capacity);
	if (!scratch)
		return 14;
	size_t slot_count = 16;
	while (slot_count < 2 * binding_count)
		slot_count *= 2;
	WxfSlot *slots = malloc(slot_count * sizeof(*slots));
	if (!slots) {
		free(scratch);
		return 14;
	}
	wxf_dispatch_init(slots, slot_count, worker_bindings, binding_count);
	worker_channel = channel;
	channel_ready = 1;
#ifdef LLINK_WORKER_SETUP
	LLINK_WORKER_SETUP();
#endif
	LLinkReply reply = {.magic = LLINK_MAGIC};
	if (capture) {
		/* Commit even a partial line and release the capture file before reporting ready. */
		if (fflush(stdout))
			return 12;
#ifdef __linux__
		if (dup2(LLINK_SAVED_STDOUT, STDOUT_FILENO) < 0)
			return 12;
		close(LLINK_SAVED_STDOUT);
#elif defined(_WIN32)
		if (!freopen("NUL", "w", stdout) ||
		    !SetStdHandle(STD_OUTPUT_HANDLE, (HANDLE)_get_osfhandle(_fileno(stdout))))
			return 12;
#else
		if (!freopen("/dev/null", "w", stdout))
			return 12;
#endif
		reply.result = LLINK_STDOUT_CLOSED;
	}
	if (llink_send(channel, &reply, sizeof(reply)))
		return 12;
	LLinkCommand command;
	for (;;) {
#ifdef LLINK_WORKER_LOOP
		while (!wxf_pending())
			LLINK_WORKER_LOOP();
#endif
		if (llink_receive(channel, &command, sizeof(command)))
			break;
		if (command.magic != LLINK_MAGIC)
			return 13;
		if (command.delay_ms) {
			delay((unsigned long)command.delay_ms);
		}
		if (command.operation == LLINK_CRASH) {
			/* Deterministic signal death, without invoking C undefined behavior. */
#ifdef _WIN32
			TerminateProcess(GetCurrentProcess(), 0xC0000005u);
#else
			raise(SIGKILL);
#endif
		}
		if (command.operation == LLINK_WRITE_INPUT)
			*(volatile unsigned char *)(uintptr_t)input = 123; /* Must fault. */
		if (command.operation == LLINK_EXIT)
			return (int)(command.value & 255);
		reply.result = 0;
		reply.request_id = command.request_id;
		reply.output_length = 0;
		if (command.operation == LLINK_ADD)
			for (uint64_t i = 0; i < size; ++i)
				destination[i] = (unsigned char)(source[i] + command.value);
		else if (command.operation == LLINK_FILL)
			for (uint64_t i = 0; i < size; ++i)
				destination[i] = (unsigned char)command.value;
		else if (command.operation == LLINK_WXF) {
			if (!command.value || command.value > size)
				reply.result = -2;
			else
				reply.output_length = wxf_eval(
				    (const void *)(uintptr_t)input, (size_t)command.value, scratch,
				    scratch_capacity, (void *)(uintptr_t)output, (size_t)size, slots, slot_count);
		} else
			reply.result = -1;
		__sync_synchronize();
		if (llink_send(channel, &reply, sizeof(reply)))
			break;
	}
	free(scratch);
	free(slots);
#ifdef __APPLE__
	mach_vm_deallocate(mach_task_self(), input, size);
	mach_vm_deallocate(mach_task_self(), output, size);
	close(channel);
#elif defined(__linux__)
	munmap((void *)input, size);
	munmap((void *)output, size);
	close(channel);
#else
	UnmapViewOfFile((void *)input);
	UnmapViewOfFile((void *)output);
	CloseHandle(channel);
#endif
	return 0;
}
