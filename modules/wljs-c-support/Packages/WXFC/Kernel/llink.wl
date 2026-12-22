(* Prefer a matching prebuilt host; validate every export before publishing bindings.
   Build into a source-keyed user cache on missing/unloadable/incompatible binaries. *)
llinkDirectory = DirectoryName[$InputFileName, 2];

llinkExtension = Switch[$OperatingSystem,
	"MacOSX", ".dylib",
	"Windows", ".dll",
	_, ".so"
];

llinkWorkerName = "llink_worker" <> If[$OperatingSystem === "Windows", ".exe", ""];

llinkSignatures = {
	{"llPageSize", {}, Integer},
	{"llNewContext", {}, Integer},
	{"llSelectContext", {Integer}, Integer},
	{"llFreeContext", {Integer}, Integer},
	{"llNewBuffer", {Integer}, "ByteArray"},
	{"llBind", {{"ByteArray", "Shared"}, {"ByteArray", "Shared"}, Integer}, {Integer, 1}},
	{"llStart", {"UTF8String"}, Integer},
	{"llStartWithOutput", {"UTF8String", "UTF8String"}, Integer},
	{"llSubmit", {Integer, Integer, Integer}, Integer},
	{"llWait", {Integer}, Integer},
	{"llDetail", {}, Integer},
	{"llStop", {}, Integer},
	{"llRelease", {}, Integer},
	{"llLoadInput", {{"ByteArray", "Constant"}}, Integer},
	{"llInvoke", {Integer}, Integer},
	{"llRequestID", {}, Integer},
	{"llOutputLength", {Integer}, Integer},
	{"llAcknowledge", {Integer}, Integer},
	{"llSubscribe", {}, Integer},
	{"llWorkerPID", {}, Integer},
	{"llSubmitWXF", {{"ByteArray", "Constant"}}, Integer},
	{"llZeroCopy", {}, Integer}
};

llTryLibrary[path_String] := Module[{abi, functions},
	If[!FileExistsQ[path], Return[$Failed]];

	abi = Quiet[Check[LibraryFunctionLoad[path, "llABI", {}, Integer], $Failed]];
	If[Head[abi] =!= LibraryFunction, Return[$Failed]];
	If[Quiet[Check[abi[], $Failed]] =!= 1,
		LibraryFunctionUnload[abi];
		Return[$Failed]
	];
	LibraryFunctionUnload[abi];

	functions = Quiet[
		Check[(LibraryFunctionLoad[path, #[[1]], #[[2]], #[[3]]]& /@ llinkSignatures), $Failed]
	];
	If[!ListQ[functions] || !AllTrue[functions, Head[#] === LibraryFunction&], Return[$Failed]];
	functions
];

llInitialize[] := Module[
	{
		prebuilt, cache, sourceFiles, fingerprint, functions, built, destination,
		native = FileNameJoin[{llinkDirectory, "Native"}],
		buildScript = FileNameJoin[{llinkDirectory, "Kernel", "build_llink.wl"}]
	},
	functions = $Failed;
	Do[
		prebuilt = FileNameJoin[{llinkDirectory, "LibraryResources", platform, "llink" <> llinkExtension}];
		If[FileExistsQ[FileNameJoin[{DirectoryName[prebuilt], llinkWorkerName}]],
			functions = llTryLibrary[prebuilt];
			If[functions =!= $Failed, llinkLibrary = prebuilt; Break[]]
		],
		{platform, If[$OperatingSystem === "MacOSX", {$SystemID <> "-v8", $SystemID <> "-v7"}, {$SystemID}]}
	];

	If[functions === $Failed,
		sourceFiles = Sort[Join[FileNames["*.c", native], FileNames["*.h", native], {buildScript}]];
		If[!And @@ (FileExistsQ /@ sourceFiles) || Length[sourceFiles] < 2,
			Return[Failure["SourcesNotFound", <|"Directory" -> llinkDirectory|>]]
		];

		fingerprint = IntegerString[
			Hash[{FileHash /@ sourceFiles, $VersionNumber, $SystemID}, "SHA256"],
			16
		];
		cache = FileNameJoin[
			{
				$UserBaseDirectory,
				"ApplicationData",
				"CWorker",
				"LibraryResources",
				$SystemID,
				fingerprint
			}
		];
		llinkLibrary = FileNameJoin[{cache, "llink" <> llinkExtension}];
		functions = If[FileExistsQ[FileNameJoin[{cache, llinkWorkerName}]],
			llTryLibrary[llinkLibrary],
			$Failed
		];

		If[functions === $Failed,
			(* Build in isolation: simultaneous kernels must never truncate each
			   other's DLLs. Publish a complete cache directory with one rename. *)
			destination = cache <> "-" <> CreateUUID["build-"];
			Get[buildScript];
			built = llBuild[llinkDirectory, destination];
			If[FailureQ[built], Return[built]];
			If[!DirectoryQ[cache],
				Quiet[RenameDirectory[destination, cache]];
				If[DirectoryQ[cache] && !DirectoryQ[destination], destination = cache]
			];
			llinkLibrary = FileNameJoin[{destination, "llink" <> llinkExtension}];
			functions = llTryLibrary[llinkLibrary];
			If[functions === $Failed, Return[Failure["LibraryLoadFailed", <|"Path" -> llinkLibrary|>]]]
		]
	];

	llinkWorker = FileNameJoin[{DirectoryName[llinkLibrary], llinkWorkerName}];
	MapThread[
		(ToExpression[#1[[1]], InputForm, Function[symbol, symbol = #2, HoldAll]])&,
		{llinkSignatures, functions}
	];
	True
];

llinkLoadResult = llInitialize[];

If[llinkLoadResult =!= True, Return[llinkLoadResult]];

llOnEvent[handler_] := Internal`CreateAsynchronousTask[llSubscribe, {}, handler];

llPoll[] := llWait[0];

(* Imports only a complete result for this request, then releases the slot.
   Import failure/abort leaves the slot reserved for inspection or discard. *)
llReadResult[output_ByteArray, first_Integer, id_Integer] := Module[{length, value},
	length = llOutputLength[id];
	If[!IntegerQ[length], Return[length]];
	value = ImportByteArray[output[[first ;; first + length - 1]], "WXF"];
	If[value === $Failed, Return[$Failed]];
	llAcknowledge[id];
	value
];
