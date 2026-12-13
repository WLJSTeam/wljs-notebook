/* cCompile adds the persistent worker's main and IPC runtime automatically. */
#include "wxfc.h"
#include <stdlib.h>

static WxfValue plus_one(WxfArgs *args, uint32_t argc)
{
    if (argc != 1) abort();
    int64_t value = wxf_next_int(args);
    if (value == INT64_MAX) abort();
    return wxf_int(value + 1);
}

static const WxfBinding bindings[] = {
    {"Global`PlusOne", plus_one}, {"PlusOne", plus_one}
};
