safeCallback[None, _] := Null;

safeCallback[callback_, value_] := Module[{outcome},
	outcome = CheckAbort[
		Catch[
			Catch[
				callback[value];
				callbackOK,
				_,
				(callbackBad)&
			]
		],
		callbackBad
	];
	If[outcome =!= callbackOK, workerMessage[cRun::callback]];
	Null
];

(* Protect native context selection and queue mutations, then restore the
   context before running user code. Frontend callbacks such as Print may need
   preemptive evaluation; running them inside PreemptProtect can deadlock.
   This is a per-call list, not a scheduled task or a polling queue. *)
SetAttributes[callbackScope, HoldAll];

callbackScope[expression_] := If[TrueQ[callbackScopeActive],
	PreemptProtect[expression],
	Block[{callbackActions = {}, callbackScopeActive = True},
		(* Async events can be dispatched as an enclosing PreemptProtect exits.
		   Nested handlers append to the outer scope instead of running user code
		   while that outer protected call is still on the stack. *)
		WithCleanup[
			PreemptProtect[expression],
			callbackScopeActive = False;
			Scan[ReleaseHold, callbackActions]
		]
	]
];

deferCallback[None, _] := Null;

deferCallback[callback_, value_] := With[{f = callback, v = value},
	AppendTo[callbackActions, HoldComplete[safeCallback[f, v]]];
	Null
];

deferResume[id_, generation_] := With[{wid = id, gen = generation},
	AppendTo[callbackActions, HoldComplete[resumeWorker[wid, gen]]];
	Null
];

resumeWorker[id_, generation_] := callbackScope[
	If[Head[workers[id]] === Symbol && workers[id]["Generation"] === generation,
		inContext[id, pump[workers[id]]]
	]
];

(* Queue entries are independent downvalues, so enqueue/dequeue do not copy the
   remaining queue. Only serialized bytes and callbacks are retained. *)
cRun[w_, expression_, onResult_, onFailure_:None] := callbackScope[
	Module[{s, bytes, n, id},
		If[!known[w], Return[invalid[]]];
		s = workers[w[[1]]];
		If[s["State"] === "Failed", Return[problem["WorkerFailed"]]];
		If[s["Count"] >= s["MaxCount"], Return[problem["QueueFull"]]];

		bytes = ExportByteArray[expression, "WXF", PerformanceGoal -> "Speed"];
		If[Head[bytes] =!= ByteArray, Return[problem["SerializationFailed"]]];
		n = Length[bytes];
		If[n > s["Capacity"],
			Return[problem["InputTooLarge", <|"Bytes" -> n, "Capacity" -> s["Capacity"]|>]]
		];
		If[s["Bytes"] + n > s["MaxBytes"], Return[problem["QueueBytesExceeded"]]];

		WithCleanup[
			AbortProtect[
				id = ++s["Tail"];
				s["Job", id] = {bytes, onResult, onFailure, 0, n};
				++s["Count"];
				s["Bytes"] += n;
			],
			If[s["State"] === "Idle", inContext[s["Context"], pump[s]]]
		];
		id
	]
];

drop[s_, id_] := Module[{job = s["Job", id]},
	If[Head[job[[1]]] === ByteArray, s["Bytes"] -= job[[5]]];
	s["Job", id] =.;
	--s["Count"];
];

pump[s_] := If[s["State"] === "Idle" && s["Active"] === 0 && s["Head"] <= s["Tail"],
	Module[{id = s["Head"], job, native},
		AbortProtect[
			++s["Head"];
			s["Active"] = id;
			s["State"] = "Running";

			job = s["Job", id];
			++job[[4]];
			s["Job", id] = job;

			native = Quiet[llSubmitWXF[job[[1]]]];
			If[IntegerQ[native],
				s["NativeID"] = native;
				If[!TrueQ[s["AutoRestart"] && s["Retry"]],
					job[[1]] = None;
					s["Bytes"] -= job[[5]];
					s["Job", id] = job
				],
				s["NativeID"] = 0
			]
		];
		If[!IntegerQ[native], failedWorker[s, "SubmissionFailed", 0, native]]
	]
];

(* All native access is selected/restored as one preemption-protected operation.
   Replacing a subscription on restart also invalidates old queued events. *)
received[id_, generation_, event_, payload_] := callbackScope[
	Module[{s},
		If[Head[workers[id]] =!= Symbol, Return[Null]];
		s = workers[id];
		If[generation =!= s["Generation"] || s["State"] === "Failed", Return[Null]];
		inContext[
			id,
			Switch[event,
				"Raised", deferCallback[s["EventHandler"], First[payload]],
				"Completed", completed[s, payload],
				"Crashed" | "Exited", failedWorker[s, event, payload[[3]], None],
				_, Null
			]
		]
	]
];

completed[s_, {native_, 2, code_, size_}] := Module[
	{id = s["Active"], wid = s["Context"], job, value, n, ack, failure = None},
	If[id === 0 || native =!= s["NativeID"], Return[Null]];

	job = s["Job", id];
	AbortProtect[
		n = Quiet[llOutputLength[native]];
		If[!IntegerQ[n] || code =!= 0 || n =!= size,
			failure = {"ResultUnavailable", code, n},
			(* Only the result slice is materialized; the full capacity is never copied. *)
			value = CheckAbort[
				ImportByteArray[s["Output"][[s["Range"][[2]] ;; s["Range"][[2]] + n - 1]], "WXF"],
				$Failed
			];
			ack = Quiet[llAcknowledge[native]];
			If[ack =!= 0,
				failure = {"AcknowledgeFailed", 0, ack},
				drop[s, id];
				s["Active"] = 0;
				s["NativeID"] = 0;
				s["State"] = "Idle"
			]
		];
	];
	If[failure =!= None, Return[failedWorker[s, Sequence @@ failure]]];

	(* Start the next computation before invoking potentially slow user code. *)
	pump[s];
	If[value === $Failed,
		deferCallback[
			job[[3]],
			problem["ImportFailed", <|"Worker" -> cWorker[wid], "RequestID" -> id|>]
		],
		deferCallback[job[[2]], value]
	]
];

completed[_, _] := Null;

failedWorker[s_, event_, code_, cause_] := Module[
	{
		id = s["Active"],
		job,
		retry = False,
		recovered = False,
		pid, info, global,
		failures = {},
		wid = s["Context"]
	},
	AbortProtect[
		global = s["CrashHandler"];
		If[id > 0, job = s["Job", id]];
		retry = id > 0 && TrueQ[s["AutoRestart"] && s["Retry"]] && job[[4]] <= s["MaxRetries"];
		s["State"] = "Recovering";
		++s["Generation"];
		Quiet[llStop[]];
		s["PID"] = 0;
		s["NativeID"] = 0;

		If[TrueQ[s["AutoRestart"]] && s["Restarts"] < s["MaxRestarts"],
			++s["Restarts"];
			subscribe[s];
			pid = If[Head[s["Task"]] === AsynchronousTaskObject, Quiet[llStart[s["Path"]]], $Failed];
			recovered = IntegerQ[pid] && pid > 0;
			If[recovered, s["PID"] = pid]
		];

		retry = retry && recovered;
		info = problem[
			event,
			<|
				"Worker" -> cWorker[wid],
				"RequestID" -> If[id > 0, id, None],
				"Code" -> code,
				"Cause" -> cause,
				"Attempt" -> If[id > 0, job[[4]], 0],
				"Restarted" -> recovered,
				"Retrying" -> retry
			|>
		];

		s["Active"] = 0;
		If[id > 0,
			If[retry,
				--s["Head"],
				AppendTo[failures, {job[[3]], info}];
				drop[s, id]
			]
		];

		If[recovered,
			s["State"] = "Idle",
			s["State"] = "Failed";
			Do[
				AppendTo[
					failures,
					{
						s["Job", k][[3]],
						problem[
							"WorkerUnavailable",
							<|"Worker" -> cWorker[wid], "RequestID" -> k, "Cause" -> info|>
						]
					}
				];
				drop[s, k],
				{k, s["Head"], s["Tail"]}
			];
			s["Head"] = s["Tail"] + 1
		];
	];

	(* The state is already consistent if a callback enqueues or kills a worker. *)
	deferCallback[global, info];
	Scan[deferCallback[#[[1]], #[[2]]]&, failures];

	(* Give the crash handler its existing opportunity to cancel the retry.
	   Re-select the context after callbacks, only if this generation survives. *)
	deferResume[wid, s["Generation"]];
];
