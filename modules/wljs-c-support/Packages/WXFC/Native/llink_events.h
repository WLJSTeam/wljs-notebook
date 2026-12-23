/* Shared by the POSIX and Windows LibraryLink observers. */
static void notify_emit(LLinkNotify *n, char *event, uint64_t job, int status, int code,
                        uint64_t length)
{
	if (!n->task || atomic_load(&n->stopping) || !notify_io->asynchronousTaskAliveQ(n->task))
		return;
	DataStore data = notify_io->createDataStore();
	if (!data)
		return;
	notify_io->DataStore_addInteger(data, (mint)job);
	notify_io->DataStore_addInteger(data, status);
	notify_io->DataStore_addInteger(data, code);
	notify_io->DataStore_addInteger(data, (mint)length);
	notify_io->raiseAsyncEvent(n->task, event, data);
}

static void notify_exited(LLinkNotify *n, int pid, uint64_t job, int status, int code)
{
	if (atomic_exchange(&n->dead_pid, (int)pid) != (int)pid)
		notify_emit(n, status == LLINK_CRASHED ? "Crashed" : "Exited", job, status, code, 0);
}
static void notify_raised(LLinkNotify *n, LLinkFrame *frame)
{
	if (!n->task || atomic_load(&n->stopping) || !notify_io->asynchronousTaskAliveQ(n->task))
		return;
	DataStore data = notify_io->createDataStore();
	if (data) {
		frame->name[frame->header.output_length] = 0;
		notify_io->DataStore_addString(data, frame->name);
		notify_io->raiseAsyncEvent(n->task, "Raised", data);
	}
}

static size_t frame_size(const LLinkReply *header)
{
	if (header->magic == LLINK_MAGIC)
		return sizeof(*header);
	if (header->magic == LLINK_EVENT_MAGIC && header->output_length > 0 &&
	    header->output_length <= LLINK_EVENT_ID_MAX)
		return sizeof(*header) + (size_t)header->output_length;
	return 0;
}

/* Called with the reader lock held. The kernel can take a completion even
 * after the observer has moved on to subsequent idle notifications. */
static void dispatch_frame(LLinkNotify *n, size_t received)
{
	LLinkReply *header = &n->frame.header;
	if (received < sizeof(*header) || received != frame_size(header)) {
		n->reply = (LLinkReply){0}; /* Report a protocol error to the kernel. */
		n->has_reply = 1;
	} else if (header->magic == LLINK_EVENT_MAGIC) {
		notify_raised(n, &n->frame);
	} else {
		n->reply = *header;
		n->has_reply = 1;
		if (header->request_id)
			notify_emit(n, "Completed", header->request_id, LLINK_DONE, header->result,
			            header->output_length);
	}
}
