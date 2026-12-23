usablePythonQ[path_] := FileExistsQ[path] && !DirectoryQ[path] && With[{
	probe = Quiet[RunProcess[{path, "-E", "-c",
		"import ctypes, sys; print(sys.implementation.name == 'cpython' and sys.version_info >= (3, 9) and ctypes.sizeof(ctypes.c_void_p) == 8)"
	}]]
},
	AssociationQ[probe] && probe["ExitCode"] === 0 && StringTrim[probe["StandardOutput"]] === "True"
];

pythonFromLauncher[] := Module[{probe, path},
	probe = Quiet[RunProcess[{"py.exe", "-3", "-E", "-c", "import sys; print(sys.executable)"}]];
	If[!AssociationQ[probe] || probe["ExitCode"] =!= 0 || !StringQ[probe["StandardOutput"]],
		Return[Missing["Python"]]
	];
	path = StringTrim[probe["StandardOutput"]];
	If[usablePythonQ[path], path, Missing["Python"]]
];

findPython[] := Module[{windows = $OperatingSystem === "Windows", dirs, names, path},
	dirs = StringSplit[
		Replace[Environment["PATH"], Except[_String] -> ""],
		If[windows, ";", ":"]
	];
	If[$OperatingSystem === "MacOSX",
		dirs = Join[dirs, {"/opt/homebrew/bin", "/usr/local/bin"}]
	];
	names = If[windows,
		{"python.exe", "python3.exe"},
		{"python3", "python"}
	];
	path = SelectFirst[
		DeleteDuplicates[Flatten[Table[FileNameJoin[{d, name}], {d, dirs}, {name, names}]]],
		usablePythonQ,
		Missing["Python"]
	];
	If[MissingQ[path] && windows, pythonFromLauncher[], path]
];

pyLaunch[opts : OptionsPattern[]] := pyLaunch[Automatic, None, opts];

pyLaunch[handler : Except[Automatic | _String | _Rule | _RuleDelayed], opts : OptionsPattern[]] :=
	pyLaunch[Automatic, handler, opts];

pyLaunch[Automatic, onCrash : Except[_Rule | _RuleDelayed] : None, opts : OptionsPattern[]] :=
	With[{path = findPython[]},
		If[StringQ[path],
			pyLaunch[path, onCrash, opts],
			$Failed
		]
	];

pyLaunch[path_String, onCrash : Except[_Rule | _RuleDelayed] : None, OptionsPattern[]] :=
	Module[
		{
			capacity = OptionValue["BufferSize"],
			count = OptionValue["MaxQueueLength"],
			bytes = OptionValue["MaxQueueBytes"],
			auto = OptionValue["AutoRestart"],
			retry = OptionValue["RetryFailedCommand"],
			retries = OptionValue["MaxRetries"],
			restarts = OptionValue["MaxRestarts"],
			python, id, s, result, page, initialized = False
		},
		If[!FileExistsQ[path] || DirectoryQ[path],
			Return[$Failed]
		];
		If[llinkLoadResult =!= True,
			Return[problem["LibraryUnavailable", <|"Cause" -> llinkLoadResult|>]]
		];
		If[
			!IntegerQ[capacity] || capacity < 128 ||
			!validLimit[count] || count === 0 || !validLimit[bytes] ||
			!MemberQ[{True, False}, auto] || !MemberQ[{True, False}, retry] ||
			!IntegerQ[retries] || retries < 0 || !validLimit[restarts],
			Return[problem["InvalidOptions"]]
		];

		python = preparePython[
			ExpandFileName[path],
			OptionValue["Packages"],
			OptionValue["AutoInstall"]
		];
		If[!StringQ[python],
			Return[python]
		];

		callbackScope[
			id = llNewContext[];
			If[!IntegerQ[id],
				Return[problem["AllocationFailed", <|"Cause" -> id|>]]
			];
			s = Unique["CoffeeLiqueur`PyWorker`Private`worker$"];
			WithCleanup[
				result = CheckAbort[
					inContext[
						id,
						AbortProtect[
							s["Context"] = id;
							s["Path"] = python;
							s["EventHandler"] = OptionValue["OnEvent"];
							s["CrashHandler"] = If[onCrash === None, OptionValue["OnCrash"], onCrash];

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
							s["Input"] = llNewBuffer[capacity + 8 + 2 page];
							s["Output"] = llNewBuffer[capacity + 8 + 2 page];
							If[Head[s["Input"]] =!= ByteArray || Head[s["Output"]] =!= ByteArray,
								problem["AllocationFailed"],
								s["Range"] = Quiet[llBind[s["Input"], s["Output"], capacity + 8]];
								If[!MatchQ[s["Range"], {_Integer, _Integer, _Integer}],
									problem["BindingFailed"],
									subscribe[s];
									If[Head[s["Task"]] =!= AsynchronousTaskObject,
										problem["SubscriptionFailed"],
										s["PID"] = Quiet[llStart[s["Path"], entryPoint]];
										If[!IntegerQ[s["PID"]],
											problem["LaunchFailed", <|"Cause" -> s["PID"]|>],
											s["State"] = "Idle";
											workers[id] = s;
											initialized = True;
											pyWorker[id]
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

pyExec[w_, source_String, ok_, error : Except[_Rule | _RuleDelayed] : None, OptionsPattern[]] :=
	Module[{
		dir = OptionValue["WorkingDirectory"],
		onNewSymbols = OptionValue["OnNewSymbols"],
		operation, onResult, request, separate = OptionValue["SeparateOutput"]
	},
		If[!MatchQ[dir, Automatic | _String],
			Return[problem["InvalidWorkingDirectory"]]
		];
		If[!MemberQ[{False, True, "Display"}, separate], Return[problem["InvalidOptions"]]];
		If[onNewSymbols === None,
			operation = "exec";
			onResult = ok,
			operation = "execWithNewSymbols";
			onResult = execResultWithSymbols[ok, onNewSymbols]
		];
		request = {operation, source, If[dir === Automatic, Null, ExpandFileName[dir]]};
		If[separate =!= False, AppendTo[request, separate]];
		enqueue[w, request, onResult, error]
	];

execResultWithSymbols[onResult_, onNewSymbols_][{value_, names_List}] := (
	safeCallback[onResult, value];
	safeCallback[onNewSymbols, names]
);

pyExec[w_, source_String, ok_, error_, dir_String, opts : OptionsPattern[]] :=
	pyExec[w, source, ok, error, "WorkingDirectory" -> dir, opts];

pyRun[w_pyWorker, expression_, ok_, error_:None] := enqueue[w, {"run", expression}, ok, error];

(* Do not guess which session owns a symbol when several are live. *)
pyRun[expr : Except[_pyWorker | _Failure], ok_, error_:None] := callbackScope[
	Module[{ids},
		ids = Cases[DownValues[workers], HoldPattern[workers[id_Integer]] :> id, Infinity];
		ids = Select[ids, workers[#]["State"] =!= "Failed"&];
		If[Length[ids] =!= 1,
			Return[problem["WorkerRequired", <|"Workers" -> (pyWorker /@ ids)|>]]
		];
		enqueue[pyWorker[First[ids]], {"run", expr}, ok, error]
	]
];

pyRun[_Failure, ___] := invalid[];

pyInterrupt[w_, request : (_Integer | Automatic) : Automatic] := callbackScope[
	Module[{s, sent},
		If[!known[w],
			Return[invalid[]]
		];
		s = workers[w[[1]]];
		If[
			s["State"] =!= "Running" || s["Active"] === 0 ||
			(request =!= Automatic && request =!= s["Active"]),
			Return[False]
		];
		sent = inContext[s["Context"], Quiet[llInterrupt[s["NativeID"]]]];
		Switch[sent,
			1,
				True,
			0,
				False,
			_,
				problem["InterruptFailed", <|"Cause" -> sent|>]
		]
	]
];

pyKill[w_] := callbackScope[
	Module[{s, id, callbacks},
		If[!known[w],
			Return[Null]
		];
		id = w[[1]];
		s = workers[id];
		AbortProtect[
			callbacks = Join[
				If[s["Active"] > 0,
					{{s["Active"], s["Job", s["Active"]][[3]]}},
					{}
				],
				Table[{k, s["Job", k][[3]]}, {k, s["Head"], s["Tail"]}]
			];
			workers[id] =.;
			llFreeContext[id];
			Remove[Evaluate[s]];
		];
		Scan[
			deferCallback[
				#[[2]],
				problem["Cancelled", <|"Worker" -> w, "RequestID" -> #[[1]]|>]
			] &,
			callbacks
		];
		Null
	]
];

pyWorkerInformation[w_] := callbackScope[
	Module[{s},
		If[!known[w],
			Return[invalid[]]
		];
		s = workers[w[[1]]];
		<|
			"Python" -> s["Path"],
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
