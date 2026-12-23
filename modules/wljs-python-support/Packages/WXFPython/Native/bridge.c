#include "llink_ipc.h"
#if defined(__linux__)
#include <sys/mman.h>
#elif defined(__APPLE__)
static int get_mapping(mach_vm_address_t *src, mach_vm_address_t *dst, uint64_t size)
{
    mach_port_array_t ports = NULL;
    mach_msg_type_number_t count = 0;
    task_t task = mach_task_self();
    if (mach_ports_lookup(task, &ports, &count) != KERN_SUCCESS || count < 2) return -1;
    mach_ports_register(task, NULL, 0);
    *src = *dst = 0;
    kern_return_t kr = mach_vm_map(task, src, size, 0, VM_FLAGS_ANYWHERE,
        ports[0], 0, FALSE, VM_PROT_READ, VM_PROT_READ, VM_INHERIT_NONE);
    if (kr == KERN_SUCCESS)
        kr = mach_vm_map(task, dst, size, 0, VM_FLAGS_ANYWHERE, ports[1], 0, FALSE,
            VM_PROT_READ | VM_PROT_WRITE, VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    for (unsigned i = 0; i < count; i++)
        if (ports[i]) mach_port_deallocate(task, ports[i]);
    mach_vm_deallocate(task, (mach_vm_address_t)ports, count * sizeof(*ports));
    return kr != KERN_SUCCESS;
}
#endif

/* One mapping pair per Python process. The OS releases both at exit.
 * The C ABI is independent of CPython's version and NumPy's ABI. */
#ifdef _WIN32
#define API __declspec(dllexport)
#else
#include <fcntl.h>
#define API __attribute__((visibility("default")))
#endif

static llink_channel channel;
static uint64_t capacity;
static const uint64_t *cancel;
static LLinkCommand command;

API uint64_t connect_worker(void **input, void **output, uint64_t size,
                            uintptr_t pipe_handle, uintptr_t in_map, uintptr_t out_map)
{
#ifdef _WIN32
    channel.pipe = (HANDLE)pipe_handle;
    SetHandleInformation(channel.pipe, HANDLE_FLAG_INHERIT, 0);
    channel.read_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    channel.write_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!channel.read_event || !channel.write_event) return 0;
    *input = MapViewOfFile((HANDLE)in_map, FILE_MAP_READ, 0, 0, size);
    *output = MapViewOfFile((HANDLE)out_map, FILE_MAP_WRITE, 0, 0, size);
    CloseHandle((HANDLE)in_map);
    CloseHandle((HANDLE)out_map);
    if (!*input || !*output) return 0;
#else
    (void)pipe_handle; (void)in_map; (void)out_map;
    channel = LLINK_FD;
    if (fcntl(channel, F_SETFD, FD_CLOEXEC)) return 0;
#ifdef __APPLE__
    mach_vm_address_t src, dst;
    int one = 1;
    if (setsockopt(channel, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)) ||
        get_mapping(&src, &dst, size)) return 0;
    *input = (void *)(uintptr_t)src;
    *output = (void *)(uintptr_t)dst;
#else
    *input = mmap(NULL, size, PROT_READ, MAP_SHARED, LLINK_FD + 1, 0);
    *output = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, LLINK_FD + 2, 0);
    close(LLINK_FD + 1);
    close(LLINK_FD + 2);
    if (*input == MAP_FAILED || *output == MAP_FAILED) return 0;
#endif
#endif
    if (size <= LLINK_HEADER) return 0;
    cancel = *input;
    *input = (unsigned char *)*input + LLINK_HEADER;
    capacity = size - LLINK_HEADER;
    return capacity;
}

API uint64_t receive_request(void)
{
    if (llink_receive(channel, &command, sizeof(command)) ||
        command.magic != LLINK_MAGIC || command.operation != LLINK_WXF ||
        command.value > capacity) return 0;
    return command.value;
}

API int interrupt_pending(void)
{
    return command.request_id && __atomic_load_n(cancel, __ATOMIC_ACQUIRE) == command.request_id;
}

API int send_result(uint64_t length)
{
    LLinkReply reply = {LLINK_MAGIC, 0, command.request_id, length};
    __sync_synchronize();
    return length > capacity ? -1 : llink_send(channel, &reply, sizeof(reply));
}

/* Python serializes outbound frames across threads. Send both parts inside
 * one native call so a Python interrupt cannot split an event. */
API int send_event(const void *payload, uint64_t length)
{
    LLinkReply header = {LLINK_EVENT_MAGIC, 0, 0, length};
    if (!length || length > capacity) return -1;
    if (llink_send(channel, &header, sizeof(header))) return -1;
    return llink_send(channel, payload, (size_t)length);
}
