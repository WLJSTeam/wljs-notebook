# Misc

A standalone Wolfram Language paclet for events, promises, asynchronous control flow, parallel evaluation, isolated workers, and small language utilities.

Misc has **no dependency on WLJS**. It runs in a Wolfram Language kernel and can be loaded directly from a cloned repository with `PacletDirectoryLoad`.

## Installation

Clone this repository to a local directory, then register the directory containing `PacletInfo.wl`:

```wolfram
PacletDirectoryLoad["/absolute/path/to/Misc"];
```

If you are using a checkout of the WLJS repository, use its `Packages/Misc` directory instead. Registration applies to the current kernel session; run it again after restarting the kernel.

Load the modules you need with `Needs`:

```wolfram
Needs["CoffeeLiqueur`Misc`Events`"];
Needs["CoffeeLiqueur`Misc`Events`Promise`"];
Needs["CoffeeLiqueur`Misc`Async`"];
Needs["CoffeeLiqueur`Misc`Parallel`"];
Needs["CoffeeLiqueur`Misc`Workers`"];
Needs["CoffeeLiqueur`Misc`Language`"];
```

There is no umbrella loader: use the individual contexts above. Dependencies between these modules load automatically. For example, loading `Async` also loads events and promises.

Timers and asynchronous scheduling require a kernel with `SessionSubmit` and `ScheduledTask`. Parallel evaluation and workers additionally require the ability to launch extra Wolfram kernels. No JavaScript runtime, browser, or WLJS frontend is required.

## Events

```wolfram
Needs["CoffeeLiqueur`Misc`Events`"];

event = EventObject[];
EventHandler[event, {"Message" -> Function[data, Print[data]]}];

EventFire[event, "Message", "Hello from Misc"];
(* Prints: Hello from Misc *)

EventRemove[event];
```

Handlers run synchronously when an event fires. An event can be an `EventObject` or a string ID shared by producers and consumers.

| Function | Purpose |
| --- | --- |
| `EventObject[]` | Create an event with a generated ID. |
| `EventObject[id]` | Wrap an existing string ID. |
| `EventHandler[event, {pattern -> function, ...}]` | Register functions that receive the dispatched data. |
| `EventHandler[event, function]` | Register a handler for string event names. |
| `EventFire[event, name, data]` | Dispatch a named event. |
| `EventFire[event, data]` | Dispatch data using the default event name. |
| `EventRemove[event, pattern]` | Remove the handler registered under that exact pattern. |
| `EventRemove[event]` | Remove all handlers for the event. |
| `EventJoin[event1, event2, ...]` | Forward source events into a new event object. |
| `EventClone[event]` | Create a forwarding branch from an event. |

Handler rules use Wolfram Language pattern matching. Dispatch selects the first matching rule; registering the same key again replaces its previous handler.

Event objects can carry metadata:

```wolfram
event = EventObject[<|
  "Id" -> CreateUUID[],
  "Initial" -> <|"Count" -> 0|>
|>];

EventHandler[event, Print];
EventFire[event];              (* Dispatches the stored Initial value *)
event["Id"]                   (* Reads a metadata field *)
EventRemove[event];
```

`Delete[event]` and `DeleteObject[event]` also remove an event's handlers. `Join[event1, event2, ...]` is an alias for `EventJoin` when its arguments are event objects. `EventHandler[Null, rules]` creates an `EventListener` without binding it to an existing event.

**Kernel integration:** the event API lives in the `System` context. Loading this module clears and replaces the built-in `EventHandler`, including its notebook UI behavior. Use a separate kernel if you also need the standard notebook `EventHandler`.

## Promises

```wolfram
Needs["CoffeeLiqueur`Misc`Events`Promise`"];

promise = Promise[];
Then[promise,
  Function[value, Print["Result: ", value]],
  Function[reason, Print["Rejected: ", reason]]
];

promise["Resolve", 42];
(* Prints: Result: 42 *)
```

Use `promise["Reject", reason]` to reject a promise. The equivalent event forms are `EventFire[promise, "Resolve", value]` and `EventFire[promise, "Reject", reason]`.

- `PromiseQ[expr]` tests whether an expression is a promise.
- `Then[promise, onResolve, onReject]` registers completion callbacks; the rejection callback is optional.
- `Then[value, onResolve]` calls the callback immediately for an ordinary value.
- `Then[{promise1, promise2, ...}, onResolve, onReject]` collects results in input order and passes the resulting list to `onResolve`.
- `WaitAll[promise, timeout]` blocks while polling for completion, returning the resolved or rejected payload. The default timeout is 15 seconds; a timeout returns `$Failed`.

These are lightweight callback primitives. `Then` does not create a new chained promise. Use one consumer per promise: registering another pending callback replaces the previous one, and a result stored before registration is consumed by the first subsequent `Then`.

## Asynchronous functions and timers

```wolfram
Needs["CoffeeLiqueur`Misc`Async`"];

delayedSquare = AsyncFunction[x,
  Await[PauseAsync[0.1]];
  x^2
];

Then[delayedSquare[5], Print];
(* Prints 25 after the delay, when the kernel services scheduled tasks *)
```

`AsyncFunction[args, body]` builds a function whose execution can suspend at `Await[expr]` and resume when the promise completes. A body that does not suspend can return an ordinary value; `Then` accepts either form.

The transformation supports statement sequences, assignments, `Module`, `With`, `If`, `Which`, `Switch`, and `Return`. `WhileAsync` additionally supports `Break` and `Continue`, including across suspension points. It does not recursively transform arbitrary Wolfram Language expressions. Assign awaited values before using them inside other expressions:

```wolfram
doubleResult = AsyncFunction[p,
  Module[{value},
    value = Await[p];
    2 value
  ]
];
```

### Timers

```wolfram
timeout = SetTimeout[Print["Once"], 500];
interval = SetInterval[Print["Tick"], 1000];

(* Cancel timers when they are no longer needed: *)
CancelTimeout[timeout];
CancelInterval[interval];
```

`SetTimeout` and `SetInterval` take numeric delays in **milliseconds**, or a time `Quantity`. Both return a `TaskObject`. `PauseAsync[seconds]` takes **seconds** and returns a promise. `Snooze[]` returns a promise scheduled with a short delay, allowing execution to resume in a later session task.

These helpers use the kernel's session-task scheduler. Keep the kernel alive and allow it to service scheduled tasks; starting an asynchronous operation does not keep a command-line script alive after it exits. Asynchronous functions cooperate within one kernel; use parallel kernels or workers for computation in separate processes.

**Scheduling integration:** loading `Async` modifies the internal `System\`Dump\`iSessionSubmit` definition so expressions submitted without an explicit `ScheduledTask` are wrapped in a one-shot task with a 1 ms delay. This affects the current kernel session and relies on an internal Wolfram implementation detail.

### Asynchronous iteration

```wolfram
Then[
  TableAsync[
    Await[PauseAsync[0.01]];
    i^2,
    {i, 1, 4}
  ],
  Print
];
(* Prints: {1, 4, 9, 16} *)
```

`TableAsync` collects results; `DoAsync` performs iterations and resolves to `Null`. Both run sequentially and accept a single iterator in the forms `{n}`, `{i, n}`, `{i, min, max}`, `{i, min, max, step}`, or `{i, values}`. A rejected iteration becomes `$Failed` in `TableAsync`; `DoAsync` continues to the next iteration.

`WhileAsync[test, body]` returns a promise and allows `Await` in both the test and body:

```wolfram
countToThree = AsyncFunction[{},
  Module[{i = 0},
    WhileAsync[i < 3,
      Await[PauseAsync[0.01]];
      i++;
    ];
    i
  ]
];

Then[countToThree[], Print];
(* Prints: 3 *)
```

For manually driven task queues, `MicrotaskSubmit[expr]` queues a held expression and `MicrotasksRun[]` runs a pass over queued tasks. Use `MicrotaskSubmit[expr, "Continuous" -> True]` to run a task on every pass and `Delete[task]` to remove it. The microtask queue has no automatic scheduler.

## Parallel evaluation

```wolfram
Needs["CoffeeLiqueur`Misc`Parallel`"];
LaunchKernels[];

Then[ParallelSubmitAsync[Total[Range[1000000]]], Print];
```

`ParallelSubmitAsync[expr]` evaluates a held expression on a parallel kernel and returns a promise for the result. Launch kernels first; submission returns `$Failed` if none are available. Distribute any custom definitions needed by the expression using the usual parallel-kernel tools.

`ParallelSubmitFunctionAsync[function, args...]` appends a completion callback to the arguments. The function must call that callback to resolve the promise:

```wolfram
Then[
  ParallelSubmitFunctionAsync[
    Function[{x, done}, done[x^2]],
    12
  ],
  Print
];
(* Prints: 144 *)
```

The module polls the parallel queue using a session timer. Call `CloseKernels[]` after pending work has completed if you no longer need the kernels.

## Isolated workers

Workers are separate Wolfram kernel processes connected through WSTP. Each worker has its own definitions and state; exchange data using events.

```wolfram
Needs["CoffeeLiqueur`Misc`Workers`"];

worker = WorkerLaunch[
  EventHandler[Null, {
    "Square" -> Function[x, EventFire[Null, "Result", x^2]]
  }]
];

EventHandler[worker, {"Result" -> Print}];
EventFire[worker, "Square", 12];
(* Prints 144 when the parent kernel polls the worker *)

(* Run after receiving the result: *)
WorkerClose[worker];
```

Inside the worker, `Null` refers to its communication endpoint with the parent. In the parent, use the returned `WorkerObject` as the event source or destination.

- `WorkerLaunch[expr]` launches a worker and evaluates the held expression there.
- `WorkerLaunch["/absolute/path/to/worker.wl"]` loads worker code from a file; a `File[...]` argument is also accepted.
- `Workers[]` exposes the worker pool.
- `WorkerReadyQ[worker]` checks whether the worker's link is valid; it does not report completion of application work.
- `WorkerClose[worker]` closes the link and removes its event handlers.

Workers launch the kernel executable from `$CommandLine` with `-noinit`; initialize any additional packages or definitions in the worker itself. Parent-side delivery uses a session timer.

## Language utilities

```wolfram
Needs["CoffeeLiqueur`Misc`Language`"];
```

`AbortableTable` keeps completed results if evaluation is aborted:

```wolfram
AbortableTable[
  If[i == 4, Abort[]];
  i^2,
  {i, 6}
]
(* {1, 4, 9} *)
```

It accepts `Do`-style iterators. Multiple iterators collect results into a flat list.

`LeakyModule` behaves like `Module` while recording its localized symbols in a list for inspection or manual cleanup:

```wolfram
locals = {};

LeakyModule[{x = 2, y = 3},
  x + y,
  "Garbage" :> locals
]
(* 5 *)

locals
(* A list containing the held localized symbols *)
```

Use a delayed rule (`:>`) for `"Garbage"` so the package can append to the supplied symbol. Recording symbols does not remove them automatically.

## License

MIT, as declared in `PacletInfo.wl`. 
