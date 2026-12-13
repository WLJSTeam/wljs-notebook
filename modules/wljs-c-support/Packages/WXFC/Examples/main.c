#include "wxfc_examples.h"

#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

static void fail(const char *message)
{
    fprintf(stderr, "wxfc: %s\n", message);
    exit(EXIT_FAILURE);
}

static void *allocate(size_t bytes)
{
    void *result = malloc(bytes ? bytes : 1);
    if (!result)
        fail("could not allocate file or work buffer");
    return result;
}

static size_t work_capacity(const char *arg)
{
    char *end;
    const size_t mib = 1024 * 1024;
    errno = 0;
    unsigned long long units = strtoull(arg, &end, 10);
    if (arg[0] < '0' || arg[0] > '9' || *end || errno || !units ||
        units > SIZE_MAX / mib)
        fail("buffer size must be a positive number of MiB");
    return (size_t)units * mib;
}

int main(int argc, char **argv)
{
    if (argc < 3 || argc > 5)
        fail("usage: wxfc input.wxf output.wxf [scratch-MiB [output-MiB]]");

    size_t scratch_size = work_capacity(argc >= 4 ? argv[3] : "64");
    size_t output_size = work_capacity(argc == 5 ? argv[4] : "64");
    FILE *source = fopen(argv[1], "rb");
    if (!source || fseek(source, 0, SEEK_END))
        fail("could not open or seek input file");
    long length = ftell(source);
    if (length < 0 || (uintmax_t)length > SIZE_MAX || fseek(source, 0, SEEK_SET))
        fail("could not determine input size");
    size_t input_size = (size_t)length;
    void *input = allocate(input_size);
    if (fread(input, 1, input_size, source) != input_size || fclose(source))
        fail("could not finish reading input file");

    void *scratch = allocate(scratch_size);
    void *output = allocate(output_size);
    WxfSlot slots[16];
    wxf_dispatch_init(slots, 16, bindings, sizeof(bindings) / sizeof(bindings[0]));
    size_t used = wxf_eval(input, input_size, scratch, scratch_size,
                           output, output_size, slots, 16);

    FILE *target = fopen(argv[2], "wb");
    if (!target || fwrite(output, 1, used, target) != used || fclose(target))
        fail("could not write output file");

    free(output);
    free(scratch);
    free(input);
    return EXIT_SUCCESS;
}
