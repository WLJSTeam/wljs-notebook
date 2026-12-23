/* Shared LibraryLink API; platform hosts define storage and transport operations. */
/* Bump when loader signatures or the worker protocol change. */
DLLEXPORT int llABI(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc)
		return E_ARGUMENT;
	MArgument_setInteger(result, 2);
	return 0;
}

DLLEXPORT int llStart(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	char *path = MArgument_getUTF8String(args[0]);
	int err = start_worker(lib, path, NULL, result);
	lib->UTF8String_disown(path);
	return err;
}

DLLEXPORT int llStartWithOutput(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 2)
		return E_ARGUMENT;
	char *path = MArgument_getUTF8String(args[0]);
	char *capture = MArgument_getUTF8String(args[1]);
	int err = start_worker(lib, path, capture, result);
	lib->UTF8String_disown(capture);
	lib->UTF8String_disown(path);
	return err;
}

DLLEXPORT int llZeroCopy(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc)
		return E_ARGUMENT;
#ifdef _WIN32
	MArgument_setInteger(result, 0);
#else
	MArgument_setInteger(result, 1);
#endif
	return 0;
}

DLLEXPORT mint WolframLibrary_getVersion(void)
{
	return WolframLibraryVersion;
}

DLLEXPORT int WolframLibrary_initialize(WolframLibraryData lib)
{
	notify_io = lib->ioLibraryFunctions;
	return 0;
}

DLLEXPORT void WolframLibrary_uninitialize(WolframLibraryData lib)
{
	while (hosts) {
		current = hosts;
		hosts = hosts->next;
		release_binding(lib);
		free(current);
	}
	current = &default_host;
	release_binding(lib);
}

DLLEXPORT int llNewContext(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc || next_context == INT64_MAX)
		return E_ARGUMENT;
	Host *host = malloc(sizeof(*host));
	if (!host)
		return E_MEMORY;
	*host = (Host)HOST_INIT;
	host->id = ++next_context;
	host->next = hosts;
	hosts = host;
	MArgument_setInteger(result, host->id);
	return 0;
}

DLLEXPORT int llSelectContext(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	if (argc != 1)
		return E_ARGUMENT;
	mint id = MArgument_getInteger(args[0]);
	Host *host = id ? hosts : &default_host;
	while (host && host->id != id)
		host = host->next;
	if (!host)
		return E_STATE;
	MArgument_setInteger(result, current->id);
	current = host;
	return 0;
}

DLLEXPORT int llFreeContext(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	mint id = MArgument_getInteger(args[0]);
	Host **link = &hosts;
	while (*link && (*link)->id != id)
		link = &(*link)->next;
	if (!*link)
		return E_STATE;
	Host *host = *link, *previous = current;
	*link = host->next;
	current = host;
	release_binding(lib);
	current = previous == host ? &default_host : previous;
	free(host);
	MArgument_setInteger(result, 0);
	return 0;
}

/* Allocate bytes directly, avoiding a temporary machine-integer WL list. */
DLLEXPORT int llNewBuffer(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	mint size = MArgument_getInteger(args[0]);
	if (size <= 0)
		return E_SIZE;
	MNumericArray array;
	int err = lib->numericarrayLibraryFunctions->MNumericArray_new(MNumericArray_Type_UBit8, 1,
	                                                               &size, &array);
	if (err)
		return err;
	memset(lib->numericarrayLibraryFunctions->MNumericArray_getData(array), 0, (size_t)size);
	MArgument_setMNumericArray(result, array);
	return 0;
}

DLLEXPORT int llPageSize(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc != 0)
		return E_ARGUMENT;
	MArgument_setInteger(result, ll_page_size());
	return 0;
}

DLLEXPORT int llSubmit(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	if (argc != 3)
		return E_ARGUMENT;
	int err = submit_job(MArgument_getInteger(args[0]), MArgument_getInteger(args[1]),
	                     MArgument_getInteger(args[2]));
	if (!err)
		MArgument_setInteger(result, LLINK_BUSY);
	return err;
}

DLLEXPORT int llInvoke(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	if (argc != 1)
		return E_ARGUMENT;
	int err = submit_job(LLINK_WXF, MArgument_getInteger(args[0]), 0);
	if (!err)
		MArgument_setInteger(result, (mint)current->request_id);
	return err;
}

static int load_input(WolframLibraryData lib, MNumericArray bytes, mint *loaded)
{
	if (!current->arrays[0] || current->reserved || current->state == LLINK_BUSY)
		return E_STATE;
	WolframNumericArrayLibrary_Functions f = lib->numericarrayLibraryFunctions;
	mint length = f->MNumericArray_getFlattenedLength(bytes);
	if (f->MNumericArray_getType(bytes) != MNumericArray_Type_UBit8 ||
	    f->MNumericArray_getRank(bytes) != 1)
		return E_ARGUMENT;
	if (length <= 0 || (uint64_t)length > current->byte_count)
		return E_SIZE;
	/* Explicit staging copy: ExportByteArray allocates a fresh WL object. */
	memmove(current->input_data, f->MNumericArray_getData(bytes), (size_t)length);
	current->loaded_length = (uint64_t)length;
	*loaded = length;
	return 0;
}

DLLEXPORT int llLoadInput(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	mint length;
	int err = load_input(lib, MArgument_getMNumericArray(args[0]), &length);
	if (!err)
		MArgument_setInteger(result, length);
	return err;
}

DLLEXPORT int llSubmitWXF(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	int err = reap();
	if (err)
		return err;
	if (current->child <= 0)
		return E_STATE;
	mint length;
	err = load_input(lib, MArgument_getMNumericArray(args[0]), &length);
	if (!err)
		err = submit_job(LLINK_WXF, length, 0);
	if (!err)
		MArgument_setInteger(result, (mint)current->request_id);
	return err;
}

DLLEXPORT int llRequestID(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc)
		return E_ARGUMENT;
	MArgument_setInteger(result, (mint)current->request_id);
	return 0;
}

DLLEXPORT int llOutputLength(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	int err = wait_worker(lib, 0);
	if (err)
		return err;
	if (!current->reserved || (uint64_t)MArgument_getInteger(args[0]) != current->request_id ||
	    current->state != LLINK_DONE || current->detail || !current->output_length)
		return E_STATE;
	MArgument_setInteger(result, (mint)current->output_length);
	return 0;
}

DLLEXPORT int llAcknowledge(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	int err = wait_worker(lib, 0);
	if (err)
		return err;
	if (!current->reserved || (uint64_t)MArgument_getInteger(args[0]) != current->request_id ||
	    current->state == LLINK_BUSY)
		return E_STATE;
	current->reserved = 0;
	current->output_length = 0;
	atomic_store(&current->notify.job, 0);
	if (current->child > 0)
		current->state = LLINK_READY;
	MArgument_setInteger(result, 0);
	return 0;
}

DLLEXPORT int llSubscribe(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc)
		return E_ARGUMENT;
	if (!current->arrays[0] || current->reserved)
		return E_STATE;
	notify_release(&current->notify);
	current->notify.task = notify_io->createAsynchronousTaskWithoutThread();
	if (current->notify.task <= 0) {
		current->notify.task = 0;
		return E_SYSTEM;
	}
	if (current->child > 0 && notify_start(&current->notify, current->child, current->channel)) {
		notify_release(&current->notify);
		return E_SYSTEM;
	}
	MArgument_setInteger(result, current->notify.task);
	return 0;
}

DLLEXPORT int llWait(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	if (argc != 1)
		return E_ARGUMENT;
	int err = wait_worker(lib, MArgument_getInteger(args[0]));
	if (!err)
		MArgument_setInteger(result, current->state);
	return err;
}

DLLEXPORT int llDetail(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc != 0)
		return E_ARGUMENT;
	MArgument_setInteger(result, current->detail);
	return 0;
}

DLLEXPORT int llStop(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc != 0)
		return E_ARGUMENT;
	stop_child();
	current->detail = 0;
	MArgument_setInteger(result, current->state);
	return 0;
}

DLLEXPORT int llRelease(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)args;
	if (argc != 0)
		return E_ARGUMENT;
	release_binding(lib);
	current->detail = 0;
	MArgument_setInteger(result, 0);
	return 0;
}

DLLEXPORT int llWorkerPID(WolframLibraryData lib, mint argc, MArgument *args, MArgument result)
{
	(void)lib;
	(void)args;
	if (argc)
		return E_ARGUMENT;
	int err = reap();
	if (err)
		return err;
	MArgument_setInteger(result, current->child > 0 ? current->child : 0);
	return 0;
}
