SetAttributes[inContext, HoldRest];

inContext[id_, expression_] := PreemptProtect[
	Module[{previous = llSelectContext[id]},
		If[!IntegerQ[previous],
			Return[previous]
		];
		WithCleanup[
			expression,
			If[!IntegerQ[Quiet[llSelectContext[previous]]],
				llSelectContext[0]
			]
		]
	]
];

(* ValueQ[f[x]] can be True merely because f has other downvalues. *)
known[pyWorker[id_Integer]] := Head[workers[id]] === Symbol;

known[_] := False;

validLimit[x_] := x === Infinity || (IntegerQ[x] && x >= 0);

problem[tag_, fields_ : <||>] := Failure[tag, fields];

invalid[] := problem["InvalidWorker"];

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
	If[outcome =!= callbackOK,
		Message[pyRun::callback]
	];
	Null
];

(* Protect native context selection and queue mutations, then restore the
   context before running user code. Frontend callbacks such as Print may need
   preemptive evaluation; running them inside PreemptProtect can deadlock.
   This is a per-call list, not a scheduled task or a polling queue. *)
SetAttributes[callbackScope, HoldAll];

callbackScope[expression_] := If[TrueQ[callbackScopeActive],
	PreemptProtect[expression],
	Block[
		{callbackActions = {}, callbackScopeActive = True},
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

subscribe[s_] := With[{id = s["Context"], generation = ++s["Generation"]},
	s["Task"] = llOnEvent[
		Function[{task, event, data},
			received[id, generation, event, data]
		]
	]
];

(* Queue entries are independent downvalues, so enqueue/dequeue do not copy the
   remaining queue. Only serialized bytes and callbacks are retained. *)
enqueue[w_, expression_, onResult_, onFailure_] := callbackScope[
	Module[{s, bytes, n, id},
		If[!known[w],
			Return[invalid[]]
		];
		s = workers[w[[1]]];
		If[s["State"] === "Failed",
			Return[problem["WorkerFailed"]]
		];
		If[s["Count"] >= s["MaxCount"],
			Return[problem["QueueFull"]]
		];
		bytes = BinarySerialize[expression, PerformanceGoal -> "Speed"];
		If[Head[bytes] =!= ByteArray,
			Return[problem["SerializationFailed"]]
		];
		n = Length[bytes];
		If[n > s["Capacity"],
			Return[problem["InputTooLarge", <|"Bytes" -> n, "Capacity" -> s["Capacity"]|>]]
		];
		If[s["Bytes"] + n > s["MaxBytes"],
			Return[problem["QueueBytesExceeded"]]
		];
		WithCleanup[
			AbortProtect[
				id = ++s["Tail"];
				s["Job", id] = {bytes, onResult, onFailure, 0, n};
				++s["Count"];
				s["Bytes"] += n;
			],
			If[s["State"] === "Idle",
				inContext[s["Context"], pump[s]]
			]
		];
		id
	]
];

drop[s_, id_] := Module[{job = s["Job", id]},
	If[Head[job[[1]]] === ByteArray,
		s["Bytes"] -= job[[5]]
	];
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
		If[!IntegerQ[native],
			failedWorker[s, "SubmissionFailed", 0, native]
		]
	]
];

(* All native access is selected/restored as one preemption-protected operation.
   Replacing a subscription on restart also invalidates old queued events. *)
received[id_, generation_, event_, payload_] := callbackScope[
	Module[{s},
		If[Head[workers[id]] =!= Symbol,
			Return[Null]
		];
		s = workers[id];
		If[generation =!= s["Generation"] || s["State"] === "Failed",
			Return[Null]
		];
		inContext[
			id,
			Switch[event,
				"Raised",
					workerEvent[s["EventHandler"], payload],
				"TransportError",
					failedWorker[s, event, 0, None],
				"Completed",
					completed[s, payload],
				"Crashed" | "Exited",
					failedWorker[s, event, payload[[3]], None],
				_,
					Null
			]
		]
	]
];

workerEvent[None, _] := Null;
workerEvent[handler_, {bytes_}] := With[{args = BinaryDeserialize[ByteArray[bytes]]},
	If[MatchQ[args, {_String, _} | {_String, _String, _}],
		deferCallback[Apply[handler, #] &, args]
	]
];

completed[s_, {native_, 2, code_, size_}] :=
	Module[{id = s["Active"], wid = s["Context"], job, value, n, ack, failure = None},
		If[id === 0 || native =!= s["NativeID"],
			Return[Null]
		];
		job = s["Job", id];
		AbortProtect[
			n = Quiet[llOutputLength[native]];
			If[!IntegerQ[n] || code =!= 0 || n =!= size,
				failure = {"ResultUnavailable", code, n},
				(* Only the result slice is materialized; the full capacity is never copied. *)
				value = CheckAbort[
					BinaryDeserialize[
						s["Output"][[s["Range"][[2]] ;; s["Range"][[2]] + n - 1]]
					],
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
		If[failure =!= None,
			Return[failedWorker[s, Sequence @@ failure]]
		];
		(* Start the next computation before invoking potentially slow user code. *)
		pump[s];
		Switch[value,
			{"ok", _},
				deferCallback[job[[2]], value[[2]]],
			{"interrupted", Null},
				deferCallback[
					job[[3]],
					problem["Interrupted", <|"Worker" -> pyWorker[wid], "RequestID" -> id|>]
				],
			{"error", _String} | {"error", _String, _List},
				deferCallback[
					job[[3]],
					problem["PythonError", <|
						"Worker" -> pyWorker[wid],
						"RequestID" -> id,
						"MessageTemplate" -> value[[2]],
						"Traceback" -> value[[2]],
						If[Length[value] === 3, "DisplayOutput" -> value[[3]], Nothing]
					|>]
				],
			_,
				deferCallback[
					job[[3]],
					problem["ImportFailed", <|"Worker" -> pyWorker[wid], "RequestID" -> id|>]
				]
		]
	];

completed[_, _] := Null;

failedWorker[s_, event_, code_, cause_] :=
	Module[{
		id = s["Active"], job, retry = False, recovered = False,
		pid, info, global, failures = {}, wid = s["Context"]
	},
		AbortProtect[
			global = s["CrashHandler"];
			If[id > 0,
				job = s["Job", id]
			];
			retry = id > 0 && TrueQ[s["AutoRestart"] && s["Retry"]] && job[[4]] <= s["MaxRetries"];
			s["State"] = "Recovering";
			++s["Generation"];
			Quiet[llStop[]];
			s["PID"] = 0;
			s["NativeID"] = 0;
			If[TrueQ[s["AutoRestart"]] && s["Restarts"] < s["MaxRestarts"],
				++s["Restarts"];
				subscribe[s];
				pid = If[Head[s["Task"]] === AsynchronousTaskObject,
					Quiet[llStart[s["Path"], entryPoint]],
					$Failed
				];
				recovered = IntegerQ[pid] && pid > 0;
				If[recovered,
					s["PID"] = pid
				]
			];
			retry = retry && recovered;
			info = problem[
				event,
				<|
					"Worker" -> pyWorker[wid],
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
					AppendTo[failures, {
						s["Job", k][[3]],
						problem["WorkerUnavailable", <|
							"Worker" -> pyWorker[wid],
							"RequestID" -> k,
							"Cause" -> info
						|>]
					}];
					drop[s, k],
					{k, s["Head"], s["Tail"]}
				];
				s["Head"] = s["Tail"] + 1
			];
		];
		(* The state is already consistent if a callback enqueues or kills a worker. *)
		If[event === "Crashed" || (event === "Exited" && code =!= 0),
			deferCallback[global, info]
		];
		Scan[deferCallback[#[[1]], #[[2]]]&, failures];
		(* Give the crash handler its existing opportunity to cancel the retry.
		   Re-select the context after callbacks, only if this generation survives. *)
		deferResume[wid, s["Generation"]];
	];
