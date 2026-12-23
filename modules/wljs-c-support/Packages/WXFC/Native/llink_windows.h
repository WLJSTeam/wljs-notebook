/* Windows backend: shared section objects for the child, explicit synchronized
 * copies to/from WL-owned ByteArrays. No replacement of WL heap allocations. */
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0602
#endif
#include "llink_ipc.h"
#include <winnls.h>
#include "WolframLibrary.h"
#include "WolframNumericArrayLibrary.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "llink_windows_notify.h"

typedef struct Host {
	MNumericArray arrays[2];
	HANDLE entries[2], process, channel;
	unsigned char *views[2], *input_data, *output_data;
	uint64_t byte_count, loaded_length, output_length, request_id, expected_reply;
	int reserved, child, state, detail;
	LLinkReply reply;
	LLinkCommand command;
	OVERLAPPED write;
	int writing;
	LLinkNotify notify;
	mint id;
	struct Host *next;
} Host;

#define HOST_INIT {.child = -1, .state = LLINK_STOPPED, .notify = LLINK_NOTIFY_INIT}
static Host default_host = HOST_INIT;
static Host *current = &default_host, *hosts;
static mint next_context;

enum {
	E_STATE = 1001,
	E_SIZE,
	E_MEMORY,
	E_SYSTEM,
	E_PROTOCOL,
	E_TIMEOUT,
	E_ARGUMENT
};

static int ll_page_size(void)
{
	SYSTEM_INFO info;
	GetSystemInfo(&info);
	return (int)info.dwPageSize;
}

static void close_transport(void)
{
	notify_dispose_io(&current->notify);
	if (current->writing) {
		DWORD size;
		CancelIoEx(current->channel, &current->write);
		GetOverlappedResult(current->channel, &current->write, &size, TRUE);
	}
	if (current->write.hEvent)
		CloseHandle(current->write.hEvent);
	current->write = (OVERLAPPED){0};
	current->writing = 0;
	if (current->channel)
		CloseHandle(current->channel);
	if (current->process)
		CloseHandle(current->process);
	current->channel = current->process = NULL;
}

static void stop_child(void)
{
	notify_stop(&current->notify);
	if (current->process) {
		TerminateProcess(current->process, 137);
		WaitForSingleObject(current->process, INFINITE);
	}
	current->child = -1;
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
		if (current->views[i])
			UnmapViewOfFile(current->views[i]);
		if (current->entries[i])
			CloseHandle(current->entries[i]);
		if (current->arrays[i])
			lib->numericarrayLibraryFunctions->MNumericArray_disown(current->arrays[i]);
		current->views[i] = NULL;
		current->entries[i] = NULL;
		current->arrays[i] = NULL;
	}
	current->input_data = current->output_data = NULL;
	current->byte_count = current->loaded_length = current->output_length = 0;
}

static int reap(void)
{
	if (!current->process || WaitForSingleObject(current->process, 0) != WAIT_OBJECT_0)
		return 0;
	DWORD code;
	if (!GetExitCodeProcess(current->process, &code))
		return E_SYSTEM;
	current->state = code >= 0x80000000u ? LLINK_CRASHED : LLINK_EXITED;
	current->detail = (int)code;
	notify_exited(&current->notify, current->child, atomic_load(&current->notify.job),
	              current->state, current->detail);
	current->child = -1;
	current->output_length = 0;
	close_transport();
	return 0;
}

static int wait_worker(WolframLibraryData lib, mint timeout)
{
	if (timeout < -1 || timeout > INT_MAX)
		return E_ARGUMENT;
	ULONGLONG deadline = GetTickCount64() + (timeout < 0 ? 0 : (ULONGLONG)timeout);
	for (;;) {
		int err = reap();
		if (err || current->child <= 0 || current->state != LLINK_BUSY)
			return err;
		int ready = read_reply(&current->notify, &current->reply);
		if (ready == 1) {
			if (current->reply.magic != LLINK_MAGIC ||
			    current->reply.request_id != current->expected_reply ||
			    current->reply.output_length > current->byte_count) {
				stop_child();
				return E_PROTOCOL;
			}
			MemoryBarrier();
			current->detail = current->reply.result;
			current->output_length = current->reply.output_length;
			/* Copy only the valid WXF result. Byte operations use full capacity.
             * Handshake id zero has no payload. The observer never copies. */
			if (current->expected_reply) {
				size_t size = current->command.operation == LLINK_WXF
				                  ? (size_t)current->output_length
				                  : (size_t)current->byte_count;
				memcpy(current->output_data, current->views[1], size);
			}
			current->state = LLINK_DONE;
			return 0;
		}
		LONGLONG remaining = timeout < 0 ? 100 : (LONGLONG)(deadline - GetTickCount64());
		if (timeout >= 0 && remaining <= 0)
			return 0;
		if (lib->AbortQ())
			return LIBRARY_FUNCTION_ERROR;
		if (remaining > 100)
			remaining = 100;
		HANDLE events[2] = {current->process, current->notify.read.hEvent};
		/* Broken pipe may precede process signaling; then wait only on process. */
		DWORD count = ready < 0 ? 1 : 2;
		if (WaitForMultipleObjects(count, events, FALSE, (DWORD)remaining) == WAIT_FAILED)
			return E_SYSTEM;
	}
}

DLLEXPORT int llBind(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 3)
		return E_ARGUMENT;
	WolframNumericArrayLibrary_Functions f = lib->numericarrayLibraryFunctions;
	MNumericArray incoming[2] = {MArgument_getMNumericArray(args[0]),
	                             MArgument_getMNumericArray(args[1])};
	HANDLE mappings[2] = {NULL, NULL};
	unsigned char *views[2] = {NULL, NULL};
	mint requested = MArgument_getInteger(args[2]);
	MTensor range = NULL;
	int err = 0;
	if (current->arrays[0]) {
		err = E_STATE;
		goto fail;
	}
	if (requested <= 0 || incoming[0] == incoming[1]) {
		err = E_ARGUMENT;
		goto fail;
	}
	for (int i = 0; i < 2; ++i) {
		if (f->MNumericArray_getType(incoming[i]) != MNumericArray_Type_UBit8 ||
		    f->MNumericArray_getRank(incoming[i]) != 1) {
			err = E_ARGUMENT;
			goto fail;
		}
		if (f->MNumericArray_getFlattenedLength(incoming[i]) < requested) {
			err = E_SIZE;
			goto fail;
		}
		mappings[i] =
		    CreateFileMappingW(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE,
		                       (DWORD)((uint64_t)requested >> 32), (DWORD)requested, NULL);
		if (!mappings[i]) {
			err = E_MEMORY;
			goto fail;
		}
		views[i] = MapViewOfFile(mappings[i], FILE_MAP_WRITE, 0, 0, (SIZE_T)requested);
		if (!views[i]) {
			err = E_MEMORY;
			goto fail;
		}
		memcpy(views[i], f->MNumericArray_getData(incoming[i]), (size_t)requested);
	}
	mint dimension = 3;
	err = lib->MTensor_new(MType_Integer, 1, &dimension, &range);
	if (err)
		goto fail;
	mint *values = lib->MTensor_getIntegerData(range);
	values[0] = values[1] = 1;
	values[2] = requested;
	for (int i = 0; i < 2; ++i) {
		current->arrays[i] = incoming[i];
		current->entries[i] = mappings[i];
		current->views[i] = views[i];
	}
	current->input_data = f->MNumericArray_getData(incoming[0]);
	current->output_data = f->MNumericArray_getData(incoming[1]);
	current->byte_count = (uint64_t)requested;
	current->loaded_length = current->output_length = 0;
	current->detail = 0;
	MArgument_setMTensor(result, range);
	return 0;
fail:
	for (int i = 0; i < 2; ++i) {
		if (views[i])
			UnmapViewOfFile(views[i]);
		if (mappings[i])
			CloseHandle(mappings[i]);
		f->MNumericArray_disown(incoming[i]);
	}
	return err;
}

/* cCompile appends UTF-8 directories, a little-endian uint32 byte count,
 * and "WXFCPATH". Older and externally built workers inherit the usual PATH. */
static int worker_environment(const wchar_t *exe, wchar_t **environment)
{
	FILE *file = _wfopen(exe, L"rb");
	if (!file)
		return E_SYSTEM;
	uint32_t length;
	char tag[8];
	if (_fseeki64(file, -12, SEEK_END) || fread(&length, sizeof(length), 1, file) != 1 ||
	    fread(tag, 1, sizeof(tag), file) != sizeof(tag) || memcmp(tag, "WXFCPATH", 8)) {
		fclose(file);
		return 0;
	}
	if (!length || length > 4 * 32767 || _fseeki64(file, -(int64_t)length - 12, SEEK_END)) {
		fclose(file);
		return E_ARGUMENT;
	}
	char *bytes = malloc(length);
	int err = E_MEMORY;
	wchar_t *inherited = NULL;
	if (!bytes)
		goto finish;
	err = E_ARGUMENT;
	if (fread(bytes, 1, length, file) != length || memchr(bytes, 0, length))
		goto finish;
	int chars = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes, length, NULL, 0);
	if (!chars)
		goto finish;
	err = E_MEMORY;
	inherited = GetEnvironmentStringsW();
	if (!inherited)
		goto finish;
	/* Preserve all inherited variables, including Windows' per-drive entries.
	 * Insert PATH in sorted order if the parent has no PATH. */
	const wchar_t *position = inherited;
	while (*position && _wcsnicmp(position, L"PATH", 4) < 0)
		position += wcslen(position) + 1;
	int has_path = !_wcsnicmp(position, L"PATH=", 5);
	const wchar_t *end = position;
	while (*end)
		end += wcslen(end) + 1;
	wchar_t *block = calloc((size_t)(end - inherited) + 5 + chars + 3, sizeof(*block));
	if (!block)
		goto finish;
	size_t prefix = (size_t)(position - inherited);
	memcpy(block, inherited, prefix * sizeof(*block));
	wchar_t *out = block + prefix;
	memcpy(out, L"PATH=", 5 * sizeof(*out));
	out += 5;
	MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes, length, out, chars);
	out += chars;
	if (has_path) {
		position += 5;
		if (*position)
			*out++ = L';';
	} else {
		*out++ = 0;
	}
	memcpy(out, position, (size_t)(end - position + 1) * sizeof(*out));
	*environment = block;
	err = 0;
finish:
	if (inherited)
		FreeEnvironmentStringsW(inherited);
	free(bytes);
	fclose(file);
	return err;
}

static int start_worker(WolframLibraryData lib, char *path, const char *capture, MArgument result)
{
	int err = reap();
	wchar_t *wide = NULL, *command = NULL, *environment = NULL;
	HANDLE inherited[5] = {0};
	wchar_t *output_path = NULL;
	STARTUPINFOEXW startup = {0};
	LPPROC_THREAD_ATTRIBUTE_LIST attributes = NULL;
	int have_attributes = 0;
	if (err)
		goto finish;
	if (!current->arrays[0] || current->child > 0 || current->reserved) {
		err = E_STATE;
		goto finish;
	}
	int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
	if (!length || !(wide = malloc((size_t)length * sizeof(wchar_t))) ||
	    !(command = malloc(((size_t)length + 160) * sizeof(wchar_t)))) {
		err = E_MEMORY;
		goto finish;
	}
	if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, length)) {
		err = E_ARGUMENT;
		goto finish;
	}
	wchar_t name[128];
	static unsigned long serial;
	swprintf(name, 128, L"\\\\.\\pipe\\wxfc-%lu-%llu-%lu", GetCurrentProcessId(),
	         (unsigned long long)GetTickCount64(), ++serial);
	current->channel = CreateNamedPipeW(
	    name, PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
	    PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, 1, 8192,
	    8192, 0, NULL);
	if (current->channel == INVALID_HANDLE_VALUE) {
		current->channel = NULL;
		err = E_SYSTEM;
		goto finish;
	}
	SECURITY_ATTRIBUTES security = {sizeof(security), NULL, TRUE};
	inherited[0] =
	    CreateFileW(name, GENERIC_READ | GENERIC_WRITE, 0, &security, OPEN_EXISTING, 0, NULL);
	if (inherited[0] == INVALID_HANDLE_VALUE) {
		inherited[0] = NULL;
		err = E_SYSTEM;
		goto finish;
	}
	/* CreateFile has connected the only local instance; no blocking connect. */
	for (int i = 0; i < 2; ++i)
		if (!DuplicateHandle(GetCurrentProcess(), current->entries[i], GetCurrentProcess(),
		                     &inherited[i + 1], i ? FILE_MAP_WRITE | FILE_MAP_READ : FILE_MAP_READ,
		                     TRUE, 0)) {
			err = E_SYSTEM;
			goto finish;
		}
	if (capture) {
		int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, capture, -1, NULL, 0);
		if (!n || !(output_path = calloc((size_t)n, sizeof(wchar_t))) ||
		    !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, capture, -1, output_path, n)) {
			err = E_SYSTEM;
			goto finish;
		}
		inherited[3] = CreateFileW(output_path, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_DELETE,
		                           &security, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
		inherited[4] = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE,
		                           FILE_SHARE_READ | FILE_SHARE_WRITE, &security, OPEN_EXISTING, 0, NULL);
		if (inherited[3] == INVALID_HANDLE_VALUE || inherited[4] == INVALID_HANDLE_VALUE) {
			err = E_SYSTEM;
			goto finish;
		}
		startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
		startup.StartupInfo.hStdOutput = inherited[3];
		startup.StartupInfo.hStdInput = startup.StartupInfo.hStdError = inherited[4];
	}
	SIZE_T bytes = 0;
	InitializeProcThreadAttributeList(NULL, 1, 0, &bytes);
	attributes = malloc(bytes);
	if (!attributes || !InitializeProcThreadAttributeList(attributes, 1, 0, &bytes)) {
		err = E_MEMORY;
		goto finish;
	}
	have_attributes = 1;
	if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited,
	                               (capture ? 5 : 3) * sizeof(HANDLE), NULL, NULL)) {
		err = E_SYSTEM;
		goto finish;
	}
	swprintf(command, (size_t)length + 160, L"\"%ls\" %llu %llu %llu %llu%ls", wide,
	         (unsigned long long)(uintptr_t)inherited[0],
	         (unsigned long long)(uintptr_t)inherited[1],
	         (unsigned long long)(uintptr_t)inherited[2], (unsigned long long)current->byte_count,
	         capture ? L" " LLINK_CAPTURE_ARG : L"");
	startup.StartupInfo.cb = sizeof(startup);
	startup.lpAttributeList = attributes;
	PROCESS_INFORMATION process = {0};
	err = worker_environment(wide, &environment);
	if (err)
		goto finish;
	if (!CreateProcessW(wide, command, NULL, NULL, TRUE,
	                    EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT,
	                    environment, NULL,
	                    &startup.StartupInfo, &process)) {
		err = E_SYSTEM;
		goto finish;
	}
	current->process = process.hProcess;
	current->child = (int)process.dwProcessId;
	CloseHandle(process.hThread);
	CloseHandle(inherited[0]);
	inherited[0] = NULL;
	if (notify_prepare(&current->notify, current->channel)) {
		err = E_SYSTEM;
		goto finish;
	}
	current->write.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
	if (!current->write.hEvent || arm_reply(&current->notify)) {
		err = E_SYSTEM;
		goto finish;
	}
	current->state = LLINK_BUSY;
	current->detail = 0;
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
	if (have_attributes)
		DeleteProcThreadAttributeList(attributes);
	free(attributes);
	free(environment);
	free(wide);
	free(command);
	free(output_path);
	for (int i = 0; i < 5; ++i)
		if (inherited[i] && inherited[i] != INVALID_HANDLE_VALUE)
			CloseHandle(inherited[i]);
	if (err && err != E_STATE)
		stop_child();
	return err;
}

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
	if (current->writing) {
		DWORD size;
		if (!GetOverlappedResult(current->channel, &current->write, &size, FALSE) ||
		    size != sizeof(current->command)) {
			stop_child();
			return E_SYSTEM;
		}
		current->writing = 0;
	}
	memcpy(current->views[0], current->input_data,
	       operation == LLINK_WXF ? (size_t)value : (size_t)current->byte_count);
	current->expected_reply = ++current->request_id;
	current->command = (LLinkCommand){LLINK_MAGIC, (uint32_t)operation, (uint64_t)value,
	                                  (uint64_t)delay, current->request_id};
	atomic_store(&current->notify.job, current->request_id);
	MemoryBarrier();
	ResetEvent(current->write.hEvent);
	DWORD size;
	if (!WriteFile(current->channel, &current->command, sizeof(current->command), &size,
	               &current->write) &&
	    GetLastError() != ERROR_IO_PENDING) {
		stop_child();
		return E_SYSTEM;
	}
	current->writing = 1;
	current->reserved = 1;
	current->state = LLINK_BUSY;
	current->detail = 0;
	current->output_length = 0;
	return 0;
}

#include "llink_api.h"
