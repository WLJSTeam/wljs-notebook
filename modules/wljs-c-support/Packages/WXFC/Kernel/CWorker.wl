(* Persistent, queued LibraryLink workers. Load once with Get[.../CWorker.wl]. *)
BeginPackage["CoffeeLiqueur`CWorker`"];

cLaunch::usage = "cLaunch[path, onCrash, opts] allocates shared buffers and launches an independent persistent worker. onCrash receives a Failure with crash/recovery details. OnEvent receives the UTF-8 event ID sent by wxf_raise. OnStandardOutput receives nonempty startup stdout as a single string.";

cRun::usage = "cRun[worker, expression, onResult, onFailure] serializes and queues a request, returning its integer ID. onResult[value] or onFailure[Failure[...]] is called once.";

cKill::usage = "cKill[worker] kills that worker, releases buffers, and reports cancellation to its unfinished requests.";

cWorker::usage = "cWorker[id] is an opaque handle to a persistent C worker.";

cWorkerInformation::usage = "cWorkerInformation[worker] returns state, PID, queue and memory counters without waiting.";

cCompile::usage = "cCompile[text or File[path], outputName] builds C callbacks with bundled Zig into a persistent worker under $TemporaryDirectory/CWorker/Workers, adding the worker runtime automatically. Returns an absolute executable path, or emits a message and returns Failure. Use #pragma link with a quoted library path to add a linker input from C source. An optional void setup(void) runs once at worker startup. An optional void loop(void) runs repeatedly while idle. Static WxfValue callbacks are registered automatically, or supply bindings[] for explicit names. OnNewSymbols receives the list of binding names after a successful build. Only the filename part of outputName is used. Use Compiler to override bundled Zig, IncludeDirectories to add header search paths, and ReportFunction to receive diagnostic strings instead of error messages.";

cCompile::error = "`1`";

cRun::callback = "A callback aborted or threw an uncaught value; the worker queue remains usable.";

$cMessageLimit::usage = "Maximum CWorker diagnostics per $cMessageInterval seconds (default 3), plus one suppression notice. Set to 0 for silence or Infinity for no limit. User callback output is unaffected.";

$cMessageInterval::usage = "Duration in seconds of CWorker's shared diagnostic rate-limit window (default 5).";

cWorker::msglimit = "Further CWorker messages are suppressed for up to `1` seconds. Failure values and callbacks are unaffected.";

If[!ValueQ[$cMessageLimit], $cMessageLimit = 3];

If[!ValueQ[$cMessageInterval], $cMessageInterval = 5];

Options[cLaunch] = {
	"OnStandardOutput" -> None,
	"OnEvent" -> None,
	"BufferSize" -> 1024*1024*64,
	"MaxQueueLength" -> 1024,
	"MaxQueueBytes" -> 64*1024*1024,
	"AutoRestart" -> False,
	"RetryFailedCommand" -> True,
	"MaxRetries" -> 1,
	"MaxRestarts" -> 10
};

Begin["`Private`"];

messageWindowStart = 0.; messageWindowCount = 0;

SetAttributes[workerMessage, HoldFirst];

workerMessage[name_, args___] := Module[{action, interval, limit, now},
	(* Only counters are protected. Never emit frontend output under this guard. *)
	action = PreemptProtect[
		limit = If[$cMessageLimit === Infinity || (IntegerQ[$cMessageLimit] && $cMessageLimit >= 0),
			$cMessageLimit,
			3
		];
		interval = If[NumberQ[$cMessageInterval] && TrueQ[$cMessageInterval > 0], $cMessageInterval, 5];

		now = AbsoluteTime[];
		If[now < messageWindowStart || now - messageWindowStart >= interval,
			messageWindowStart = now;
			messageWindowCount = 0
		];

		Which[
			limit === 0, 0,
			limit === Infinity, 1,
			messageWindowCount < limit,
				++messageWindowCount;
				1,
			messageWindowCount === limit,
				++messageWindowCount;
				2,
			True, 0
		]
	];
	Switch[action,
		1, Quiet[Message[name, args], General::stop],
		2, Quiet[Message[cWorker::msglimit, interval], General::stop],
		_, Null
	]
];

kernelDirectory = DirectoryName[$InputFileName];
cWorkerDirectory = DirectoryName[kernelDirectory];
nativeDirectory = FileNameJoin[{cWorkerDirectory, "Native"}];

Get[FileNameJoin[{kernelDirectory, "build_llink.wl"}]];
Get[FileNameJoin[{kernelDirectory, "cCompile.wl"}]];

(* Keep raw bindings private even if llink.wl was previously loaded globally. *)
Block[{$ContextPath = {"System`", "CoffeeLiqueur`CWorker`Private`"}},
	Get[FileNameJoin[{kernelDirectory, "llink.wl"}]]
];

Get[FileNameJoin[{kernelDirectory, "Queue.wl"}]];
Get[FileNameJoin[{kernelDirectory, "Session.wl"}]];

End[];
EndPackage[];
