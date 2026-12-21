---
title: C cells in WLJS
desc: Compile C callbacks in a .c cell and call them from Wolfram Language with CEvaluate or CEvaluateAsync.
---

# C cells

Put `.c` alone on the first line of an input cell. Evaluation uses a C11-compatible
compiler such as Zig and displays the worker's process ID. A successful compilation
replaces the notebook's previous C worker. Keep callbacks that must coexist in one cell.

```c
.c
#include <stdlib.h>

static WxfValue difference(WxfArgs *args, uint32_t argc) {
    if (argc != 2) abort();
    double left = wxf_next_real(args);
    double right = wxf_next_real(args);
    return wxf_real(left - right);
}
```

The cell registers the callback by name. Leave the corresponding Wolfram symbol
undefined and call it in a Wolfram Language cell in the same notebook.

```wolfram
CEvaluate[difference[7.0, difference[5.0, 3.0]]]
(* 5.0 *)
```

## Reading arguments and returning data

Check `argc` first. Each reader consumes one argument and evaluates a nested
registered call on demand. Put successive reads in separate statements to preserve
argument order. The checked worker expects the matching Wolfram type, so pass a
machine real such as `7.0` to `wxf_next_real`.

| Wolfram argument | Reader | Return constructor |
| --- | --- | --- |
| Signed 64-bit integer | `wxf_next_int(args)` | `wxf_int(value)` |
| Machine real | `wxf_next_real(args)` | `wxf_real(value)` |
| UTF-8 string | `wxf_next_string(args)` | `wxf_string(pointer)` |
| Numeric list, packed array, or supported `NumericArray` | `wxf_next_array(args)` | `wxf_array(a)` to return the input |

Use `wxf_next(args)` and inspect `value.kind` when a callback accepts multiple types.
Array input is borrowed and read-only. Check `a->type` to select `wxf_array_int`,
`wxf_array_uint`, or `wxf_array_real` for alignment-safe element access. For a
rectangular matrix, check `a->rank == 2` and `a->override_count == 0` before using
the row-major index `row * a->dims[1] + column`.

Allocate generated payloads with `wxf_alloc(args, bytes)` so they survive the
callback's return. Include the terminating NUL for strings. For a new array,
`wxf_make_array(args, type, data, rank, dims)` copies the dimensions and borrows
the payload through encoding. Reserve `wxf_output_array` for a final rectangular
result in the outermost callback, call it once, fill the payload, and return its
original `WxfValue`. Borrowed pointers are valid only for the current evaluation.

## Asynchronous calls

`CEvaluateAsync` returns a promise. Capture the notebook when creating a control
and pass it explicitly when the callback runs.

```wolfram
With[{nb = EvaluationNotebook[]},
  Button["Compute difference",
    Then[CEvaluateAsync[difference[7.0, 2.0], "Notebook" -> nb], Print]
  ]
]
```

[C cell reference](https://wljs.io/llms.mdx/frontend/Cell-types/C)
