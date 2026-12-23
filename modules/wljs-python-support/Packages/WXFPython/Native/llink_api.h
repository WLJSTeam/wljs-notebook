/* Shared LibraryLink API; platform hosts define storage and transport operations. */
/* Bump when loader signatures or the worker protocol change. */
DLLEXPORT int llABI(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib; (void)args;
    if (argc) return E_ARGUMENT;
    MArgument_setInteger(result, 4); return 0;
}
DLLEXPORT int llZeroCopy(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib; (void)args;
    if (argc) return E_ARGUMENT;
#ifdef _WIN32
    MArgument_setInteger(result, 0);
#else
    MArgument_setInteger(result, 1);
#endif
    return 0;
}
DLLEXPORT mint WolframLibrary_getVersion(void) { return WolframLibraryVersion; }
DLLEXPORT int WolframLibrary_initialize(WolframLibraryData lib)
{
    notify_io = lib->ioLibraryFunctions;
    event_arrays = lib->numericarrayLibraryFunctions;
    return 0;
}
DLLEXPORT void WolframLibrary_uninitialize(WolframLibraryData lib)
{
    while (hosts) {
        current = hosts; hosts = hosts->next;
        release_binding(lib); free(current);
    }
    current = &default_host; release_binding(lib);
}

DLLEXPORT int llNewContext(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib; (void)args;
    if (argc || next_context == INT64_MAX) return E_ARGUMENT;
    Host *host = malloc(sizeof(*host));
    if (!host) return E_MEMORY;
    *host = (Host)HOST_INIT;
    host->id = ++next_context; host->next = hosts; hosts = host;
    MArgument_setInteger(result, host->id); return 0;
}
DLLEXPORT int llSelectContext(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib;
    if (argc != 1) return E_ARGUMENT;
    mint id = MArgument_getInteger(args[0]);
    Host *host = id ? hosts : &default_host;
    while (host && host->id != id) host = host->next;
    if (!host) return E_STATE;
    MArgument_setInteger(result, current->id); current = host; return 0;
}
DLLEXPORT int llFreeContext(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    if (argc != 1) return E_ARGUMENT;
    mint id = MArgument_getInteger(args[0]);
    Host **link = &hosts;
    while (*link && (*link)->id != id) link = &(*link)->next;
    if (!*link) return E_STATE;
    Host *host = *link, *previous = current;
    *link = host->next; current = host; release_binding(lib);
    current = previous == host ? &default_host : previous;
    free(host); MArgument_setInteger(result, 0); return 0;
}
/* Allocate bytes directly, avoiding a temporary machine-integer WL list. */
DLLEXPORT int llNewBuffer(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    if (argc != 1) return E_ARGUMENT;
    mint size = MArgument_getInteger(args[0]);
    if (size <= 0) return E_SIZE;
    MNumericArray array;
    int err = lib->numericarrayLibraryFunctions->MNumericArray_new(MNumericArray_Type_UBit8, 1, &size, &array);
    if (err) return err;
    memset(lib->numericarrayLibraryFunctions->MNumericArray_getData(array), 0, (size_t)size);
    MArgument_setMNumericArray(result, array); return 0;
}

DLLEXPORT int llPageSize(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib; (void)args;
    if (argc != 0) return E_ARGUMENT;
    MArgument_setInteger(result, ll_page_size()); return 0;
}

static int load_input(WolframLibraryData lib, MNumericArray bytes, mint *loaded)
{
    if (!current->arrays[0] || current->reserved || current->state == LLINK_BUSY) return E_STATE;
    WolframNumericArrayLibrary_Functions f = lib->numericarrayLibraryFunctions;
    mint length = f->MNumericArray_getFlattenedLength(bytes);
    if (f->MNumericArray_getType(bytes) != MNumericArray_Type_UBit8 || f->MNumericArray_getRank(bytes) != 1)
        return E_ARGUMENT;
    if (length <= 0 || (uint64_t)length + LLINK_HEADER > current->byte_count) return E_SIZE;
    /* Explicit staging copy: BinarySerialize allocates a fresh WL object. */
    __atomic_store_n((uint64_t *)current->input_data, 0, __ATOMIC_RELEASE);
    memmove(current->input_data + LLINK_HEADER, f->MNumericArray_getData(bytes), (size_t)length);
    current->loaded_length = (uint64_t)length;
    *loaded = length; return 0;
}
DLLEXPORT int llSubmitWXF(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    if (argc != 1) return E_ARGUMENT;
    int err = reap(); if (err) return err;
    if (current->child <= 0) return E_STATE;
    mint length;
    err = load_input(lib, MArgument_getMNumericArray(args[0]), &length);
    if (!err) err = submit_job(length);
    if (!err) MArgument_setInteger(result, (mint)current->request_id);
    return err;
}
DLLEXPORT int llInterrupt(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib;
    if (argc != 1) return E_ARGUMENT;
    uint64_t id = (uint64_t)MArgument_getInteger(args[0]);
    MArgument_setInteger(result, 0);
    if (!current->reserved || current->state != LLINK_BUSY ||
        current->child <= 0 || current->request_id != id) return 0;
    uint64_t *cancel = (uint64_t *)current->input_data;
    if (__atomic_load_n(cancel, __ATOMIC_ACQUIRE) == id) return 0;
    __atomic_store_n(cancel, id, __ATOMIC_RELEASE);
#ifdef _WIN32
    if (!SetEvent(current->interrupt)) return E_SYSTEM;
#else
    if (kill(current->child, SIGINT)) return E_SYSTEM;
#endif
    MArgument_setInteger(result, 1);
    return 0;
}
DLLEXPORT int llOutputLength(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    if (argc != 1) return E_ARGUMENT;
    int err = wait_worker(lib, 0); if (err) return err;
    if (!current->reserved || (uint64_t)MArgument_getInteger(args[0]) != current->request_id || current->state != LLINK_DONE || current->detail || !current->output_length)
        return E_STATE;
    MArgument_setInteger(result, (mint)current->output_length); return 0;
}
DLLEXPORT int llAcknowledge(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    if (argc != 1) return E_ARGUMENT;
    int err = wait_worker(lib, 0); if (err) return err;
    if (!current->reserved || (uint64_t)MArgument_getInteger(args[0]) != current->request_id || current->state == LLINK_BUSY) return E_STATE;
    current->reserved = 0; current->output_length = 0;
    atomic_store(&current->notify.job, 0);
    if (current->child > 0) current->state = LLINK_READY;
    MArgument_setInteger(result, 0); return 0;
}
DLLEXPORT int llSubscribe(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib; (void)args;
    if (argc) return E_ARGUMENT;
    if (!current->arrays[0] || current->reserved) return E_STATE;
    notify_release(&current->notify);
    current->notify.task = notify_io->createAsynchronousTaskWithoutThread();
    if (current->notify.task <= 0) { current->notify.task = 0; return E_SYSTEM; }
    if (current->child > 0 && notify_start(&current->notify, current->child, current->channel)) { notify_release(&current->notify); return E_SYSTEM; }
    MArgument_setInteger(result, current->notify.task); return 0;
}
DLLEXPORT int llStop(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
    (void)lib; (void)args;
    if (argc != 0) return E_ARGUMENT;
    stop_child(); current->detail = 0; MArgument_setInteger(result, current->state); return 0;
}
