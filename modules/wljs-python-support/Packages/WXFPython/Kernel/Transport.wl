llinkExtension = Switch[$OperatingSystem,
	"MacOSX",
		".dylib",
	"Windows",
		".dll",
	_,
		".so"
];

llinkSignatures = {
	{"llPageSize", {}, Integer},
	{"llNewContext", {}, Integer},
	{"llSelectContext", {Integer}, Integer},
	{"llFreeContext", {Integer}, Integer},
	{"llNewBuffer", {Integer}, "ByteArray"},
	{"llBind", {{"ByteArray", "Shared"}, {"ByteArray", "Shared"}, Integer}, {Integer, 1}},
	{"llStart", {"UTF8String", "UTF8String"}, Integer},
	{"llStop", {}, Integer},
	{"llInterrupt", {Integer}, Integer},
	{"llOutputLength", {Integer}, Integer},
	{"llAcknowledge", {Integer}, Integer},
	{"llSubscribe", {}, Integer},
	{"llSubmitWXF", {{"ByteArray", "Constant"}}, Integer},
	{"llZeroCopy", {}, Integer}
};

llTryLibrary[path_String] := Module[{abi, functions},
	If[!FileExistsQ[path],
		Return[$Failed]
	];
	abi = Quiet[Check[LibraryFunctionLoad[path, "llABI", {}, Integer], $Failed]];
	If[Head[abi] =!= LibraryFunction,
		Return[$Failed]
	];
	If[Quiet[Check[abi[], $Failed]] =!= 3,
		LibraryFunctionUnload[abi];
		Return[$Failed]
	];
	LibraryFunctionUnload[abi];
	functions = Quiet[
		Check[
			(LibraryFunctionLoad[path, #[[1]], #[[2]], #[[3]]] & /@ llinkSignatures),
			$Failed
		]
	];
	If[!ListQ[functions] || !AllTrue[functions, Head[#] === LibraryFunction&],
		Return[$Failed]
	];
	functions
];

llInitialize[] := Module[{library, functions},
	library = FileNameJoin[{rootDirectory, "LibraryResources", $SystemID, "pyllink" <> llinkExtension}];
	functions = llTryLibrary[library];
	If[functions === $Failed,
		Return[Failure["LibraryLoadFailed", <|"Path" -> library|>]]
	];
	MapThread[
		(ToExpression[#1[[1]], InputForm, Function[symbol, symbol = #2, HoldAll]]) &,
		{llinkSignatures, functions}
	];
	True
];

llinkLoadResult = llInitialize[];

llOnEvent[handler_] := Internal`CreateAsynchronousTask[llSubscribe, {}, handler];
