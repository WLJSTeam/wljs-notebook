# PyWorker & WXFPython

Run Python in a persistent background process from Wolfram Language. Each worker
owns a Python namespace, a FIFO request queue, and two shared memory buffers.
Load the paclet from the checkout and launch a worker with your system Python.

⚠️ This library is still in developement

> __AI disclosure__: architecture, API, LLink were designed by human, native python bindings were written using LLM

## Tested platforms
- [x] MacOS ARM64 (no xcode)
- [ ] MacOS x86
- [ ] Linux ARM64
- [ ] Linux x86
- [x] Windows x86

Note that no building step is needed

## First run

From the project directory, run `wolframscript -file Examples/QuickStart.wls`.
In a notebook, load the package in its own cell.

```wl
PacletDirectoryLoad["/absolute/path/to/PyWorker"];
Needs["CoffeeLiqueur`PyWorker`"]
```

Then evaluate the following. The first launch can take longer while it installs
NumPy. Both submissions return integer request IDs immediately after queueing.

```wl
w = pyLaunch[];

pyExec[w, "
def my_symbol(args, env):
    a = interpretate(args[0], env)
    b = interpretate(args[1], env)
    return a * b

core.MySymbol = my_symbol
print('ready')
", Print, Print];
```

```wl
pyRun[w, MySymbol[6, MySymbol[2, 3]], Print, Print];
(* The callbacks print 36 *)
```

Once finished, evaluate `pyKill[w]`. In a script, keep the kernel alive until
the callbacks arrive, as in [QuickStart.wls](Examples/QuickStart.wls).

## Launch and dependencies

Use a 64-bit CPython 3.9+ installation with ctypes. The default searches PATH
and common Homebrew locations. On Windows, it also tries the `py -3` launcher
when no compatible interpreter is found on PATH. Pass the Python executable to
choose a specific interpreter, including one inside an existing virtual environment.

```wl
w = pyLaunch["/path/to/venv/bin/python", "BufferSize" -> 64*1024^2];
pyWorkerInformation[w]
```

At launch the package checks for NumPy and any modules you declare. When a
module is missing it uses Python's venv and pip to install missing distributions
into a private environment under
`$UserBaseDirectory/ApplicationData/PyWorker/Environments`. The cache key
includes the interpreter, version, and requested packages. Subsequent launches
reuse that environment. The selected Python installation is left unchanged.
Installation uses the configured pip index and can require network access.

| Launch option | Effect |
| --- | --- |
| `"Packages" -> {"numpy", "pandas"}` | Require these import names. A setup failure returns `Failure` before starting the worker. |
| `"Packages" -> <|"PIL" -> "Pillow"|>` | Map an import name to a different pip distribution name. |
| `"AutoInstall" -> False` | Skip installation. Explicitly requested modules must already exist. |
| `"BufferSize" -> 16*1024^2` | Default capacity in bytes **per direction**, including the WXF envelope. Minimum 128 bytes. |
| `"MaxQueueLength" -> 1024` | Maximum unfinished jobs, including the active request. |
| `"MaxQueueBytes" -> Infinity` | Limit retained serialized request bytes. Set a finite value for sustained large submissions. |

NumPy is optional unless you list it in `"Packages"`. If automatic setup of
NumPy alone fails, the worker warns and falls back to Python memoryviews.
Declare any other dependencies at launch. Imports inside arbitrary Python
source follow regular Python behavior and can raise `ModuleNotFoundError`.
Use only trusted Python code and package names. Workers have your user account's
filesystem and network access.

## Defining and calling handlers

`pyExec[w, source, onResult, onError]` runs source in the existing namespace.
The final expression is evaluated once. Python-level stdout is captured with
its original line endings.

| Source | Value delivered to onResult |
| --- | --- |
| `x = 21` | `Null` |
| `x * 2` | `42` |
| `print('ok')` | `"ok\n"` |
| `print('ok'); x * 2` | `<|"Output" -> "ok\n", "Result" -> 42|>` |
| `object()` | `"[object]"` |

Notebook cells use `"SeparateOutput" -> "Display"` to capture explicit
`display(obj)` calls and individual `print()` calls to cell stdout as ordered
output cells. Other text writes to stdout and stderr are buffered together.
The callback receives `{records, trailingText, result}` when the cell finishes.
Each record is a `{mimeType, payload}` pair. PNG and JPEG payloads arrive as
`ByteArray`. Other supported formats carry strings. On a Python exception,
the failure's `"DisplayOutput"` field contains any output emitted before it.

Use `"OnNewSymbols" -> handler` to receive the names that a successful
`pyExec` added to `core`. This example starts with a fresh worker.

```wl
pyExec[w, "core.Double = lambda args, env: 2 * interpretate(args[0], env)",
  None, Print, "OnNewSymbols" -> Print]
(* Prints {"Double"}. *)
```

The result callback runs first. The symbol callback then receives a list of
strings in registration order, or `{}` if the call added no names. Reassigning
an existing name, deleting a name, and defining a regular Python global all
leave it out of the list. Failed and interrupted requests follow the usual
error callback path. You can combine this option with `"WorkingDirectory"`.

For a local import, temporarily change the process directory and prepend it to
the module search path. Both are restored even if the script raises. Imported
modules remain cached as usual.

```wl
pyExec[w, "import helpers; helpers.answer()", Print, Print,
  "WorkingDirectory" -> "/path/to/project"]
```

A fifth positional directory string also works. `pyRun[w, expression, onResult,
onError]` uses normal WL evaluation before serialization. Use undefined WL
heads for Python functions. With a single live worker you can omit the worker
in `pyRun`. With several live workers, pass the handle explicitly.

Handlers receive the decoded arguments and a shared per-request Python dictionary.
Nested calls remain unevaluated until the handler calls `interpretate`. For
example, the unused branch below can refer to an unregistered head.

```python
def choose(args, env):
    index = 1 if interpretate(args[0], env) else 2
    return interpretate(args[index], env)

core.ChooseBranch = choose
```

After loading that code with `pyExec`, try
`pyRun[w, ChooseBranch[True, 7, UnknownHead[]], Print, Print]`.
Handlers for bare symbols receive `args=None`. A zero-argument call receives
an empty list. Resolution checks `env["scope"]` first, then `core`, trying the
full context-qualified name before the short name in each. For example,
``setattr(core, "Demo`MySymbol", my_symbol)`` registers a specific WL context.

## Worker events

In a notebook Python cell, use `kernel.io` to send an event while the cell is
running. The event payload follows the same conversions as a Python return
value. Each serialized event, including its ID and optional topic, must fit in
the worker's `"BufferSize"`.

| Python | Wolfram Language |
| --- | --- |
| `kernel.io.fire("job", {"step": 3})` | `EventFire["job", <\|"step" -> 3\|>]` |
| `kernel.io.fire("job", 75, "progress")` | `EventFire["job", "progress", 75]` |
| `kernel.io.poke("job")` | `EventFire["job", True]` |

Standalone workers accept `pyLaunch["OnEvent" -> handler]`. The handler
receives `handler[id, payload]` or `handler[id, topic, payload]`. The default
is `None`. Notebook workers use `EventFire` as their handler.

## Type conversions for `pyRun`

`pyRun[w, MySymbol[x], onResult, onError]` sends the evaluated Wolfram
expression to the Python worker. Inside the registered Python handler,
`interpretate(args[0], env)` gives you the value of `x`. The worker
automatically encodes the handler's return value for `onResult`.

### Wolfram argument → Python value

| Wolfram value passed to the handler | Python value from `interpretate` |
| --- | --- |
| `Null` | `None` |
| `True`, `False` | `True`, `False` (Python `bool`) |
| `Integer`, including large integers | `int` |
| Machine `Real` | `float` |
| Arbitrary-precision `Real` | `float`, rounded to machine precision |
| `Rational`, e.g. `1/3` | `float` from division |
| `Complex`, e.g. `2 + 3 I` | `complex` with floating-point components |
| `String` | `str` (UTF-8 text) |
| `ByteArray` | `bytes` |
| Ordinary `List`, including mixed, ragged and empty lists | `list`, with each element interpreted recursively |
| Packed numeric list, e.g. a packed `Range[1000]` | Read-only NumPy `ndarray` with the serialized shape and dtype |
| `NumericArray` | Read-only `wxf.NumericArray`, a NumPy `ndarray` subclass that retains the WL wrapper on return |
| `Association` | `dict`. Keys and values are interpreted recursively. Keys must be hashable in Python. Delayed rules lose their delayed semantics. |
| Registered symbol or call, e.g. `MySymbol[x]` | Result of its Python handler. The handler receives `args=None` for a bare symbol, `[]` for a zero-argument call, or a list of arguments for a call with arguments. |
| Unregistered symbol or function head | Interpreting it raises an error delivered to `onError`. A handler can skip an unused argument. |

With NumPy unavailable, packed lists and `NumericArray` inputs arrive as
read-only `memoryview` objects. Complex arrays have an extra final axis of
length two holding the real and imaginary components.

### Python return value → Wolfram result

| Python value returned by the handler | Wolfram value passed to `onResult` |
| --- | --- |
| `None` | `Null` |
| `bool` | `True` or `False` |
| `int` | `Integer`, including values outside the signed 64-bit range |
| Finite `float` | Machine `Real` |
| Finite `complex` | `Complex` with machine-real components |
| `str` | `String` |
| `bytes`, `bytearray` | `ByteArray` |
| `list`, `tuple` | `List`, with elements encoded recursively |
| `dict` | `Association`, with keys and values encoded recursively as immediate rules |
| NumPy scalar, or a zero-dimensional `ndarray` | Its scalar value, using these same conversion rules. For example, `np.int32(7)` becomes `7`. |
| Ordinary `ndarray` with a supported signed integer, real or complex dtype | Packed numeric `List` with the array's shape |
| Ordinary `ndarray` with a supported unsigned integer dtype | `NumericArray` with the matching unsigned type |
| `wxf.NumericArray` with a supported numeric dtype | `NumericArray` with the matching type, including signed, real and complex types |
| Boolean `ndarray` | Nested or one-dimensional `List` of `True` and `False` |
| Standard-library `array.array` or a new numeric `memoryview` | Signed integer and real formats become packed lists. Unsigned formats become `NumericArray`. For example, `memoryview(b"abc")` returns an `"UnsignedInteger8"` numeric array. |
| Original fallback `memoryview` returned in the same request | Preserves the input's packed-list or `NumericArray` representation, element type and shape for nonempty arrays |
| Supported numeric array with zero elements | `{}`. Shape and element type are lost. |
| Other objects, or arrays with unsupported dtypes such as `float16`, string or object | The literal string `"[object]"` |

### Numeric array element types

Use this table to look up the NumPy dtype of an incoming WL `NumericArray`
or the WL element type of a returned array. The last column applies to a
new, nonempty, ordinary NumPy array.

| WL `NumericArrayType` | NumPy dtype | WL result for ordinary `ndarray` |
| --- | --- | --- |
| `"Integer8"` | `int8` | Packed integer list |
| `"Integer16"` | `int16` | Packed integer list |
| `"Integer32"` | `int32` | Packed integer list |
| `"Integer64"` | `int64` | Packed integer list |
| `"UnsignedInteger8"` | `uint8` | `NumericArray` |
| `"UnsignedInteger16"` | `uint16` | `NumericArray` |
| `"UnsignedInteger32"` | `uint32` | `NumericArray` |
| `"UnsignedInteger64"` | `uint64` | `NumericArray` |
| `"Real32"` | `float32` | Packed real list |
| `"Real64"` | `float64` | Packed real list |
| `"ComplexReal32"` | `complex64` | Packed complex list |
| `"ComplexReal64"` | `complex128` | Packed complex list |

### Using literal and packed lists in the same handler

For numerical operations, `np.asanyarray` converts a Python list and reuses
an existing NumPy array. The same handler can then accept either WL representation.

```wl
pyExec[w, "
import numpy as np
def summarize(args, env):
    data = np.asanyarray(interpretate(args[0], env))
    return {'mean': data.mean(), 'doubled': data * 2}
core.SummarizeData = summarize
", None, Print];

pyRun[w, SummarizeData[{1, 2, 3, 4, 5}], Print, Print];
pyRun[w, SummarizeData[Range[1000]], Print, Print];
```

- **Input array views are read-only and valid for the current request.** The next job
  reuses the buffer. Use `saved = interpretate(args[0], env).copy()` with NumPy
  to retain data or modify it. Without NumPy, use `.tolist()` or `.tobytes()`.
  Fallback complex views have a final axis of real/imaginary pairs.
- Contiguous little-endian output goes directly into the shared WXF reply.
  Strided or byte-swapped data may need a contiguous temporary. WL serializes
  the input and materializes the returned slice. Windows also copies the
  resulting bytes from a mapped section into the WL buffer. The `"ZeroCopy"`
  information field describes direct sharing of WL buffer pages only.
- Increase the buffer before launch for larger requests. The
  [large-array test](Tests/LargeArray.wls) sends and receives 32 MB each way.

## Interrupting a request

Use `pyInterrupt[w]` to interrupt the active `pyExec` or `pyRun`. If a stop
button or timer belongs to one specific request, pass its ID to avoid
interrupting a later job after the original has finished.

```wl
w = pyLaunch[Function[problem, Print["Worker crashed ", problem]]];
id = pyExec[w, "import time; time.sleep(60)", Print, Print];
pyExec[w, "6 * 7", Print, Print];  (* waits behind the sleep *)
pyInterrupt[w, id]
(* The error callback receives Failure["Interrupted", ...].
   The queued request then prints 42 in the same process. *)
```

- `True` means the interrupt was requested. A job that already finished can
  still deliver its normal result. `False` means the worker has no matching
  active job or the same job was already signalled. Queued jobs are untouched.
- An uncaught interrupt goes to the request's error callback with the
  `"Worker"` and `"RequestID"` fields. Python globals, imports and handlers
  remain available. Changes made before interruption are not rolled back.
- This is cooperative. The worker raises a subclass of `KeyboardInterrupt`
  on Python's main thread. A handler can catch it and return a normal result.
  Blocking system calls or native extensions can delay delivery. Code that
  suppresses interrupts or replaces the SIGINT handler can prevent delivery.
  Use `pyKill[w]` if the process must be stopped.
- macOS and Linux use SIGINT. Windows uses an inherited event and a listener
  thread that requests a main-thread interrupt. The native request ID in shared
  memory prevents stale notifications from cancelling a different job.

## Failures and lifecycle

An accepted request invokes its result or error callback once. Use `None` to
ignore a callback. A Python exception produces `Failure["PythonError", …]`
with a `"Traceback"` field. Subsequent requests can continue. Local rejection
such as an oversized input or a full queue returns `Failure` synchronously
without scheduling a callback. An oversized result goes to the error callback.

`pyWorkerInformation[w]` reports the interpreter path, PID, state, queue sizes,
retained bytes, capacity and restart count. `pyKill[w]` releases the worker
and reports cancellation to unfinished requests. Register a crash handler with
`pyLaunch[onCrash]`, `pyLaunch["OnCrash" -> onCrash]` or
`pyLaunch[path, onCrash, opts]`. Use `Automatic` for system discovery.
A missing Python executable returns `$Failed` synchronously. Dependency failures
for required packages return a diagnostic `Failure`. Neither invokes the handler.

The handler receives one `Failure` for abnormal process death (a fatal signal
or nonzero exit status). Clean exits, normal Python errors, interrupts and
`pyKill` skip this handler. A pending request still has its own error callback.
Automatic restart is disabled by default.
`"AutoRestart" -> True` creates a **fresh namespace** after a crash. Reload
definitions yourself. Retrying a command can repeat side effects, so
`"RetryFailedCommand"` defaults to False. The default limits are one retry
per command and ten restarts per worker.

## Layout and validation

- `Kernel/` contains the WL package, dependency setup, queue and LibraryLink loader.
- `Python/` contains the persistent interpreter, WXF codec and process entry point.
- `Native/` adapts asynchronous LibraryLink transport. A small C bridge
  loaded via ctypes maps process memory and exchanges control messages.
- `LibraryResources/` includes macOS 11+ ARM64 and x86-64, Linux ARM64 and
  x86-64 (kernel 5.3+, glibc 2.34+, procfs), and Windows 10+ x86-64 builds.
  macOS uses the private registered-ports spawn API for Mach memory entries.
  Linux uses memfd and Windows uses shared sections.

Runtime integration was exercised on macOS ARM64 with Wolfram Engine 14.1
and CPython 3.14. Other platforms were cross-built only.

```sh
python3 -m unittest discover -s Tests
wolframscript -file Tests/Integration.wls
wolframscript -file Tests/Interrupt.wls
wolframscript -file Tests/LargeArray.wls
```

To rebuild the precompiled libraries, pass the Wolfram installation's
`SystemFiles/IncludeFiles/C` directory to `python3 Native/build.py --include
"/path/to/headers"`. Use `--systems Linux-x86-64 Windows-x86-64` to select
targets. Linux and Windows use system Zig. Mac builds use Apple's SDK and
Clang on macOS. The build writes per-platform SHA-256 manifests.

## Benchmarks

Run `wolframscript -file Benchmarks/Workers.wls` from this directory.


The table shows the range of medians from two runs on an Apple M1 with 16 GB
RAM, Wolfram Engine 14.1, CPython 3.14.7 and NumPy 2.5.5. Each worker had
40 MiB per direction. Launch includes the cached dependency check and worker
startup, excluding first-time installation and user handler definitions.

| Operation | Samples per run | WXFPython |
| --- | ---: | ---: | 
| Launch | 5 | 134–135 ms | 
| Scalar identity | 1,000 | 134 µs | 
| Nested addition | 500 | 137–139 µs | 
| pyExec evaluating 6 * 7 | 300 | 157–158 µs |
| Queued scalar calls/s | 5 × 1,000 | 7,812–7,869 | 
| 80 kB echo | 200 | 178–180 µs | 
| 8 MB echo | 50 | 5.67–5.79 ms | 
| 32 MB echo | 25 | 23.79–23.91 ms | 
| 8 MB NumPy sum | 50 | 1.32–1.35 ms | 
| 32 MB NumPy sum | 25 | 7.00–7.19 ms | 
| 32 MB NumPy multiply by two | 25 | 28.64–28.83 ms | 

Single-request times run from WL submission through callback entry, including
serialization, transport, computation and decoding. Echoing 32 MB each way in about 24 ms corresponds
to 2.7 GB/s of combined application payload. 