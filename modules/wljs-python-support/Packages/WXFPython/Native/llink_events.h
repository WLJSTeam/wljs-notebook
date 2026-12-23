/* Each event owns its WXF bytes until the asynchronous WL callback receives
 * them. Only command results refer to the reusable shared output mapping. */
static WolframNumericArrayLibrary_Functions event_arrays;
typedef struct {
    LLinkReply header, reply;
    MNumericArray body;
    size_t used, capacity;
    int has_reply, broken;
} LLinkReader;

static void reset_reader(LLinkReader *r, size_t capacity)
{
    if (r->body) event_arrays->MNumericArray_free(r->body);
    *r = (LLinkReader){.capacity = capacity};
}

static size_t read_buffer(LLinkReader *r, void **buffer)
{
    size_t size = sizeof(r->header);
    unsigned char *start = (unsigned char *)&r->header;
    if (r->body) {
        size = (size_t)r->header.output_length;
        start = event_arrays->MNumericArray_getData(r->body);
    }
    *buffer = start + r->used;
    return size - r->used;
}

static int task_alive(mint task)
{
    return task > 0 && notify_io->asynchronousTaskAliveQ(task);
}

static void notify_status(mint task, char *event, uint64_t job, int status, int code, uint64_t length)
{
    if (!task_alive(task)) return;
    DataStore data = notify_io->createDataStore();
    if (!data) return;
    notify_io->DataStore_addInteger(data, (mint)job);
    notify_io->DataStore_addInteger(data, status);
    notify_io->DataStore_addInteger(data, code);
    notify_io->DataStore_addInteger(data, (mint)length);
    notify_io->raiseAsyncEvent(task, event, data);
}

/* Both OS backends consume the header first, then exactly its declared body.
 * The reader lock protects partial reads and the one outstanding completion. */
static int consume_bytes(LLinkReader *r, size_t count, mint task)
{
    LLinkReply *h = &r->header;
    r->used += count;
    if (r->body) {
        if (r->used < h->output_length) return 0;
        DataStore data = task_alive(task) ? notify_io->createDataStore() : NULL;
        if (data) {
            notify_io->DataStore_addMNumericArray(data, r->body);
            notify_io->raiseAsyncEvent(task, "Raised", data);
        } else {
            event_arrays->MNumericArray_free(r->body);
        }
        r->body = NULL;
    } else {
        if (r->used < sizeof(*h)) return 0;
        if (h->magic == LLINK_EVENT_MAGIC && h->output_length && h->output_length <= r->capacity) {
            mint length = (mint)h->output_length;
            if (event_arrays->MNumericArray_new(MNumericArray_Type_UBit8, 1, &length, &r->body)) goto failed;
        } else if (h->magic == LLINK_MAGIC) {
            r->reply = *h;
            r->has_reply = 1;
            if (h->request_id)
                notify_status(task, "Completed", h->request_id, LLINK_DONE, h->result, h->output_length);
        } else goto failed;
    }
    r->used = 0;
    return 0;
failed:
    r->broken = 1;
    notify_status(task, "TransportError", 0, 0, 0, 0);
    return -1;
}
