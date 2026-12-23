# CWorker — asynchronous C workers for Wolfram Language

⚠️ This library is still in developement

> __AI disclosure__: architecture, API, LLink were designed by human, shared memory, C process bindings were written using LLM

**An all-in-one, cross-platform C scripting toolkit for Wolfram Language, with
a bundled Zig C compiler.** Write C code as text or in a file, compile it, and
run it on macOS, Linux, or Windows without installing a separate C compiler.
Your C code runs in a separate worker process: a crash in the worker is reported
to WL instead of taking down the Wolfram kernel. This provides a sandbox for
process crashes, rather than a security sandbox restricting files or network
access.

Run C calculations in persistent child processes while the Wolfram kernel stays
available. Compile your C functions with `cCompile`, start a worker with
`cLaunch`, and submit expressions with `cRun`. Results arrive through Wolfram
callbacks. Each worker has its own queue and reusable input/output buffers;
multiple workers can calculate concurrently in one kernel.

Workers provide process crash isolation, asynchronous completion and failure
notifications, and optional restart/retry. macOS and Linux share the buffer
pages directly with WL; Windows uses shared buffers with copies at submission
and completion.

**CWorker** uses **WXFC**, a C evaluator for WXF, underneath the worker API.
WXF is the expression format used to pass arguments and results; the worker
wrapper handles serialization, transport, and result import for you.

## Repository layout

| Directory | Contents |
| --- | --- |
| `Kernel/` | Wolfram package, worker sessions, queue, compiler helper, and LibraryLink loader |
| `Native/` | WXF evaluator, C headers, host and worker sources, and compiler support headers |
| `LibraryResources/` | Prebuilt host and worker for each platform |
| `CCompiler/` | Bundled Zig distributions in release archives |
| `Examples/` | Example notebooks, CLI, and custom worker |
| `Tests/` | Native, Wolfram, and packaging tests |
| `Benchmarks/` | Evaluator and worker benchmarks |
| `scripts/` | Prebuilt binary and release packaging tools |

## Tested platforms
- [x] MacOS ARM64 (no xcode)
- [ ] MacOS x86
- [ ] Linux ARM64
- [ ] Linux x86
- [x] Windows x86

## Quick start

Requires Wolfram Language 14.1 or later.

1. Download from the releases a zip and extract it.

Keep the package together, including `LibraryResources`, `CCompiler`, and
`Native/CompilerSupport`. Prebuilt hosts and bundled Zig compilers are provided for
macOS ARM64/x86-64, Linux ARM64/x86-64, and Windows x86-64. The WL integration is
verified on Wolfram Engine 14.1 and 15 on macOS ARM64; see [platform support and
validation](#platform-binaries-and-automatic-loading) for requirements and
coverage on other systems.

2. Try the bundled example worker without compiling anything:

```wl
PacletDirectoryLoad["/path/to/library"];
Needs["CoffeeLiqueur`CWorker`"];

w = cLaunch[];
cRun[w, MySymbol1[10, 20, 30], Print]; (* returns an ID; later prints 60 *)
cRun[w, MySymbol[42], Print];         (* queues on the same worker; prints 42 *)

cWorkerInformation[w]
```

After the results arrive, release the worker when it is no longer needed:

```wl
cKill[w];
```

`cRun` returns without waiting for the child calculation. Calls on one worker
run in submission order and reuse the same process. Result callbacks execute
when the WL kernel can dispatch them. `cKill` cancels unfinished work, so call
it when you are done with the worker.

To run your own code, write C callbacks. `cCompile` registers them and builds
the persistent worker runtime with bundled Zig by default.

```wl
exe = cCompile[File["/path/to/my_callbacks.c"], "my-worker"];
(* Then cLaunch[exe] and cRun[w, YourFunction[arguments], onResult]. *)
```

The next section provides a complete custom callback example. Compilation and
worker startup are synchronous setup steps; subsequent C calculations run in
the child process.

- [Compile your own worker](#compile-a-custom-worker-from-wl)
- [WXF callback guide: values, arrays, and scratch memory](#wxf-callback-guide)
- [Queues, callbacks, multiple workers, and crash recovery](#using-workers)
- [Platform binaries and loading](#platform-binaries-and-automatic-loading)
- [Low-level shared-memory API](#low-level-worker-api)
- [Standalone WXF evaluator](#standalone-wxf-evaluator)

## Compile a custom worker from WL

`cCompile[text_String | File["source.c"], outputName]` builds your callbacks into
a persistent worker and returns its **absolute executable path**, ready for
`cLaunch`. It appends `.exe` on Windows (unless already present); macOS and Linux
executables have no added extension. Compiled workers are always stored in
`FileNameJoin[{$TemporaryDirectory, "CWorker", "Workers"}]`, in the OS temporary
directory. `outputName` supplies the filename; if you pass a path, only its last
component is used. Neither source files nor the current working directory
receive compiled artifacts. The destination directory is created as needed.

Write each callback as a file-scope `static WxfValue` function taking
`(WxfArgs *, uint32_t)`. The WXF declarations are included automatically. `cCompile` adds the
platform bootstrap, `main`, shared-memory transport, and persistent invocation
loop so you do not need to implement them.

For one-time initialization, add an optional function to the worker source.

```c
void setup(void) {
    /* Initialize state shared by this worker's callbacks. */
}
```

Each worker process calls `setup` once before reporting ready, including on a
restart. Its stdout is available through `"OnStandardOutput"`. Binding discovery
skips the hook.

Define `void loop(void)` (or `void loop()`) to run a function repeatedly
between commands. A worker without this hook blocks while idle. The runtime
checks for input before each iteration. In a long iteration, return when
`wxf_pending() != 0` so the runtime can read the command or handle disconnect.
The check leaves incoming data on the link.

Use `delay(milliseconds)` in setup, loop, or a callback to sleep the worker on
macOS, Linux, and Windows. For example, `delay(250)` pauses for a quarter of
a second. Commands received during the pause wait until control returns to the runtime.

Call `wxf_raise("SomeEventId")` from setup, loop, or a dispatched callback to
send a notification. In a C cell this fires `EventFire["SomeEventId", True]`
in the kernel. Standalone WXFC callers can supply
`cLaunch[path, "OnEvent" -> handler]` to receive `handler["SomeEventId"]`.
Supply a nonempty UTF-8 identifier of up to 1024 bytes. The function returns
zero after sending it and -1 for an invalid ID or a transport error.

```wl
PacletDirectoryLoad["/path/to/library"];
Needs["CoffeeLiqueur`CWorker`"];

source = "
#include <stdlib.h>
static WxfValue plusOne(WxfArgs *args, uint32_t argc) {
    if (argc != 1) abort();
    int64_t n = wxf_next_int(args);
    if (n == INT64_MAX) abort();
    return wxf_int(n + 1);
}
";

exe = cCompile[source, "plus-one-worker", "OnNewSymbols" -> Function[names, heads = names]];
(* heads is {"Global`plusOne"} *)
If[StringQ[exe],
  w = cLaunch[exe];
  cRun[w, plusOne[41], Print]; (* asynchronously prints 42 *)
];
(* Later: cKill[w] *)
```

The same API accepts a source file; a ready-to-use example is provided:

```wl
exe = cCompile[File["/path/to/CWorker/Examples/custom_worker.c"], "my-worker"];
```

Automatic bindings use the C function name in the ``Global` `` context, preserving
case and translating each underscore to `$` (`add_one` becomes ``Global`add$one``).
Discovery follows the active preprocessor branches, including definitions from
headers. To choose aliases, package contexts, or a subset of callbacks, supply
a `static const WxfBinding bindings[]` table. Its entries then determine all
fragment bindings. The runtime
also supplies `MyDelay` and ``Global`MyDelay``; those two head names are reserved.
The dispatch table grows to fit your bindings and is allocated only at startup.

Compilation runs synchronously at `-O3` with C11 and the checked WXF evaluator.
There is no compile step or added compilation overhead in `cRun`. No Wolfram SDK
headers are needed to compile a worker. By default, the helper uses the bundled
`CCompiler/$SystemID/zig cc` (`zig.exe cc` on Windows), so a separately installed
C compiler is not required on the five supported platforms. Keep each Zig
executable together with its bundled `lib` directory. A missing or blocked
bundled compiler reports a message and returns `Failure`; it does not silently
switch to a compiler on `PATH`. Keep `Native/CompilerSupport` with the package as well:
it provides the minimal Mach declarations needed by the worker when no macOS
SDK is installed. Custom code using additional system frameworks or external
libraries may still require their headers and libraries.

| Option | Default | Purpose |
| --- | --- | --- |
| `"Compiler"` | `Automatic` | Use bundled Zig for `$SystemID`; override with an argument list such as `{"/path/to/zig", "cc"}` or `{"clang"}`. |
| `"IncludeDirectories"` | `{}` | Additional header search directories for both `#include "header.h"` and `#include <header.h>`. Relative paths are resolved against `Directory[]`. |
| `"CompileOptions"` | `{}` | Extra compiler arguments, for example `{"-I", "/path/to/headers"}`. |
| `"LinkerOptions"` | `{}` | Extra linker arguments or additional source/object files. |
| `"IncludeRuntime"` | `True` | Add the worker runtime; set `False` for a complete protocol-compatible C program with its own `main`. |
| `"OnNewSymbols"` | `None` | Call a handler once after the executable is published, with the fragment’s binding names as a list of strings in table or definition order. |
| `"ReportFunction"` | `Automatic` | Emit the usual error messages; override with `Print` or a function receiving a diagnostic string. Custom reporting also receives compiler warnings/output on successful builds. |

To link a library from C source, place one directive per library in the worker or an included header.

```c
#pragma link "native/{SystemID}/foo"
```

Place a compatible library in each platform directory. The directive above can
select `libfoo.dylib` on macOS, `libfoo.so` on Linux, and `foo.lib` on Windows.
An existing extensionless file wins first. The remaining candidates follow this order.

| Platform | Extensions in order |
| --- | --- |
| macOS | `.dylib`, `.a` |
| Linux | `.so`, `.a` |
| Windows | `.lib`, `.dll.a`, `.a`, `.dll` |

For each extension, the search tries the given name first, then adds a `lib`
prefix if needed. Include the filename extension to select an exact file,
for example `native/{SystemID}/libfoo.a` or a versioned `libfoo.so.2`.

WL substitutes the current `$SystemID` and accepts forward slashes on every platform.
Relative paths start at the worker source directory for `File[...]` and at
`Directory[]` for source text. The same base applies to directives in headers.
Paths may contain spaces. Active directives are linked in source order, followed by
explicit `"LinkerOptions"`.

For libraries with different filenames per OS, use ordinary C conditionals.

```c
#if defined(_WIN32)
#pragma link "native/{SystemID}/foo.lib"
#elif defined(__APPLE__)
#pragma link "native/{SystemID}/libfoo.dylib"
#else
#pragma link "native/{SystemID}/libfoo.so"
#endif
```

On macOS and Linux, each distinct directory containing a pragma-linked library
is embedded as an absolute runtime search path in the worker. If you move the
libraries, recompile the cell to update those paths. On Windows, Zig can link a DLL directly if no import library or archive is found.
WXFC adds the pragma-linked directories to the child process’s `PATH` during binding discovery, launch, and restart. Keep dependent DLLs in those directories or on the inherited `PATH`.

With `"OnNewSymbols" -> handler`, `cCompile` runs the newly built runtime worker
once to read its binding names before publication. C startup initializers run
during that query. The list includes explicit aliases and excludes the runtime's
built-in delay callback. Each successful build reports its own complete list,
even when replacing a worker. A fragment without callbacks and a standalone
build (`"IncludeRuntime" -> False`) both report `{}`. The handler's return value
is ignored.

For `File[...]`, quoted local headers are resolved relative to the original
source directory. For text input they are resolved relative to `Directory[]`.
All compiler arguments are passed directly without shell interpolation, so
spaces in paths are preserved. Do not define your own `main` in the default mode.

```wl
exe = cCompile[source, "my-worker",
  "IncludeDirectories" -> {"/path/to/project/include", "/path/with spaces/headers"},
  "ReportFunction" -> Print];
```

Errors return a `Failure` and are reported with `Message[cCompile::error, ...]`,
subject to the [diagnostic rate limit](#diagnostic-output). Compiler failures include `"Command"`, `"Result"` (exit code,
stdout, stderr), and the source description. `Quiet[cCompile[...]]` suppresses
the message while retaining the `Failure` for programmatic handling.
With a custom `"ReportFunction"`, setup errors and compilation errors call
`report[diagnosticText]` instead of emitting the default message; the returned
`Failure` and its diagnostic fields are unchanged. Successful compilations
call the reporter for each nonempty stderr/stdout stream. Compiler output is
reported after the compiler exits, rather than streamed live. The custom reporter
is called even inside `Quiet` and bypasses the message rate limit.
Compilation takes place in a temporary directory beside the destination; a
failed compile leaves an existing executable untouched. Successful compilation
replaces the same-named executable, and build scratch files are removed. The
compiled executable stays available after `cKill`, so it can be launched again.
Delete it explicitly with `DeleteFile[exe]` when no longer needed; the OS may
also clean temporary files between sessions. Stop a running Windows worker
before replacing its executable, since Windows can lock the image file.

Run `wolframscript -file Tests/test_ccompile.wls` (or `make test-ccompile`) to test
compilation, runtime invocation, errors, local includes, and cleanup.

## Packaging GitHub releases

The **Package release** workflow downloads Zig 0.17.1 for all five supported
platforms, verifies SHA-256 checksums from the [official Zig index](https://ziglang.org/download/index.json),
and extracts each complete distribution directly into `CCompiler/$SystemID/`
(with `zig` or `zig.exe` and its `lib` directory). It packages the committed
repository root as `CWorker/` inside `CWorker-VERSION.zip` and uploads it to a
GitHub release. Existing `LibraryResources` are included unchanged; the workflow
does not build native resources or require WolframScript.

To publish a new version:

1. Increase `"Version"` in `PacletInfo.wl` (for example, `0.0.1` to `0.0.2`),
   commit it along with the release changes, and push.
2. Run **Actions → Package release → Run workflow** on that commit's branch,
   or push a matching tag such as `v0.0.2`.

The workflow reads the version with a Python regular expression and creates
the corresponding `vVERSION` tag when run manually. Tag-triggered runs require
the tag to match `PacletInfo.wl`. An existing release is never overwritten;
increase the paclet version for the next release. The workflow does not modify
or commit `PacletInfo.wl` itself.

For local packaging, run `python3 scripts/package_release.py` with Python 3.12+
and Git. It packages `HEAD`, excluding uncommitted changes, local ZIPs, and
other untracked files, and writes to `dist/`. The Zig version can be changed
with `--zig-version`; the default is defined in that script.

## WXF callback guide

CWorker transports expressions using WXF (Wolfram Exchange Format). You normally
work with C values through the API in [`wxfc.h`](Native/wxfc.h); `cRun` exports the
request and imports the result automatically. `cCompile` includes this header
and the worker runtime for you. In a standalone C source file you can also
write `#include "wxfc.h"` explicitly.

### Supported values and argument readers

This evaluator implements a **subset of WXF**, not a general Wolfram evaluator.
It supports signed 64-bit scalar integers, machine reals, UTF-8 strings without
embedded NUL, numeric arrays, numeric lists, and calls to registered C functions.
Arrays support ranks 1–32 and up to `UINT32_MAX` elements, subject to buffer
capacity. Associations, rules, arbitrary-precision numbers, complex values,
bare symbols such as `True` or `Null`, and compressed WXF are unsupported.
Represent a boolean as an integer, for example, if your callback needs one.

Every callback has this signature:

```c
static WxfValue my_function(WxfArgs *args, uint32_t argc)
```

`argc` is the number of arguments. Check it before reading. Each reader consumes
**one argument**, in order, and evaluates a nested registered function if needed.

| WL argument | C reader | C value | Return constructor |
| --- | --- | --- | --- |
| Integer in signed 64-bit range | `wxf_next_int(args)` | `int64_t` | `wxf_int(value)` |
| Machine real, e.g. `2.0` | `wxf_next_real(args)` | `double` | `wxf_real(value)` |
| String | `wxf_next_string(args)` | `const char *`, NUL-terminated UTF-8 | `wxf_string(pointer)` |
| Packed array, supported `NumericArray`, or numeric list | `wxf_next_array(args)` | `const WxfArray *` | `wxf_array(array)`, `wxf_make_array(...)`, or `wxf_output_array(...)` |
| Any supported value | `wxf_next(args)` | `WxfValue` | Return the value directly |

Readers enforce types in the default checked build: `wxf_next_real` does not
convert an integer argument to a real. Send `2.0` instead of `2`, or read with
`wxf_next` and branch on `value.kind`. Its cases are `WXF_INT`, `WXF_REAL`,
`WXF_STRING`, and `WXF_ARRAY`, with values in `value.as.integer`, `.real`,
`.string`, and `.array` respectively.

Read arguments in separate statements. C does not specify the evaluation order
of function arguments, so an expression such as
`combine(wxf_next_int(args), wxf_next_int(args))` can reverse the reads.
Arguments left unread are skipped without invoking their nested functions.

For example, this function accepts a real array, a scale, and an offset, and
computes a new Float64 array directly in scratch:

```c
#include <stdlib.h>

static WxfValue scale_add(WxfArgs *args, uint32_t argc)
{
    if (argc != 3) abort();
    const WxfArray *a = wxf_next_array(args);
    double scale = wxf_next_real(args);
    double offset = wxf_next_real(args);
    if ((a->type != WXF_F32 && a->type != WXF_F64) || a->override_count)
        abort();

    double *out = wxf_alloc(args, (size_t)a->count * sizeof(*out));
    for (uint32_t i = 0; i < a->count; ++i)
        out[i] = scale * wxf_array_real(a, i) + offset;
    return wxf_make_array(args, WXF_F64, out, a->rank, a->dims);
}

static const WxfBinding bindings[] = {
    {"Global`ScaleAdd", scale_add}
};
```

Save that source as `scale_add.c`, then:

```wl
exe = cCompile[File["scale_add.c"], "scale-add"];
w = cLaunch[exe];
data = Developer`ToPackedArray[{{1., 2.}, {3., 4.}}];
cRun[w, ScaleAdd[data, 2.0, 0.5], Print];
(* Later prints {{2.5, 4.5}, {6.5, 8.5}}. When finished: cKill[w] *)
```

Binding names must match the serialized symbol's full name, including its
context. Use your own package context when appropriate. Keep the WL request
head undefined if it is intended for C: `cRun` evaluates the expression in WL
before serialization. Nested calls such as `ScaleAdd[ScaleAdd[data, 2., 0.],
1., 0.5]` run in C when the outer callback reads its array argument.

### Reading arrays without an input copy

A `WxfArray` describes flat **row-major** data: the last dimension changes
fastest. A rectangular matrix element at zero-based `(row, column)` is at
`row * array->dims[1] + column`.

| Field | Meaning |
| --- | --- |
| `count` | Number of elements, **not bytes**. |
| `rank`, `dims` | Number of dimensions and their sizes. |
| `type` | Element type from the table below. |
| `data` | Borrowed payload pointer; treat it as read-only. |
| `wire_order` | Payload is in little-endian WXF byte order and may be unaligned. |
| `numeric_array` | Preserve the `NumericArray` representation when returning the descriptor. |
| `override_count`, `overrides` | Shape exceptions for ragged lists; zero exceptions means a regular shape. |

| Element types | Matching native C types | Bytes per element |
| --- | --- | --- |
| `WXF_I8`, `WXF_U8` | `int8_t`, `uint8_t` | 1 |
| `WXF_I16`, `WXF_U16` | `int16_t`, `uint16_t` | 2 |
| `WXF_I32`, `WXF_U32` | `int32_t`, `uint32_t` | 4 |
| `WXF_I64`, `WXF_U64` | `int64_t`, `uint64_t` | 8 |
| `WXF_F32`, `WXF_F64` | `float`, `double` | 4, 8 |

Use `wxf_array_int(a, i)` for signed integer arrays,
`wxf_array_uint(a, i)` for unsigned arrays, and `wxf_array_real(a, i)` for
floating-point arrays. Indices are zero-based. These accessors handle alignment
and byte order without making a full payload copy; they do not convert between
integer and floating-point element families.

Packed-array and `NumericArray` payloads are borrowed directly from the input
region. Ordinary numeric lists are decoded into scratch, with integer leaves
stored as `int64_t` and real leaves as `double`. Prefer packed arrays or an
explicit type such as `NumericArray[data, "UnsignedInteger8"]` for predictable
storage and less decoding work. `"Byte"` is also an unsigned-byte type.

Do not cast arbitrary WXF payloads to `double *` or `int32_t *`: the address may
be unaligned. A byte payload of type `WXF_U8` can be read through
`const uint8_t *`. For a mutable, aligned native array of any supported type,
allocate scratch and use `wxf_array_copy_native(a, destination)`.

That copy helper preserves the element type and fixes byte order; it **does not
perform numeric conversion** or allocate the destination. For a `WXF_F64`
array, reserve `a->count * sizeof(double)` bytes, not just `a->count` bytes.

Ragged lists are flattened in traversal order. Their `dims` describe the first
observed length at each depth; `overrides` records differing list lengths using
preorder node indices. Numeric leaves must have one type and one depth; empty
branches are supported. Return `wxf_array(a)` to preserve that shape. A callback
requiring a rectangular grid should reject `a->override_count != 0`.

### Scratch, output, and ownership

The worker has three separate memory regions:

| Region | Purpose and lifetime |
| --- | --- |
| Input | Serialized request. Mapped read-only in the child; reused for later requests. |
| Scratch | Writable temporary data and decoded metadata. Reused across evaluations; allocated by `wxf_alloc`. |
| Output | Encoded WXF result. The encoder writes the header; a callback using `wxf_output_array` can fill the payload directly. Consumed by WL after the callback returns. |

`wxf_alloc(args, bytes)` reserves aligned, **uninitialized** storage from the
worker's existing scratch allocation. It does not call `malloc` per request,
and you must not `free` it. The standard worker reserves 64 MiB of scratch;
`"BufferSize"` controls each input/output buffer, not scratch capacity.

`wxf_make_array(args, type, data, rank, dims)` creates an array descriptor in
scratch. It **does not copy the payload**; it copies the dimensions, so a local
`uint32_t dims[]` is safe. The encoder later copies the payload into the output
buffer with its WXF header. Thus, scratch allocation and descriptor creation
avoid an extra temporary heap buffer, but are **not direct allocation in shared
output memory**. Input, scratch, and output must remain disjoint.

`wxf_output_array(args, type, rank, dims, &data)` is an optional allocator for
the **final rectangular result**. It returns a `WxfValue` and writes a pointer
to writable, uninitialized native elements into `data` (declare it as `void *`,
then assign it to your typed pointer). Fill every element and return that
`WxfValue` unchanged. The dimensions are copied into scratch.

Nonempty byte arrays (`WXF_U8` and `WXF_I8`) are allocated directly inside the
WXF output payload. The encoder writes the header and skips the payload copy.
Wider element types also use this path when the payload is naturally aligned
and the host is little-endian. Otherwise, the function transparently allocates
aligned scratch and the encoder copies it normally. WXF headers have variable
length, so even an aligned output buffer does not guarantee an aligned payload;
no nonstandard padding is added to the wire format. Empty arrays retain the
usual list encoding.

Call `wxf_output_array` **once per evaluation, from the outermost callback**.
Returning another value or calling it from a nested callback aborts the worker.
Use the existing scratch API for intermediate arrays and callbacks that need to
work inside nested expressions. Never free or retain the returned payload
pointer after the evaluation. The direct path needs scratch only for metadata;
the result, including its WXF header, must fit in the output buffer.

For nonempty rectangular results, `wxf_make_array` emits unsigned types as
`NumericArray` and signed/floating types as packed arrays. `wxf_array(a)`
preserves the input descriptor's representation. Empty and ragged results are
encoded as WL lists, so an empty result does not preserve a `NumericArray` type.

Return payloads must remain valid after the callback returns: use scratch,
borrowed input, storage from `wxf_output_array`, string literals, or suitably
managed persistent storage. Do not
return pointers to local C arrays, freed memory, or a stack-local `WxfArray`.
For generated strings, allocate enough scratch for the UTF-8 bytes **plus the
terminating NUL**, then return `wxf_string(pointer)`. Scratch needed by returned
arrays/strings stays alive through enclosing callbacks and final encoding;
scratch belonging to a callback returning a scalar can be reclaimed immediately.
Do not retain input or scratch pointers between worker invocations.

For a new array, fill the scratch payload directly, as in `scale_add` above.
For an algorithm that mutates its input, first copy to scratch, as below. The
encoder copies the final payload into output in these scratch-based examples;
the direct-output variant below removes that copy. macOS and
Linux share those output pages with WL without an interprocess copy; Windows
copies the completed payload back to its WL ByteArray. WL slicing/import also
has its usual allocation costs.

### Example: update a byte grid

This is the mutable-grid pattern from the fire example. The input stays
read-only, and the algorithm changes a native byte array in scratch. The
callback checks the type and shape before copying: copying a wider element type
into a `count`-byte allocation would overflow it.

Save this as `fire_worker.c`:

```c
#include <stdlib.h>
#include <limits.h>

static int clip(int value, int low, int high)
{
    return value < low ? low : (value > high ? high : value);
}

static void propagate_fire(int height, int width, int maximum, uint8_t *grid)
{
    for (int y = height - 2; y >= 0; --y) {
        for (int x = 0; x < width; ++x) {
            int r = rand() % 4;
            int destination_x = clip(x - r + 2, 0, width - 1);
            grid[(size_t)y * width + destination_x] = (uint8_t)clip(
                grid[(size_t)(y + 1) * width + x] - (r & 1), 0, maximum);
        }
    }
}

static WxfValue propagateFire(WxfArgs *args, uint32_t argc)
{
    if (argc != 4) abort();
    int64_t width = wxf_next_int(args);
    int64_t height = wxf_next_int(args);
    int64_t maximum = wxf_next_int(args);
    const WxfArray *a = wxf_next_array(args);
    if (width <= 0 || width > INT_MAX - 2 || height <= 0 || height > INT_MAX ||
        maximum < 0 || maximum > UINT8_MAX || a->type != WXF_U8 ||
        a->rank != 2 || a->override_count ||
        a->dims[0] != (uint32_t)height || a->dims[1] != (uint32_t)width ||
        (uint64_t)width * (uint64_t)height != a->count)
        abort();

    uint8_t *grid = wxf_alloc(args, (size_t)a->count * sizeof(*grid));
    wxf_array_copy_native(a, grid);
    propagate_fire((int)height, (int)width, (int)maximum, grid);
    return wxf_make_array(args, WXF_U8, grid, a->rank, a->dims);
}

static const WxfBinding bindings[] = {
    {"Global`propagateFire", propagateFire}
};
```

Compile and invoke it with a worker handle:

```wl
exe = cCompile[File["fire_worker.c"], "fire-worker"];
w = cLaunch[exe];
width = 900; height = 300; maximum = 69;
fire = NumericArray[
  Table[If[y == height, maximum, 0], {y, height}, {x, width}],
  "UnsignedInteger8"
];
cRun[w, propagateFire[width, height, maximum, fire],
  Function[result, fire = result], Print];
(* After the result arrives, fire contains the next frame.
   When finished: cKill[w] *)
```

There is one input-to-scratch payload copy and one scratch-to-output encoding
copy in this example. The C algorithm writes into scratch without allocating
another grid. To advance a simulation, submit the next frame after the previous
result callback updates `fire`; immediately queued calls capture the old value.

### Byte grid with direct output

To remove the scratch-to-output copy, keep `clip`, `propagate_fire`, and the
binding table from `fire_worker.c`, and replace `propagateFire` with this version:

```c
static WxfValue propagateFire(WxfArgs *args, uint32_t argc)
{
    if (argc != 4) abort();
    int64_t width = wxf_next_int(args);
    int64_t height = wxf_next_int(args);
    int64_t maximum = wxf_next_int(args);
    const WxfArray *a = wxf_next_array(args);
    if (width <= 0 || width > INT_MAX - 2 || height <= 0 || height > INT_MAX ||
        maximum < 0 || maximum > UINT8_MAX || a->type != WXF_U8 ||
        a->rank != 2 || a->override_count ||
        a->dims[0] != (uint32_t)height || a->dims[1] != (uint32_t)width ||
        (uint64_t)width * (uint64_t)height != a->count)
        abort();

    void *payload;
    WxfValue result = wxf_output_array(args, WXF_U8, a->rank, a->dims, &payload);
    uint8_t *grid = payload;
    wxf_array_copy_native(a, grid);
    propagate_fire((int)height, (int)width, (int)maximum, grid);
    return result;
}
```

Recompile it and use the same WL calls above. This version performs **one
input-to-output copy**, then updates the output grid in place. There is no
scratch grid and no encoder payload copy. The initial copy is needed because
this algorithm modifies an existing frame; a generator that fills every cell
from scratch can write directly into `grid` without copying any input payload.
Use this callback as the outermost expression in `cRun`, as shown above.

This changes only the C result construction. macOS/Linux still share the output
pages with the host; Windows still copies the completed output to its WL buffer,
and the WL slice/import allocations remain on all platforms. Existing C scripts
using `wxf_alloc` and `wxf_make_array` continue to work unchanged.

Run `make test-output-array` (or `wolframscript -file Tests/test_output_array.wls`)
to compile both README versions and compare their results over repeated frames.

A checked-reader error, exhausted buffer, or explicit `abort()` terminates the
child and reaches the failure handler. Check the `cRun` return value too: a
request rejected before acceptance returns `Failure` directly. Increase
`"BufferSize"` for larger serialized requests/results, including their WXF
headers; for larger scratch requirements, adjust the worker's scratch capacity
in `llink_worker.c` before compiling.

## Using workers

Load `CWorker.wl`; it tries the matching prebuilt host in `LibraryResources`,
then automatically builds from source if loading fails. Each `cLaunch` creates an
independent persistent process, input/output buffers, event listener, and FIFO
queue. Multiple workers run concurrently in the same kernel.

```wl
PacletDirectoryLoad["/path/to/library"];
Needs["CoffeeLiqueur`CWorker`"];

executable = Automatic; (* bundled example; or a platform-specific executable path *)

w = cLaunch[executable, Function[failure, Print["Worker event: ", failure]],
  "BufferSize" -> 1024*1024,
  "AutoRestart" -> True,
  "MaxRetries" -> 1
];

id1 = cRun[w, MySymbol[33], Function[result, Print[result]],
  Function[failure, Print["Request 1 failed: ", failure]]];
id2 = cRun[w, MySymbol[21], Function[result, Print[result]],
  Function[failure, Print["Request 2 failed: ", failure]]];

other = cLaunch[executable];
cRun[other, MySymbol1[10, 20, 30], Print]; (* Runs independently of w. *)
cWorkerInformation[w]

(* Later, when these workers are no longer needed: *)
cKill[w];
cKill[other];
```

`MySymbol[x]` is an identity example; `MySymbol1[a,b,c]` adds three integers.
The executable must implement `llink_ipc.h`'s persistent worker protocol; an
arbitrary CLI executable is not compatible. Use `cCompile` to supply the protocol
runtime and register your callbacks automatically. `Examples/Example.wln` is a runnable notebook with queues, concurrent workers, and
crash recovery. The original `Examples/llinktest.wln` demonstrates the raw
buffer API.

### Call and callback contract

- `cLaunch[path, onCrash, opts]` allocates and binds buffers once, registers the
  event handler, and completes the startup handshake. `onCrash` is optional
  (`None` by default) and receives one `Failure` for each observed unexpected
  process failure, including failures recovered automatically.
- `cRun[w, expr, onResult, onFailure]` evaluates and serializes `expr` immediately,
  capturing its current value. It returns an integer request ID without waiting
  for the calculation. IDs are local to the worker and remain unchanged on
  retry. Calls on the same worker execute in FIFO order. Each accepted request
  invokes `onResult[value]` once or `onFailure[failure]` once on terminal failure.
  The failure handler is optional. `None` suppresses either callback.
- Rejected calls (invalid handle, failed worker, oversized input, full queue)
  return `Failure` directly and do not invoke a callback. Check the return value
  when using a bounded queue. `cLaunch` also returns `Failure` on startup errors.
- `cKill[w]` kills/reaps only that process, joins its listener, removes its event
  subscription, and releases its buffers and queue. Accepted unfinished calls
  receive `Failure["Cancelled", ...]`. An intentional kill does not call the
  worker's `onCrash` handler or auto-restart it. Repeated kills are harmless.
- `cWorkerInformation[w]` returns the last event-driven state, PID, active request
  ID, pending/queued counts, retained WXF bytes, buffer capacity, and restart
  count. It does not poll or wait. Handles are session-local; kill workers before
  unloading their library or replacing it with a rebuilt version.

Completion is pushed through LibraryLink events, with no scheduled polling.
Only a complete matching result is imported. It is acknowledged before the
buffers are reused. The next queued calculation starts before the previous
result callback runs. Callbacks can submit more work or kill workers; uncaught
`Throw`/`Abort` in a callback is reported and contained. Keep callbacks short:
they execute in the WL kernel, while C computations run in parallel processes.
User callbacks run after the wrapper restores its native context and leaves its
preemption-protected operations, including when a completion arrives during
another submission. This lets frontend operations such as `Print` run without
the wrapper blocking preemptive evaluation. The worker can already report
`"Idle"` while its result callback is still executing; that state describes the
C calculation and queue, not completion of frontend output.
Kernel activity can delay callbacks and therefore the next queued invocation.
The internal WL async-task bridge is verified on Wolfram Engine 14.1 and 15.

### Diagnostic output

CWorker's own compiler-error and callback-error messages share a session-wide
limit: **three diagnostics per five seconds**, then one notice that further
messages are suppressed for the rest of that window. Reporting resumes when a
later diagnostic falls in a new window. This uses counters only, with no timer
or background task. Returned `Failure` objects retain their full diagnostics.

```wl
$cMessageLimit = 3;
$cMessageInterval = 5; (* seconds *)
(* $cMessageLimit = 0;        silence all CWorker diagnostics *)
(* $cMessageLimit = Infinity; disable CWorker's rate limit *)
```

Every result, crash, and failure callback still executes. User callbacks' own
`Print` and `Message` output is unaffected, including `Print` passed directly
as a failure handler. Wolfram's normal message suppression and `Quiet` also
continue to apply.

### Options and crash recovery

| `cLaunch` option | Default | Meaning |
| --- | --- | --- |
| `"OnEvent"` | `None` | Calls a handler with the event ID raised by the worker. |
| `"OnStandardOutput"` | `None` | Passes nonempty stdout from the initial launch to a handler as one UTF-8 string, including any buffered final line flushed before the worker reports ready. Requires a worker built with startup capture support. |
| `"BufferSize"` | `1048576` | Usable bytes in **each** of the two shared buffers. Both serialized input and result must fit. |
| `"MaxQueueLength"` | `1024` | Maximum accepted unfinished requests, including the active one; `Infinity` allowed. |
| `"MaxQueueBytes"` | `16777216` | Maximum retained serialized request bytes; `Infinity` allowed. Includes the active request only while its bytes are retained for retry. |
| `"AutoRestart"` | `False` | Restart after unexpected exit/crash or submission transport failure, then continue queued work. |
| `"RetryFailedCommand"` | `True` | With auto-restart, replay the active request before advancing the queue. |
| `"MaxRetries"` | `1` | Extra attempts per request, after the original attempt. |
| `"MaxRestarts"` | `10` | Total automatic restarts over this worker's lifetime, including idle crashes; `Infinity` allowed. |

A worker-level failure contains `"Worker"`, `"RequestID"` (`None` if idle),
`"Code"` (signal or exit code when available), `"Cause"`, `"Attempt"`,
`"Restarted"`, and `"Retrying"`. Access fields with `failure["Retrying"]`, etc.
The per-request failure callback runs only when that request will not be retried;
a successful retry invokes only its result callback. Exhausting retries fails
that request but lets later requests proceed if the process can restart.
Disabling restart, exhausting the total restart budget, or failing the startup
handshake fails all remaining queued calls instead of leaving them pending.
Every restart replaces the event subscription, so late events from a previous
process cannot consume a new process's result.

Auto-retry is **at-least-once execution**: a worker might perform side effects
and die before reporting its result. Enable replay for pure calculations or
operations that tolerate repetition. Startup and recovery handshakes are
synchronous and bounded; serialization, the input staging copy, result import,
and user callbacks also run in WL. The child calculation itself never blocks
`cRun`.

### Memory and speed

Each worker allocates two fixed ByteArrays directly in C, avoiding temporary
integer lists. On macOS/Linux, only whole interior pages are shared; padding
costs two pages per ByteArray. The child maps input read-only and writes output
directly. Linux preserves those pages' contents while replacing their backing
with sealed-size `memfd` mappings once during binding. On Windows, two additional
shared section buffers are allocated, and payloads are copied at submission
and completion. `cWorkerInformation[w]["ZeroCopy"]` reports the active mode.
This is process crash isolation, not a filesystem/network security sandbox.

Each queued request keeps one WXF ByteArray and its callbacks, with no retained
original expression or result history. Independent indexed entries avoid
copying the queue on every insertion/removal. Completed entries are removed.
With replay disabled, the active serialized ByteArray is dropped immediately
after staging; with replay enabled it is retained until completion. Queue byte
limits exclude metadata, callback captures, and the temporary serialization
allocation used to validate an incoming request.

`ExportByteArray` still allocates a fresh serialized request, followed by one
local staging copy into the reusable input pages. Worker input/output access is
zero-copy across processes on macOS/Linux; no payload travels through the
notification channel on any platform. Windows stages input into its shared
section and copies only the completed WXF result length back into the WL array.
Importing the exact result slice makes the usual WL slice/import allocations.
The example child reserves a reusable 64 MiB scratch allocation; its pages are
touched as calculations need them. Adjust this capacity in `llink_worker.c` for
your workloads.

```sh
make test-cworker
make bench-cworker
```

A local Apple M1 / Wolfram Engine 15 run measured **25 µs median** to serialize
and enqueue a scalar request while the worker was busy. A batch of 1000 scalar
requests took **0.179 s through the final result callback** (about 179 µs/call),
and 100 packed-array round trips of 80,000 payload bytes took 0.020 s (about
202 µs/call). These include the wrapper and WL serialization/import/event costs,
not just the C calculation. They are illustrative single-run measurements, not
latency guarantees. A 1000-request scalar queue retained 23,873 WXF bytes plus
metadata/callbacks, and zero WXF request bytes after completion. For extremely
small calculations, batch operations into one request to amortize these costs.

## Platform binaries and automatic loading

Every platform ships one LibraryLink 7 host and its example worker in
`LibraryResources/<$SystemID>/`. The loader checks the host protocol version and
required LibraryLink exports. Each directory includes a manifest with source and
binary SHA-256 hashes. The macOS launcher preserves the bootstrap port for GUI
frameworks such as Cocoa.

| `$SystemID` | Host | Shared WL visibility | Minimum native backend |
| --- | --- | --- | --- |
| `MacOSX-ARM64` | `llink.dylib` | Direct | macOS 11 |
| `MacOSX-x86-64` | `llink.dylib` | Direct | macOS 11 |
| `Linux-x86-64` | `llink.so` | Direct | Linux 5.3, glibc 2.34, mounted `/proc` |
| `Linux-ARM64` | `llink.so` | Direct | Linux 5.3, glibc 2.34, mounted `/proc` |
| `Windows-x86-64` | `llink.dll` | Copy on completion | Windows 10+, Universal C Runtime |

Wolfram Language 14.1 or later is required. The NumericArray LibraryLink and
internal asynchronous task APIs are verified here on versions 14.1 and 15. OS minimums above describe
the native backend, not Wolfram's own installation requirements.

```wl
Get["/path/to/CWorker/Kernel/CWorker.wl"];
w = cLaunch[];                       (* bundled example executable *)
w2 = cLaunch[Automatic, Print, "AutoRestart" -> True];
cRun[w, MySymbol[33], Print];
(* ... later ... *)
cKill[w]; cKill[w2];
```

Workers produced by `cCompile` include the matching platform bootstrap and
command protocol; an arbitrary CLI executable will not work. Compile custom
workers on each target OS/architecture before launching them there. Existing notebook examples using `/bin/kill` are
POSIX demos; the wrapper itself does not depend on these commands.

If the packaged library is absent, unloadable, or has an incompatible ABI,
`llink.wl` tries a source-keyed build cache under
`$UserBaseDirectory/ApplicationData/CWorker/LibraryResources/$SystemID`. On a cache
miss it compiles the host and example worker using the installed Wolfram C
headers. This also works when the package directory is read-only. Commands use
argument lists, preserving paths containing spaces. A failed build returns a
`Failure` with the command and compiler diagnostics; `cLaunch` reports
`Failure["LibraryUnavailable", ...]` rather than attempting to run broken bindings.
Compilation is synchronous during package loading, never during computation.
No compiler is needed when the packaged pair loads successfully.

The native fallback discovers `cc`, Clang, GCC, or `zig cc` (Windows prefers
Zig). It does not depend on `make` or Python. To override discovery before loading:

```wl
CoffeeLiqueur`CWorker`Private`llinkCompiler = {"/path/to/zig", "cc"};
Get["/path/to/CWorker/Kernel/CWorker.wl"];
```

For explicit local builds, `make llink` compiles and installs the native pair
into `LibraryResources/$SystemID`; `CC="zig cc"` is supported. On Windows this
Makefile needs a POSIX-style shell; automatic WL builds do not. Rebuild before
loading, or after closing kernels using that binary. Do not overwrite loaded
libraries or unload a host with live wrapper handles.

To rebuild all five release targets on a Mac, point the build script at the
LibraryLink 7 headers from Wolfram Language 14.1. The script uses Apple's Clang
and SDK for both macOS architectures and Zig for Linux and Windows.

```sh
python3 scripts/build_prebuilt.py --include "/path/to/Wolfram/SystemFiles/IncludeFiles/C"
```

Use `--systems` to select individual targets, for example `--systems MacOSX-ARM64`.

No proprietary Wolfram headers are bundled. These are local build artifacts,
not signed/notarized installers.

Linux uses `memfd`, `pidfd`, `epoll` and `eventfd`; no background busy polling.
Only full pages inside retained ByteArray payloads are replaced, once at bind,
with the contents preserved. Do not pass an array simultaneously to independent
bindings or mutate input while its request is running. On release the child is
reaped before dropping shared references; surviving WL aliases retain valid
mappings. Linux's allocator integration still needs validation with a real
Linux Wolfram kernel, in addition to the native harness.

Windows uses `CreateFileMapping`, a restricted inherited handle list,
`CreateProcessW`, and overlapped named-pipe operations. Unicode executable paths
are preserved. The observer waits on events and process handles and never
accesses WL arrays. The wrapper copies completed output on the kernel thread
before importing or calling `onResult`. Low-level users must call `llWait`,
`llPoll` or `llOutputLength` after completion to synchronize the output
ByteArray. Reading the raw Windows ByteArray before that returns its previous
contents. Output uses a read/write mapping; the input child mapping is read-only.

Validation: full WL tests run on macOS ARM64. The standalone native harness
passed on macOS ARM64 and in an x86-64 Linux QEMU VM (Linux 6.12, glibc 2.36),
using real processes/mappings but mocked LibraryLink callbacks. It checks
concurrent workers, direct visibility before synchronization, repeated requests,
WXF evaluation and exact lengths, read-only input faults, crash/restart events, and release with retained buffers. Linux ARM64, macOS
x86-64 and Windows x86-64 binaries are cross-compiled but have not been tested
inside their respective Wolfram kernels. Linux x86-64 also still needs a real
Wolfram kernel test. Windows has no runtime test on this
machine. Run the WL suites on those systems before relying on them in production.

```sh
make test-llink-loader   # prebuilt load, missing/corrupt fallback, compiler failure
make test-llink-native   # real child processes with mocked LibraryLink callbacks
make test-cworker       # real WL queue, concurrency and recovery integration
make test-cworker-callbacks # callback scope, Print, failure and cancellation paths
# Without make, on any supported OS:
# wolframscript -file Tests/test_cworker.wls
```

`Tests/test_linux_vm.py` reproduces the Linux native test using a supplied
x86-64 kernel image and extracted glibc runtime. It requires QEMU and Zig;
its `--help` lists the paths to provide. It does not install or run Wolfram.

## Low-level worker API

Use this interface when you need direct control over shared ByteArrays and
request acknowledgments. For ordinary queued calculations, `CWorker.wl` manages
these details for you.

`llink.c` hosts two fixed ByteArray regions in the WL kernel. `llink_worker.c`
is a persistent executable that evaluates WXF with `wxfc.c`, reading the input
region and encoding the result directly into the output region. It reuses its
process, mappings, dispatch table, and 64 MiB scratch allocation across calls.
`wxfc_examples.h` contains the example callbacks shared with the CLI.

```sh
make llink
make test-llink
make test-llink-wxf
```

Override `WOLFRAM_INCLUDE` if the Wolfram headers are installed elsewhere.
The real-kernel regression suite is tested with Wolfram Engine 14.1 and 15 on Apple
Silicon. See the platform coverage above for Linux and Windows limitations.
Open `Examples/llinktest.wln` for the event-driven interactive demo.

### Register handlers once, then submit requests

```wl
Get["/path/to/CWorker/Kernel/llink.wl"];
capacity = 1024*1024;
page = llPageSize[];
input = ByteArray[ConstantArray[0, capacity + 2 page]];
output = ByteArray[ConstantArray[0, capacity + 2 page]];
{inputFirst, outputFirst, capacity} = llBind[input, output, capacity];
results = <||>;
failures = <||>;

onEvent[_, "Completed", {id_, 2, 0, bytes_}] :=
  AssociateTo[results, id -> llReadResult[output, outputFirst, id]];
onEvent[_, event : ("Crashed" | "Exited"), {id_, status_, code_, 0}] := (
  AssociateTo[failures, id -> <|"Event" -> event, "Code" -> code|>];
  If[id > 0, llAcknowledge[id]];
);
task = llOnEvent[onEvent];              (* attached before spawning *)
pid = llStart[llinkWorker];             (* once, not once per request *)

id = llSubmitWXF[ExportByteArray[
  MySymbol1[1, 2, 3], "WXF", PerformanceGoal -> "Speed"]];
(* Returns immediately after staging and sending the command.
   WL can evaluate other expressions while the worker calculates.
   Later, the handler stores results[id] == 6. *)
```

`llSubmitWXF` stages the serialized bytes and submits them in **one LibraryLink
call**, preventing independently submitted callers from interleaving those two
steps. The command carries the byte length and a monotonically increasing
request ID. It uses a nonblocking socket send on POSIX and overlapped pipe I/O
on Windows; it does not wait for computation.
Only setup (`llStart`), serialization, the local staging copy, and result import
run synchronously in WL. Startup has bounded five-second handshake waits.

For explicit control, the equivalent two-step interface is:

```wl
inputLength = llLoadInput[ExportByteArray[
  MySymbol[{{1, 2}, {3, 4, 5}}, 33., 90.], "WXF", PerformanceGoal -> "Speed"]];
id = llInvoke[inputLength];
```

Do not interleave separate callers between `llLoadInput` and `llInvoke`; prefer
`llSubmitWXF` in handlers or other independently submitted code. `llInvoke`
requires the actual staged length, not buffer capacity.

### Completion and crash notifications

On macOS, a small host-side listener sleeps indefinitely in `kqueue` on socket readability,
child exit, and a shutdown event. It calls LibraryLink's `raiseAsyncEvent` with
metadata only; it never evaluates WL, accesses ByteArrays, consumes a reply, or
reaps the child. WL registers the handler through
``Internal`CreateAsynchronousTask`` and
`createAsynchronousTaskWithoutThread`, following the examples shipped in
`SystemFiles/Links/LibraryLink/Examples.m`. This WL entry point is **internal**;
its behavior was verified on the installed Engine 15, and should be rechecked
when changing Wolfram versions.

The handler receives:

```wl
handler[task, "Completed", {requestID, 2, resultCode, outputLength}]
handler[task, "Crashed",   {requestID, 4, signalNumber, 0}]
handler[task, "Exited",    {requestID, 3, exitCode, 0}]
```

A successful WXF result has `resultCode == 0`. Crash and exit events arrive
without a WL polling loop, including a real input-protection fault or a parser
abort. The subscription survives explicit worker restarts. An idle process exit
uses request ID 0. `llStop`/`llRelease` are explicit cancellation and suppress
notifications from the worker they stop.

Events execute when the kernel can dispatch them; they are not a second WL
execution thread. Handler latency does not control buffer safety. Polling and
notification delivery are deduplicated by request ID, so a call to `llPoll` or
`llWait` cannot steal a completion notification. Delayed callbacks can carry an
older ID; the result and acknowledgment APIs reject stale IDs. Event handlers
should catch their own errors. A failed/aborted handler leaves the slot reserved
until an explicit acknowledgement or cancellation.

### Buffer ownership and result lengths

There is **one outstanding invocation** per bound pair. Once accepted, both
regions are reserved until the matching request is acknowledged. A second
submission or `llLoadInput` fails both while the worker is running **and after
completion while the result is still unconsumed**. Calls are rejected rather
than queued or silently overwriting another invocation's data.

`llReadResult[output, outputFirst, id]` checks that this ID has completed,
gets its exact output length, imports the slice below, then acknowledges the
request. A failed import keeps the reservation. To inspect or import manually:

```wl
n = llOutputLength[id];                (* rejects busy/stale/failed results *)
value = ImportByteArray[output[[outputFirst ;; outputFirst + n - 1]], "WXF"];
llAcknowledge[id];                     (* now the next request may be sent *)
```

`llAcknowledge[id]` can also explicitly discard a completed/failed invocation.
It rejects running, stale, and already-acknowledged IDs. Following a crash,
acknowledge the failed ID, then call `llStart[llinkWorker]` to restart. Successful
invocations never restart the child. `llWorkerPID[]` allows checking this.

WL can inspect the original output ByteArray at any time, but raw reads during
work may contain partial results on macOS/Linux, or the previous synchronized
result on Windows. The guarded import helper prevents this;
manual raw reads deliberately bypass that protection. Do not write either
bound region during a pending invocation. Direct mutation outside the host API
cannot be policed by this protocol. A WL assignment to a new ByteArray does not
retarget the existing binding.

### Where copying occurs

`ExportByteArray` creates a fresh WL allocation on every call. `llLoadInput`
(and `llSubmitWXF`) makes one explicit local copy into the reusable input
region. **On macOS/Linux the worker reads those existing pages and writes the
output pages directly**: there is no interprocess payload copy or read-back
synchronization. Output is visible in WL before a handler or wait runs on those
platforms. Windows additionally copies input into its shared section at
submission and copies completed output back on `llWait`/`llOutputLength`; the
wrapper performs this synchronization automatically. WL's final
slice/import creates the result expression in the usual way. Eliminating the
input staging copy would require a serializer that writes into the bound
region, rather than a fresh `ExportByteArray` result.

`"Shared"` retains both arrays inside the kernel. macOS Mach entries and Linux
memfd mappings share only complete pages **inside** their payloads. Allocator headers and neighboring
objects are not exported. The returned offsets are one-based WL indices; `n +
2 page` bytes per array supplies alignment and final-page padding regardless of
the allocator's address. The worker's byte zero corresponds to
`input[[inputFirst]]` or `output[[outputFirst]]`. A bare 128-byte allocation is
too small to export safely this way. The library keeps both Shared references
until release/unload, even if their WL symbols are cleared. Windows uses
one-based offsets of 1 in its separate WL arrays and shared sections.

Input is OS-enforced read-only in the child. Output is write-only by convention,
with a read/write OS mapping. This is process crash isolation, not a
filesystem/network security sandbox. No parent task port is transferred, and
unrelated kernel file descriptors are excluded at spawn. Worker code can still
corrupt its shared output or its final-page padding; output is not transactional.

### API and diagnostics

| WL call | Behavior |
| --- | --- |
| `llPageSize[]` | OS page size. |
| `llZeroCopy[]` | 1 for direct WL page sharing; 0 for the Windows copy backend. |
| `llBind[input, output, capacity]` | Retains the pair; returns `{inputFirst, outputFirst, capacity}`. |
| `llOnEvent[handler]` | Registers/replaces the asynchronous handler while no invocation is pending. May be called before `llStart`. |
| `llStart[path]` | Spawns the persistent protocol-compatible worker, maps buffers, and starts the listener; returns PID. |
| `llSubmitWXF[bytes]` | Loads a WXF ByteArray and invokes atomically; returns request ID. |
| `llLoadInput[bytes]` / `llInvoke[length]` | Explicit staging and submission; returns length / request ID. |
| `llRequestID[]` | Most recently assigned ID. |
| `llOutputLength[id]` | Exact encoded output size, only for a successful, unacknowledged WXF result. |
| `llReadResult[output, first, id]` | Imports the completed result and acknowledges it. |
| `llAcknowledge[id]` | Releases a completed or failed invocation's slot. |
| `llPoll[]` | Immediate, nonblocking status check; optional when using events. |
| `llWait[ms]` | Optional **blocking** wait; 0 polls, -1 waits without a deadline. Use event handlers to keep WL available. |
| `llDetail[]` | Last observed completion code, exit code, or signal, refreshed by `llPoll`/`llWait`. |
| `llWorkerPID[]` | Current PID, or 0 after exit. |
| `llStop[]` | Explicitly kills/reaps the worker and discards the pending job; keeps the binding/subscription. |
| `llRelease[]` | Stops/joins the listener, kills/reaps the worker, removes the async task, releases memory entries and retained arrays. Safe to repeat. |

Status values: **0 ready**, **1 busy/timeout**, **2 result pending**,
**3 exited**, **4 signaled/crashed**, **5 stopped**. LibraryFunction error codes:
1001 invalid lifecycle state (including busy/unconsumed/stale request), 1002
insufficient capacity or wrong request length, 1003 allocation/mapping failure, 1004
OS/launch/listener failure, 1005 protocol failure, 1006 startup timeout/failure,
1007 invalid argument. Each native context owns one worker/pair. Context zero
preserves the original raw API. `llNewContext[]` creates another context;
`llSelectContext[id]` selects it and returns the previous ID;
`llFreeContext[id]` stops/releases it. Selection plus all dependent calls must
be protected against preemption, with the old selection restored on every exit.
`CWorker.wl` handles this automatically, including reentrant callbacks. The
ordinary LibraryLink exports are not registered as thread-safe.
`llNewBuffer[n]` returns a zero-filled ByteArray allocated directly by LibraryLink.
Library unload releases **all** contexts and reaps all of their workers.

The low-level `llSubmit[operation, value, delayMS]` remains for tests. It returns
status 1; obtain its assigned ID with `llRequestID[]` and acknowledge afterward.
Operations: 1 adds a byte value from input into output, 2 fills output, 3 signals
SIGKILL (a synthetic access-violation exit code on Windows), 4 exits with the given code, 5 deliberately writes read-only input, and
6 evaluates `value` staged WXF bytes. `MyDelay[ms, expression]` is a worker-only
demo callback (0–60000 ms) for observing nonblocking WXF jobs. The WXF worker
build keeps parser/capacity checks enabled; malformed data, unknown callbacks,
or exhausted output/scratch capacity abort the child and notify WL.

The tests cover WXF round trips, exact lengths, input/output protections,
busy/unconsumed/stale request rejection, event-driven callback chains with an
unchanged PID, polling/notification races, failure notifications, restart,
cleanup, and unloading during work. The native WXFC tests and original CLI
round trips also remain available through `make test test-wolfram`.

## Standalone WXF evaluator

The C evaluator can also be embedded directly or used through a file-based CLI,
independently of the persistent worker wrapper.

WXFC evaluates one uncompressed WXF expression in C11 on a single thread. It reads a function's head directly from the input, resolves it in a reusable hash table, and calls the registered C function. Each call to `wxf_next_*` consumes the next argument. Nested calls run when their parent reads them. On return, WXFC skips any unread arguments without invoking their heads and resumes at the next argument of the enclosing call. The top-level result is encoded directly into the output buffer.

### Build and run the standalone CLI

```sh
make
./wxfc request.wxf response.wxf
make test
make test-wolfram
```

With Zig on your `PATH`, build and run with `make -B CC='zig cc' && ./wxfc request.wxf response.wxf`.

The example executable has handlers for `MySymbol1`, `MySymbol2` and `MySymbol`. The first sums three integers, the second returns its array, and the third reads its trailing arguments and returns the first argument. The Wolfram example uses `Export[..., "WXF", PerformanceGoal -> "Speed"]`, runs the executable, and imports the result. The CLI defaults to 64 MiB each for scratch and output. Pass sizes in MiB as the third and fourth arguments to override them.

`make` builds the sandbox-oriented executable at `-O3` with `WXFC_UNCHECKED`. This compiles out checks for input bounds, callback argument types, rank, and buffer capacity in the evaluator. Callbacks and buffer sizes must match the request. `make wxfc-checked` builds a version that aborts with a diagnostic on these errors. The C library uses checked mode unless compiled with `-DWXFC_UNCHECKED`.

### Register C callbacks

```c
#include "wxfc.h"

static WxfValue my_symbol1(WxfArgs *args, uint32_t argc)
{
    (void)argc;
    int64_t a = wxf_next_int(args);
    int64_t b = wxf_next_int(args);
    int64_t c = wxf_next_int(args);
    return wxf_int(a + b + c);
}

static const WxfBinding bindings[] = {
    {"Global`MySymbol1", my_symbol1}
};

void setup(WxfSlot slots[2])
{
    wxf_dispatch_init(slots, 2, bindings, 1);
}
```

Initialize the slots once, then pass them and their count to `wxf_eval` on each call. The table compares exact UTF-8 head names, including the Wolfram context. Arguments must be read in order. Use separate C statements for consecutive reads because C does not specify the order in which function arguments are evaluated. A callback can read several nested calls in order to act as a script entry point.

### Data and buffers

- Scalars reach C as `int64_t`, `double`, and NUL-terminated UTF-8 strings. Strings use scratch for the terminator and remain valid for the duration of the callback.
- `WxfArray` starts with a 32-bit element count and exposes rank, dimensions, numeric type, and flat row-major data. Packed and numeric array payloads are borrowed from input. Use the typed element accessors or copy into a matching native C array with `wxf_array_copy_native` when you need aligned native data.
- Ordinary numeric lists use 8 scratch bytes per element, with integers represented as `int64_t` and reals as `double`. Ragged lists keep the first observed dimension at each depth and store only different list lengths as preorder overrides. Empty branches are supported. Nonempty leaves must share a depth and a numeric type. A ragged list can contain packed rows.
- Return a decoded array with `wxf_array` or construct an array from native elements with `wxf_make_array`. Use `wxf_alloc` for callback-generated payloads that must survive the callback. Returned strings likewise need storage that survives the callback. Rectangular lists with elements are emitted as packed arrays. Ragged and empty lists are emitted with Wolfram `List` heads.
- The evaluator uses no heap allocations. A scalar-only evaluation can run with zero scratch. When a callback returns a scalar, its scratch is immediately reusable. Scratch used by string and array results stays available through enclosing callbacks and final encoding.

For repeated calls in one process, allocate disjoint input, scratch, and output buffers once. Fill the input buffer with each request and pass its actual length to `wxf_eval`. Read the returned number of bytes from output before the next call overwrites them. `wxf_eval` resets its cursor and scratch offsets for each call, so all three buffers and the dispatch table can be reused without clearing or reallocating them. The file-based CLI allocates its buffers once per invocation.

```c
size_t used = wxf_eval(input, input_size, scratch, scratch_capacity,
                       output, output_capacity, slots, slot_count);
```

The subset covers machine integers and reals, C strings without embedded NUL, and real or integer arrays up to rank 32 and 32-bit element counts. Associations, arbitrary-precision numbers, complex values, and compressed WXF are outside this subset. See the [Wolfram WXF format description](https://reference.wolfram.com/language/tutorial/WXFFormatDescription.html).

### In-memory benchmarks

```sh
make -B CC='zig cc' bench
```

Measured on an Apple M1 with Zig 0.17.1 at `-O3` in unchecked mode. Each time is the median of five batches after warm-up, divided by the number of calls per batch. The timer covers WXF parsing, dispatch, callback math, and result encoding. Input construction and file I/O happen outside the timed loop. The benchmark reuses the same three buffers and dispatch table throughout.

| Workload | WXF input | Median per call |
| --- | ---: | ---: |
| Add three integers | 28 bytes | 28 ns |
| Sum of squares, 16 packed Float64 values | 148 bytes | 26 ns |
| Scale-add, 16 packed Float64 values | 164 bytes | 41 ns |
| Sum of squares, 1 million packed Float64 values | 8 MB | 0.95 ms |
| Scale-add, 1 million packed Float64 values | 8 MB | 0.52 ms |
| Sum of squares, 8 million Float64 NumericArray values | 64 MB | 7.59 ms |
| Scale-add, 8 million Float64 NumericArray values | 64 MB | 4.82 ms |

Sum of squares uses a single running total and returns one real. Scale-add computes `1.25 * x + 0.5` for each element, writes the transformed values into scratch, and encodes a packed Float64 result of the same length. Both callbacks read the input payload directly.

References: [WXF import/export](https://reference.wolfram.com/language/ref/format/WXF.html),
[Wolfram shared NumericArray ownership](https://reference.wolfram.com/language/LibraryLink/tutorial/InteractionWithWolframLanguage.html),
[asynchronous tasks](https://reference.wolfram.com/language/tutorial/AsynchronousTasks.html),
and [Apple named memory entries](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/KernelProgramming/vm/vm.html).
