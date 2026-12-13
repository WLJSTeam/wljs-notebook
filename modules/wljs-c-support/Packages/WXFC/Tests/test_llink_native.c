/* OS/backend integration harness. Minimal LibraryLink callbacks replace the
 * kernel; real processes, mappings, notifications and lifetimes are exercised.
 * This complements, and does not replace, tests under a real Wolfram kernel. */
#include "llink.c"
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#ifdef __linux__
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#endif

typedef struct { mint length; unsigned char *data; } MockArray;
static numericarray_data_t array_type(MNumericArray a) { (void)a; return MNumericArray_Type_UBit8; }
static mint array_rank(MNumericArray a) { (void)a; return 1; }
static mint array_length(MNumericArray a) { return ((MockArray *)a)->length; }
static void *array_data(MNumericArray a) { return ((MockArray *)a)->data; }
static void array_disown(MNumericArray a) { (void)a; }
static int tensor_new(mint type, mint rank, const mint *dims, MTensor *out)
{ (void)type; (void)rank; *out = (MTensor)calloc((size_t)*dims, sizeof(mint)); return *out ? 0 : 1; }
static mint *tensor_data(MTensor t) { return (mint *)t; }
static mint no_abort(void) { return 0; }
static void string_disown(char *s) { (void)s; }
typedef struct { int length; mint value[4]; } MockStore;
static DataStore store_new(void) { return (DataStore)calloc(1, sizeof(MockStore)); }
static void store_integer(DataStore d, mint v) { MockStore *s = (MockStore *)d; s->value[s->length++] = v; }
static _Atomic int completed_events, exit_events;
static void event(mint task, char *type, DataStore d)
{ (void)task; if (!strcmp(type, "Completed")) atomic_fetch_add(&completed_events, 1);
  else atomic_fetch_add(&exit_events, 1); free(d); }
static mbool alive_task(mint task) { return task > 0; }
static mint new_task(void) { static mint next; return ++next; }
static mint remove_task(mint task) { (void)task; return 0; }
static struct st_WolframNumericArrayLibrary_Functions arrays = {
    .MNumericArray_getType = array_type, .MNumericArray_getRank = array_rank,
    .MNumericArray_getFlattenedLength = array_length, .MNumericArray_getData = array_data,
    .MNumericArray_disown = array_disown
};
static struct st_WolframIOLibrary_Functions io = {
    .createAsynchronousTaskWithoutThread = new_task, .raiseAsyncEvent = event,
    .asynchronousTaskAliveQ = alive_task, .createDataStore = store_new,
    .DataStore_addInteger = store_integer, .removeAsynchronousTask = remove_task
};
static struct st_WolframLibraryData library = {
    .numericarrayLibraryFunctions = &arrays, .ioLibraryFunctions = &io,
    .MTensor_new = tensor_new, .MTensor_getIntegerData = tensor_data,
    .AbortQ = no_abort, .UTF8String_disown = string_disown
};
static void pause_ms(int ms)
{
#ifdef _WIN32
    Sleep((DWORD)ms);
#else
    struct timespec time = {ms / 1000, (ms % 1000) * 1000000L}; nanosleep(&time, NULL);
#endif
}
static void await_event(_Atomic int *counter, int target)
{ for (int i = 0; i < 500 && atomic_load(counter) < target; ++i) pause_ms(10); assert(atomic_load(counter) >= target); }
static void select_context(mint id)
{ mint old; MArgument a = {.integer = &id}, r = {.integer = &old}; assert(!llSelectContext(&library, 1, &a, r)); }
static mint create_context(void)
{ mint id; MArgument r = {.integer = &id}; assert(!llNewContext(&library, 0, NULL, r)); return id; }
static void start(char *path)
{ mint pid; MArgument a = {.utf8string = &path}, r = {.integer = &pid}; assert(!llStart(&library, 1, &a, r)); assert(pid > 0); }
static void acknowledge(void)
{ mint id = (mint)current->request_id, zero; MArgument a = {.integer = &id}, r = {.integer = &zero}; assert(!llAcknowledge(&library, 1, &a, r)); }
int main(int argc, char **argv)
{
#ifdef __linux__
    int init = getpid() == 1;
    if (init) { mkdir("/proc", 0755); assert(!mount("proc", "/proc", "proc", 0, NULL)); }
#endif
    setbuf(stdout, NULL);
    char *worker = argc > 1 ? argv[1] : "/llink_worker";
    assert(!WolframLibrary_initialize(&library));
    mint contexts[2]; MockArray buffers[2][2]; mint offsets[2][2];
    mint capacity = 65537, allocation = capacity + 2 * ll_page_size();
    for (int c = 0; c < 2; ++c) {
        contexts[c] = create_context(); select_context(contexts[c]);
        for (int b = 0; b < 2; ++b) {
            buffers[c][b] = (MockArray){allocation, malloc((size_t)allocation)};
            assert(buffers[c][b].data); memset(buffers[c][b].data, b ? 17 : 9, (size_t)allocation);
        }
        MNumericArray input = (MNumericArray)&buffers[c][0], output = (MNumericArray)&buffers[c][1];
        MArgument args[3] = {{.numeric = &input}, {.numeric = &output}, {.integer = &capacity}};
        MTensor tensor; MArgument result = {.tensor = &tensor};
        assert(!llBind(&library, 3, args, result));
        offsets[c][0] = ((mint *)tensor)[0] - 1; offsets[c][1] = ((mint *)tensor)[1] - 1;
        free(tensor);
        mint task; MArgument task_result = {.integer = &task};
        assert(!llSubscribe(&library, 0, NULL, task_result));
        start(worker);
        assert(!submit_job(LLINK_ADD, c + 1, 150));
    }
    await_event(&completed_events, 2);
    for (int c = 0; c < 2; ++c) {
        select_context(contexts[c]);
#ifndef _WIN32
        /* Crucial: direct visibility BEFORE wait_worker or any native sync. */
        assert(buffers[c][1].data[offsets[c][1]] == 10 + c);
#endif
        assert(!wait_worker(&library, 1000)); assert(current->state == LLINK_DONE);
        for (mint i = 0; i < capacity; ++i) assert(buffers[c][1].data[offsets[c][1] + i] == 10 + c);
        for (mint i = 0; i < offsets[c][1]; ++i) assert(buffers[c][1].data[i] == 17);
        assert(buffers[c][1].data[offsets[c][1] + capacity] == 17);
        acknowledge();
    }
    puts("PASS concurrent workers, exact data, guards, completion notifications");
    for (int i = 0; i < 100; ++i) {
        select_context(contexts[i % 2]);
        assert(!submit_job(LLINK_FILL, i, 0));
        await_event(&completed_events, i + 3);
        assert(!wait_worker(&library, 1000));
        assert(buffers[i % 2][1].data[offsets[i % 2][1]] == i); acknowledge();
    }
    puts("PASS 100 reused requests and notification rearming");
    unsigned char encoded[] = {'8', ':', 'f', 1, 's', 8, 'M', 'y', 'S', 'y', 'm', 'b', 'o', 'l', 'C', 33};
    for (int c = 0; c < 2; ++c) {
        select_context(contexts[c]);
        MockArray request = {sizeof(encoded), encoded};
        MNumericArray bytes = (MNumericArray)&request;
        mint id, length;
        MArgument a = {.numeric = &bytes}, result = {.integer = &id};
        assert(!llSubmitWXF(&library, 1, &a, result));
        await_event(&completed_events, 103 + c);
        a.integer = &id; result.integer = &length;
        assert(!llOutputLength(&library, 1, &a, result));
        assert(length == 4);
        assert(!memcmp(buffers[c][1].data + offsets[c][1], "8:C!", 4));
        acknowledge();
    }
    puts("PASS WXF submission, exact output lengths and result bytes");

    select_context(contexts[0]);
    assert(!submit_job(LLINK_WRITE_INPUT, 0, 0)); await_event(&exit_events, 1);
    assert(!wait_worker(&library, 1000)); assert(current->state == LLINK_CRASHED);
    assert(!memcmp(buffers[0][0].data + offsets[0][0], encoded, sizeof(encoded)));
    acknowledge(); start(worker);
    assert(!submit_job(LLINK_FILL, 77, 0)); await_event(&completed_events, 105);
    assert(!wait_worker(&library, 1000)); acknowledge();
    puts("PASS read-only input enforcement, crash notification and restart");
    assert(!submit_job(LLINK_EXIT, 7, 0)); await_event(&exit_events, 2);
    assert(!wait_worker(&library, 1000)); assert(current->state == LLINK_EXITED && current->detail == 7);
    acknowledge(); start(worker);
    assert(!submit_job(LLINK_FILL, 1, 60000));
    select_context(contexts[1]); assert(!submit_job(LLINK_FILL, 2, 60000));
    WolframLibrary_uninitialize(&library);
    assert(buffers[0][1].data[offsets[0][1]] == 77);
    for (int c = 0; c < 2; ++c) for (int b = 0; b < 2; ++b) free(buffers[c][b].data);
    puts("PASS normal exit, unload of busy workers, surviving aliases, allocator free");
    puts("PASS native host integration");
#ifdef __linux__
    if (init) { sync(); reboot(RB_POWER_OFF); }
#endif
    return 0;
}
