SetAttributes[inContext, HoldRest];

inContext[id_, expression_] := PreemptProtect[
	Module[{previous = llSelectContext[id]},
		If[!IntegerQ[previous], Return[previous]];
		WithCleanup[
			expression,
			If[!IntegerQ[Quiet[llSelectContext[previous]]], llSelectContext[0]]
		]
	]
];

(* ValueQ[f[x]] can be True merely because f has other downvalues. *)
known[cWorker[id_Integer]] := Head[workers[id]] === Symbol;

known[_] := False;

validLimit[x_] := x === Infinity || (IntegerQ[x] && x >= 0);

problem[tag_, fields_:<||>] := Failure[tag, fields];

invalid[] := problem["InvalidWorker"];

subscribe[s_] := With[{id = s["Context"], generation = ++s["Generation"]},
	s["Task"] = llOnEvent[Function[{task, event, data}, received[id, generation, event, data]]]
];

startWorker[path_, None] := Quiet[llStart[path]];

startWorker[path_, handler_] := With[{file = CreateFile[]},
	If[!StringQ[file], Return[$Failed]];
	WithCleanup[
		With[{pid = Quiet[llStartWithOutput[path, file]]},
			If[FileByteCount[file] > 0,
				deferCallback[handler, Quiet[ByteArrayToString[ReadByteArray[file], "UTF-8"]]]
			];
			pid
		],
		DeleteFile[file]
	]
];

cLaunch[] := cLaunch[Automatic];

cLaunch[Automatic, onCrash : Except[_Rule | _RuleDelayed] : None, opts : OptionsPattern[]] := If[
	llinkLoadResult === True,
	cLaunch[llinkWorker, onCrash, opts],
	problem["LibraryUnavailable", <|"Cause" -> llinkLoadResult|>]
];

cLaunch[path_String, onCrash : Except[_Rule | _RuleDelayed] : None, OptionsPattern[]] := callbackScope[
	Module[
		{
			capacity = OptionValue["BufferSize"],
			count = OptionValue["MaxQueueLength"],
			bytes = OptionValue["MaxQueueBytes"],
			auto = OptionValue["AutoRestart"],
			retry = OptionValue["RetryFailedCommand"],
			retries = OptionValue["MaxRetries"],
			restarts = OptionValue["MaxRestarts"],
			id, s, result, page,
			initialized = False
		},
		If[llinkLoadResult =!= True,
			Return[problem["LibraryUnavailable", <|"Cause" -> llinkLoadResult|>]]
		];
		If[
			!IntegerQ[capacity] || capacity <= 0 || !validLimit[count] || count === 0 ||
				!validLimit[bytes] || !MemberQ[{True, False}, auto] || !MemberQ[{True, False}, retry] ||
				!IntegerQ[retries] || retries < 0 || !validLimit[restarts],
			Return[problem["InvalidOptions"]]
		];
		If[!FileExistsQ[path] || DirectoryQ[path],
			Return[problem["ExecutableNotFound", <|"Path" -> path|>]]
		];

		id = llNewContext[];
		If[!IntegerQ[id], Return[problem["AllocationFailed", <|"Cause" -> id|>]]];
		s = Unique["CoffeeLiqueur`CWorker`Private`worker$"];

		WithCleanup[
			result = CheckAbort[
				inContext[
					id,
					AbortProtect[
						s["Context"] = id;
						s["Path"] = ExpandFileName[path];
						s["CrashHandler"] = onCrash;
						s["EventHandler"] = OptionValue["OnEvent"];
						s["Capacity"] = capacity;
						s["MaxCount"] = count;
						s["MaxBytes"] = bytes;

						s["AutoRestart"] = auto;
						s["Retry"] = retry;
						s["MaxRetries"] = retries;
						s["MaxRestarts"] = restarts;
						s["Restarts"] = 0;
						s["Generation"] = 0;

						s["Head"] = 1;
						s["Tail"] = 0;
						s["Active"] = 0;
						s["NativeID"] = 0;
						s["Count"] = 0;
						s["Bytes"] = 0;
						s["State"] = "Starting";

						page = llPageSize[];
						s["Input"] = llNewBuffer[capacity + 2 page];
						s["Output"] = llNewBuffer[capacity + 2 page];

						If[Head[s["Input"]] =!= ByteArray || Head[s["Output"]] =!= ByteArray,
							problem["AllocationFailed"],
							s["Range"] = Quiet[llBind[s["Input"], s["Output"], capacity]];
							If[!MatchQ[s["Range"], {_Integer, _Integer, _Integer}],
								problem["BindingFailed"],
								subscribe[s];
								If[Head[s["Task"]] =!= AsynchronousTaskObject,
									problem["SubscriptionFailed"],
									s["PID"] = startWorker[s["Path"], OptionValue["OnStandardOutput"]];
									If[!IntegerQ[s["PID"]],
										problem["LaunchFailed", <|"Cause" -> s["PID"]|>],
										s["State"] = "Idle";
										workers[id] = s;
										initialized = True;
										cWorker[id]
									]
								]
							]
						]
					]
				],
				initialized = False;
				workers[id] =.;
				Abort[]
			];
			result,
			If[!initialized,
				llFreeContext[id];
				Remove[Evaluate[s]]
			]
		]
	]
];

cKill[w_] := callbackScope[
	Module[{s, id, callbacks},
		If[!known[w], Return[Null]];
		id = w[[1]];
		s = workers[id];
		AbortProtect[
			callbacks = Join[
				If[s["Active"] > 0, {{s["Active"], s["Job", s["Active"]][[3]]}}, {}],
				Table[{k, s["Job", k][[3]]}, {k, s["Head"], s["Tail"]}]
			];
			workers[id] =.;
			llFreeContext[id];
			Remove[Evaluate[s]];
		];

		Scan[
			deferCallback[#[[2]], problem["Cancelled", <|"Worker" -> w, "RequestID" -> #[[1]]|>]]&,
			callbacks
		];
		Null
	]
];

cWorkerInformation[w_] := callbackScope[
	Module[{s},
		If[!known[w], Return[invalid[]]];
		s = workers[w[[1]]];

		<|
			"State" -> s["State"],
			"PID" -> s["PID"],
			"ActiveRequest" -> s["Active"],
			"PendingRequests" -> s["Count"],
			"QueuedRequests" -> Max[0, s["Tail"] - s["Head"] + 1],
			"RetainedRequestBytes" -> s["Bytes"],
			"BufferSize" -> s["Capacity"],
			"Restarts" -> s["Restarts"],
			"ZeroCopy" -> TrueQ[llZeroCopy[] === 1]
		|>
	]
];
