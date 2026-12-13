#include "wxfc.h"

/* Test assertions must run even when the compiler defines NDEBUG at -O3. */
#undef NDEBUG
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <signal.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

#define SIZE(s) (sizeof(s) - 1)
#define LIST "\x66"
#define LIST_HEAD "s\4List"

static const char packed_call[] =
    "8:f\1s\6Packed\xc1\1\1\2\0\x80\xff\x7f";
static const char ragged[] =
    "8:" LIST "\4" LIST_HEAD
         LIST "\0" LIST_HEAD
         LIST "\2" LIST_HEAD "C\1C\2"
         LIST "\1" LIST_HEAD "C\3"
         LIST "\0" LIST_HEAD;
static const char empty_numeric[] = "8:\xc2\x10\1\0";
static const char empty_list[] = "8:" LIST "\0" LIST_HEAD;

static WxfValue first(WxfArgs *args, uint32_t argc)
{
    assert(argc == 3);
    return wxf_int(wxf_next_int(args));
}

static WxfValue count_string(WxfArgs *args, uint32_t argc)
{
    assert(argc == 1);
    return wxf_int((int64_t)strlen(wxf_next_string(args)));
}

static WxfValue sum(WxfArgs *args, uint32_t argc)
{
    int64_t result = 0;
    for (uint32_t i = 0; i < argc; ++i)
        result += wxf_next_int(args);
    return wxf_int(result);
}

static WxfValue packed(WxfArgs *args, uint32_t argc)
{
    assert(argc == 1);
    const WxfArray *array = wxf_next_array(args);
    assert(array->data == packed_call + SIZE(packed_call) - 4);
    assert(array->count == 2 && array->rank == 1 && array->dims[0] == 2);
    assert(array->wire_order && array->type == WXF_I16);
    assert(wxf_array_int(array, 0) == INT16_MIN);
    assert(wxf_array_int(array, 1) == INT16_MAX);
    int16_t native[2];
    wxf_array_copy_native(array, native);
    assert(native[0] == INT16_MIN && native[1] == INT16_MAX);
    return wxf_array(array);
}

static WxfValue make_array(WxfArgs *args, uint32_t argc)
{
    assert(argc == 0);
    uint64_t *data = wxf_alloc(args, 2 * sizeof(*data));
    data[0] = 0;
    data[1] = UINT64_MAX;
    uint32_t dims[] = {1, 2};
    return wxf_make_array(args, WXF_U64, data, 2, dims);
}

static unsigned char *expected_payload;
static WxfValue output_bytes(WxfArgs *args, uint32_t argc)
{
    assert(argc == 0);
    uint32_t dims[] = {2, 128};
    void *payload;
    WxfValue result = wxf_output_array(args, WXF_U8, 2, dims, &payload);
    assert(payload == expected_payload);
    uint8_t *bytes = payload;
    for (unsigned i = 0; i < 256; ++i)
        bytes[i] = (uint8_t)i;
    /* The writes already reached output, and dimensions are independently owned. */
    assert(expected_payload[255] == 255);
    dims[0] = 99;
    assert(result.as.array->dims[0] == 2);
    return result;
}

static WxfValue output_reals(WxfArgs *args, uint32_t argc)
{
    assert(argc == 0);
    uint32_t dims[] = {2};
    void *payload;
    WxfValue result = wxf_output_array(args, WXF_F64, 1, dims, &payload);
    assert((uintptr_t)payload % _Alignof(double) == 0);
    if (expected_payload)
        assert(payload == expected_payload);
    double *values = payload;
    values[0] = 1.25;
    values[1] = -2.5;
    return result;
}

static WxfValue output_empty(WxfArgs *args, uint32_t argc)
{
    assert(argc == 0);
    uint32_t dims[] = {0};
    void *payload;
    return wxf_output_array(args, WXF_U8, 1, dims, &payload);
}

static unsigned misuse;
static WxfValue output_invalid(WxfArgs *args, uint32_t argc)
{
    (void)argc;
    uint32_t dims[] = {2, UINT32_MAX};
    void *payload;
    if (misuse == 4)
        return wxf_output_array(args, WXF_U8, 2, dims, &payload);
    WxfValue result = wxf_output_array(args, WXF_U8, 1, dims, &payload);
    if (misuse == 1)
        return wxf_output_array(args, WXF_U8, 1, dims, &payload);
    if (misuse == 2)
        return wxf_int(0);
    if (misuse == 5)
        return wxf_make_array(args, WXF_U8, payload, 1, dims);
    return result;
}

static const WxfBinding bindings[] = {
    /* First and Packed start at the same slot in the 16-slot table. */
    {"First", first}, {"Count", count_string}, {"Sum", sum},
    {"Packed", packed}, {"Make", make_array},
    {"Bytes", output_bytes}, {"Reals", output_reals}, {"Empty", output_empty},
    {"Invalid", output_invalid}
};
static WxfSlot slots[16];

static void check(const char *input, size_t in_size, const char *expected,
                  size_t out_size, void *scratch, size_t scratch_size)
{
    unsigned char output[128];
    size_t used = wxf_eval(input, in_size, scratch, scratch_size,
                           output, sizeof(output), slots, 16);
    assert(used == out_size && memcmp(output, expected, used) == 0);
}

#define CHECK(input, expected, scratch, cap) \
    check(input, SIZE(input), expected, SIZE(expected), scratch, cap)

int main(void)
{
    wxf_dispatch_init(slots, 16, bindings, sizeof(bindings) / sizeof(bindings[0]));
    void *scratch = malloc(512);
    assert(scratch);
    const char min64[] = "8:L\0\0\0\0\0\0\0\x80";
    const char max64[] = "8:L\xff\xff\xff\xff\xff\xff\xff\x7f";
    const char negative_zero[] = "8:r\0\0\0\0\0\0\0\x80";
    CHECK(min64, min64, NULL, 0);
    CHECK(max64, max64, NULL, 0);
    CHECK(negative_zero, negative_zero, NULL, 0);
    CHECK("8:f\2s\3Sumf\3s\5FirstC\7f\1s\5NeverC\10S\1xC\11",
          "8:C\20", NULL, 0);
    CHECK("8:f\2s\3Sumf\1s\5CountS\5hellof\1s\5CountS\5world",
          "8:C\12", scratch, 6);
    CHECK(packed_call, "8:\xc1\1\1\2\0\x80\xff\x7f", scratch, 96);
    CHECK("8:f\0s\4Make",
          "8:\xc2\x13\2\1\2\0\0\0\0\0\0\0\0\xff\xff\xff\xff\xff\xff\xff\xff",
          scratch, 96);
    CHECK(ragged, ragged, scratch, 512);
    CHECK(empty_numeric, empty_list, scratch, 96);
    CHECK("8:f\0s\5Empty", empty_list, scratch, 96);
    /* A 256-byte payload fits with only 96 bytes of scratch, including metadata.
     * Exercise exact capacity, nontrivial dimension varints and buffer reuse. */
    const char bytes_call[] = "8:f\0s\5Bytes";
    const char bytes_header[] = "8:\xc2\x10\2\2\x80\1";
    unsigned char bytes_output[SIZE(bytes_header) + 256 + 1];
    expected_payload = bytes_output + SIZE(bytes_header);
    for (unsigned repeat = 0; repeat < 2; ++repeat) {
        memset(bytes_output, 0xee, sizeof(bytes_output));
        size_t used = wxf_eval(bytes_call, SIZE(bytes_call), scratch, 96,
                              bytes_output, sizeof(bytes_output) - 1, slots, 16);
        assert(used == sizeof(bytes_output) - 1);
        assert(memcmp(bytes_output, bytes_header, SIZE(bytes_header)) == 0);
        for (unsigned i = 0; i < 256; ++i)
            assert(expected_payload[i] == (uint8_t)i);
        assert(bytes_output[used] == 0xee);
    }
    /* Native double stores must remain aligned for every output-buffer offset.
     * Only the correctly aligned WXF payload can use the direct path. */
    const char reals_call[] = "8:f\0s\5Reals";
    const char reals_result[] = "8:\xc1\x23\1\2"
        "\0\0\0\0\0\0\xf4\x3f\0\0\0\0\0\0\4\xc0";
    unsigned char *real_output = malloc(64);
    assert(real_output);
    uint16_t endian = 1;
    for (unsigned offset = 0; offset < 8; ++offset) {
        unsigned char *output = real_output + offset;
        expected_payload = (*(unsigned char *)&endian && (uintptr_t)(output + 6) % 8 == 0)
            ? output + 6 : NULL;
        memset(real_output, 0xee, 64);
        size_t used = wxf_eval(reals_call, SIZE(reals_call), scratch, 128,
                              output, SIZE(reals_result), slots, 16);
        assert(used == SIZE(reals_result));
        assert(memcmp(output, reals_result, used) == 0);
        assert(output[used] == 0xee);
    }
    free(real_output);
#ifndef _WIN32
    /* Contract/capacity violations abort in both checked and trusted builds. */
    for (misuse = 0; misuse < 6; ++misuse) {
        pid_t child = fork();
        assert(child >= 0);
        if (!child) {
            struct rlimit no_core = {0, 0};
            setrlimit(RLIMIT_CORE, &no_core);
            (void)freopen("/dev/null", "w", stderr);
            const char nested[] = "8:f\1s\3Sumf\0s\7Invalid";
            const char top[] = "8:f\0s\7Invalid";
            const char *input = misuse == 0 ? nested : top;
            size_t length = misuse == 0 ? SIZE(nested) : SIZE(top);
            unsigned char output[128];
            (void)wxf_eval(input, length, scratch, 512, output,
                           misuse == 3 ? 7 : sizeof(output), slots, 16);
            _exit(0);
        }
        int status;
        assert(waitpid(child, &status, 0) == child);
        assert(WIFSIGNALED(status) && WTERMSIG(status) == SIGABRT);
    }
#endif
    CHECK("8:" LIST "\2" LIST_HEAD
               LIST "\0" LIST_HEAD
               LIST "\1" LIST_HEAD LIST "\0" LIST_HEAD,
          "8:" LIST "\2" LIST_HEAD
               LIST "\0" LIST_HEAD
               LIST "\1" LIST_HEAD LIST "\0" LIST_HEAD,
          scratch, 512);
    free(scratch);
    return 0;
}
