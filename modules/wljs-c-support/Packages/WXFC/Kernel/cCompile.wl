(* Loaded in CoffeeLiqueur`CWorker`Private`. No shell interpolation and no Wolfram headers
   needed: the custom executable links only the portable WXF evaluator. *)
Options[cCompile] = {
	"Compiler" -> Automatic,
	"CompileOptions" -> {},
	"LinkerOptions" -> {},
	"IncludeRuntime" -> True,
	"IncludeDirectories" -> {},
	"ReportFunction" -> Automatic,
	"OnNewSymbols" -> None
};

compileFailure[tag_, description_, fields_:<||>, report_:Automatic] := (
	If[report === Automatic, workerMessage[cCompile::error, description], report[description]];
	Failure[tag, Join[<|"MessageTemplate" -> description|>, fields]]
);

(* The preprocessor expands macros and selects active branches. Mask literals and
   collapse balanced bodies so local declarations and prototypes cannot register heads. *)
automaticBindingSource[source_String] := Module[{declarations, hooks, names, entries},
	declarations = StringReplace[source, RegularExpression[
		"\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'|/\\*[\\s\\S]*?\\*/|//[^\\r\\n]*"
	] -> " "];
	declarations = StringReplace[declarations, RegularExpression["(\\{(?:[^{}]++|(?1))*\\})"] -> "{}"];
	hooks = StringJoin[Map[
		Function[name,
			If[StringContainsQ[declarations, RegularExpression[
				"\\bvoid\\s+" <> name <> "\\s*\\(\\s*(?:void\\s*)?\\)\\s*\\{"
			]], "#define LLINK_WORKER_" <> ToUpperCase[name] <> " " <> name <> "\n", ""]
		],
		{"setup", "loop"}
	]];
	(* A C11 definition with an empty parameter list has no prototype. Exclude it
	   before _Generic checks the types of the remaining function pointers. *)
	declarations = StringReplace[declarations, {
		RegularExpression["\\(\\s*\\)"] -> "()",
		RegularExpression["(\\((?:[^()]++|(?1))*\\))"] -> "(...)"
	}];
	declarations = StringReplace[declarations, RegularExpression["\\b(?:__attribute__|__declspec)\\s*\\(\\.\\.\\.\\)"] -> " "];
	If[StringContainsQ[declarations, RegularExpression["\\bbindings\\s*\\[[^;{}\\]]*\\]\\s*=\\s*\\{"]],
		Return[hooks]
	];
	names = StringCases[declarations, RegularExpression[
		"\\bstatic\\s+(?:inline\\s+)?WxfValue\\s+(?:inline\\s+)?([A-Za-z_][A-Za-z_0-9]*)\\s*\\(\\.\\.\\.\\)\\s*\\{"
	] -> "$1"];
	entries = Map[Function[name,
		"{\"Global`" <> StringReplace[name, "_" -> "$"] <> "\", _Generic(&" <> name <>
			", WxfFunction: " <> name <> ", default: NULL)},\n"
	], names];
	hooks <> "#define LLINK_AUTOMATIC_BINDINGS 1\n" <>
		If[MemberQ[names, "MyDelay"],
			"_Static_assert(!_Generic(&MyDelay, WxfFunction: 1, default: 0), \"Global`MyDelay is reserved\");\n",
			""
		] <>
		"static const WxfBinding bindings[] = {\n" <> StringJoin[entries] <> "{NULL, NULL}\n};\n"
];

(* Keep the Windows runtime search path with the published executable. The native
   launcher reads this PE overlay before CreateProcessW, including on restart. *)
writeWorkerRunPath[exe_, path_String] := Module[{bytes = ToCharacterCode[path, "UTF-8"], stream},
	stream = OpenAppend[exe, BinaryFormat -> True];
	If[Head[stream] =!= OutputStream, Return[$Failed]];
	WithCleanup[
		BinaryWrite[stream, bytes, "Byte"];
		BinaryWrite[stream, Reverse[IntegerDigits[Length[bytes], 256, 4]], "Byte"];
		BinaryWrite[stream, ToCharacterCode["WXFCPATH"], "Byte"],
		Close[stream]
	]
];

workerProbeEnvironment[dllPath_String] := Append[
	Select[GetEnvironment[], ToUpperCase[First[#]] =!= "PATH" &],
	"PATH" -> StringRiffle[Select[{dllPath, Environment["PATH"]}, StringQ[#] && # =!= "" &], ";"]
];

bindingProbeDiagnostic[result_] := Module[{code, message},
	If[!AssociationQ[result], Return["Could not start the worker binding probe."]];
	code = result["ExitCode"];
	message = "Worker binding probe exited with code " <> ToString[code] <> ".";
	If[IntegerQ[code] && Mod[code, 2^32] == 16^^C0000135,
		message = message <> " Windows could not load a required DLL (0xC0000135)."
	];
	StringRiffle[DeleteCases[{message, StringTrim[result["StandardError"]]}, ""], "\n"]
];

(* Prefer an exact file, then the platform's usual link-time filenames. *)
pragmaLibraryFile[path_String, os_String] := Module[{stems, suffixes, candidates},
	If[FileExtension[path] =!= "" || FileType[path] === File, Return[path]];
	stems = If[StringStartsQ[FileNameTake[path], "lib"], {path},
		{path, FileNameJoin[{DirectoryName[path], "lib" <> FileNameTake[path]}]}];
	suffixes = Switch[os,
		"Windows", {".lib", ".dll.a", ".a", ".dll"},
		"MacOSX", {".dylib", ".a"},
		_, {".so", ".a"}
	];
	candidates = Flatten[Table[stem <> suffix, {suffix, suffixes}, {stem, stems}]];
	SelectFirst[candidates, FileType[#] === File &, Missing["LibraryNotFound", Prepend[candidates, path]]]
];

(* Read only directives retained by the C preprocessor. Keep each resolved file
   as one compiler argument, including when directory names contain spaces. *)
pragmaLinkFiles[source_String, base_String] := Module[{arguments, paths},
	arguments = StringCases[source, RegularExpression[
		"(?m)^[ \\t]*#[ \\t]*pragma[ \\t]+link\\b([^\\r\\n]*)"
	] -> "$1"];
	arguments = StringTrim /@ arguments;
	If[!AllTrue[arguments, StringMatchQ[#, RegularExpression["\"[^\"\\r\\n]+\""]] &], Return[$Failed]];
	paths = StringReplace[StringTake[#, {2, -2}], {
		"{SystemID}" -> $SystemID, "\\" -> "/"
	}] & /@ arguments;
	paths = Map[Function[path, ExpandFileName[If[
		StringStartsQ[path, "/"] || ($OperatingSystem === "Windows" && StringStartsQ[path, LetterCharacter ~~ ":/"]),
		path, FileNameJoin[{base, path}]
	]]], paths];
	pragmaLibraryFile[#, $OperatingSystem] & /@ paths
];

cCompile[source : (_String | File[_String]), outputName_String, OptionsPattern[]] := Module[
	{
		compiler = OptionValue["Compiler"],
		flags = OptionValue["CompileOptions"],
		links = OptionValue["LinkerOptions"],
		runtime = OptionValue["IncludeRuntime"],
		includes = OptionValue["IncludeDirectories"],
		report = OptionValue["ReportFunction"],
		onNewSymbols = OptionValue["OnNewSymbols"],
		fail,
		text,
		original = None,
		includeDirectory, output, name, parent, temporary, custom, unit, executable,
		result, published, compilerArgs, header, fragmentInclude, marker, parts, preprocessed,
		fragment, pragmaFiles, missingLibrary, runPathOptions, libraryDirs, dllPath, probeEnvironment = Inherited, wrapper, runCompiler, symbolFile, symbols = {},
		extension
	},
	fail[tag_, description_, fields_:<||>] := compileFailure[tag, description, fields, report];

	If[
		!MemberQ[
			{"MacOSX-ARM64", "MacOSX-x86-64", "Linux-x86-64", "Linux-ARM64", "Windows-x86-64"},
			$SystemID
		],
		Return[fail["UnsupportedPlatform", "Unsupported worker platform: " <> $SystemID]]
	];
	If[
		!(compiler === Automatic || MatchQ[compiler, {__String}]) ||
			!MatchQ[includes, {___String}] ||
			!MatchQ[flags, {___String}] ||
			!MatchQ[links, {___String}] ||
			!MemberQ[{True, False}, runtime],
		Return[
			fail[
				"InvalidOptions",
				"Compiler must be Automatic or an argument list; IncludeDirectories, CompileOptions and LinkerOptions must be lists of strings, and IncludeRuntime must be True or False."
			]
		]
	];
	includes = Quiet[Check[ExpandFileName /@ includes, $Failed]];
	If[!MatchQ[includes, {___String}],
		Return[fail["InvalidOptions", "IncludeDirectories must contain valid directory paths."]]
	];
	If[outputName === "" || StringContainsQ[outputName, FromCharacterCode[0]],
		Return[fail["InvalidOutput", "Provide a nonempty executable output name."]]
	];
	name = FileNameTake[outputName];
	If[MemberQ[{"", ".", ".."}, name] || StringContainsQ[name, {"/", "\\"}],
		Return[fail["InvalidOutput", "Provide an executable filename."]]
	];

	includeDirectory = Directory[];
	If[Head[source] === File,
		original = Quiet[Check[ExpandFileName[source[[1]]], $Failed]];
		If[!StringQ[original] || !FileExistsQ[original] || DirectoryQ[original],
			Return[
				fail[
					"SourceNotFound",
					"C source file not found: " <> source[[1]],
					<|"Source" -> source|>
				]
			]
		];
		includeDirectory = DirectoryName[original];
		text = Quiet[Check[Import[original, "Text", CharacterEncoding -> "UTF-8"], $Failed]],
		text = source
	];
	If[!StringQ[text],
		Return[
			fail["SourceReadFailed", "Could not read the C source as UTF-8.", <|"Source" -> source|>]
		]
	];

	extension = If[$OperatingSystem === "Windows", ".exe", ""];
	parent = FileNameJoin[{$TemporaryDirectory, "CWorker", "Workers"}];
	output = Quiet[
		Check[
			ExpandFileName[
				FileNameJoin[
					{
						parent,
						name <> If[extension =!= "" && !StringEndsQ[ToLowerCase[name], extension],
							extension,
							""
						]
					}
				]
			],
			$Failed
		]
	];
	If[!StringQ[output] || DirectoryQ[output] || output === original,
		Return[fail["InvalidOutput", "Output must name an executable file distinct from the C source."]]
	];

	If[compiler === Automatic,
		compiler = {FileNameJoin[{cWorkerDirectory, "CCompiler", $SystemID, "zig" <> extension}], "cc"}
	];
	compiler = llFindCompiler[compiler];
	If[FailureQ[compiler],
		Return[
			fail[
				"CompilerNotFound",
				"Could not run the C compiler. Check the bundled CCompiler/" <> $SystemID <> "/zig" <>
					extension <>
					" and its execution permissions, or set \"Compiler\" -> {\"/path/to/zig\", \"cc\"}.",
				<|"Cause" -> compiler|>
			]
		]
	];

	parent = DirectoryName[output];
	If[!DirectoryQ[parent],
		If[
			!StringQ[
				Quiet[Check[CreateDirectory[parent, CreateIntermediateDirectories -> True], $Failed]]
			],
			Return[fail["OutputDirectory", "Cannot create output directory: " <> parent]]
		]
	];
	temporary = Quiet[Check[CreateDirectory[FileNameJoin[{parent, CreateUUID[".cCompile-"]}]], $Failed]];
	If[!StringQ[temporary],
		Return[fail["BuildDirectory", "Cannot create a temporary build directory in " <> parent]]
	];

	WithCleanup[
		custom = FileNameJoin[{temporary, CreateUUID["custom-"] <> ".c"}];
		unit = If[runtime, FileNameJoin[{temporary, "worker.c"}], custom];
		executable = FileNameJoin[{temporary, "worker" <> extension}];
		If[
			Quiet[
				Check[Export[custom, text, "Text", CharacterEncoding -> "UTF-8"], $Failed]
			] === $Failed,
			Return[fail["SourceWriteFailed", "Cannot write the temporary C source."]]
		];
		compilerArgs = Join[
			compiler,
			{
				"-O3", "-std=c11", "-D_POSIX_C_SOURCE=200809L",
				"-I", temporary,
				"-iquote", includeDirectory,
				"-I", nativeDirectory
			},
			Flatten[({"-I", #}& /@ includes)],
			If[$OperatingSystem === "MacOSX",
				{"-idirafter", FileNameJoin[{nativeDirectory, "CompilerSupport", "MacOSX"}]},
				{}
			],
			flags
		];

		runCompiler[args_, expected_:None] := Module[{command = Join[compilerArgs, args], process},
			process = Quiet[Check[RunProcess[command], $Failed]];
			If[AssociationQ[process] && process["ExitCode"] === 0 && (expected === None || FileExistsQ[expected]), process,
				fail["CompilationFailed",
					"C worker compilation failed.\n" <> If[AssociationQ[process],
						process["StandardError"] <> process["StandardOutput"], "Could not run the compiler."],
					<|"Command" -> command, "Result" -> process,
						"Source" -> If[original === None, "Source text", original]|>]
			]
		];
		If[runtime,
			header = FileNameJoin[{temporary, CreateUUID["bindings-"] <> ".h"}];
			wrapper = If[onNewSymbols === None, "", "#define LLINK_DESCRIBE_BINDINGS 1\n"] <>
				"#define LLINK_BINDINGS_HEADER \"" <> FileNameTake[header] <> "\"\n#include \"llink_worker.c\"\n";
			fragmentInclude = "#include \"" <> FileNameTake[custom] <> "\"\n";
			(* Bracket the fragment during preprocessing in the actual runtime translation unit. *)
			marker = "\"" <> CreateUUID["fragment-"] <> "\"";
			If[Quiet[Check[Export[unit, wrapper, "Text"]; Export[header,
					marker <> "\n" <> fragmentInclude <> marker <> "\n", "Text"], $Failed]] === $Failed,
				Return[fail["SourceWriteFailed", "Cannot write the worker runtime wrapper."]]
			]
		];
		preprocessed = FileNameJoin[{temporary, "fragment.i"}];
		result = runCompiler[{"-E", "-P", unit, "-o", preprocessed}, preprocessed];
		If[FailureQ[result], Return[result]];
		fragment = Quiet[Check[Import[preprocessed, "Text", CharacterEncoding -> "UTF-8"], $Failed]];
		If[!StringQ[fragment], Return[fail["SourceReadFailed", "Cannot read preprocessed worker source."]]];
		If[runtime,
			parts = StringSplit[fragment, marker];
			If[!MatchQ[parts, {_String, _String, _String}],
				Return[fail["SymbolDiscoveryFailed", "Cannot locate the fragment in the C preprocessor output."]]
			];
			fragment = parts[[2]];
			If[Quiet[Check[Export[header, fragmentInclude <> automaticBindingSource[fragment], "Text"], $Failed]] === $Failed,
				Return[fail["SourceWriteFailed", "Cannot write the generated bindings."]]
			]
		];
		pragmaFiles = pragmaLinkFiles[fragment, includeDirectory];
		If[pragmaFiles === $Failed,
			Return[fail["InvalidLinkPragma", "Expected #pragma link \"path/to/library\"."]]
		];
		missingLibrary = SelectFirst[pragmaFiles, MissingQ, None];
		If[missingLibrary =!= None,
			Return[fail["LibraryNotFound", "Cannot resolve #pragma link. Tried:\n" <>
				StringRiffle[missingLibrary[[2]], "\n"], <|"Tried" -> missingLibrary[[2]]|>]]
		];
		(* Keep each absolute directory in one argument, even if it contains a comma. *)
		libraryDirs = DeleteDuplicates[DirectoryName /@ pragmaFiles];
		runPathOptions = If[$OperatingSystem === "Windows", {},
			Flatten[{"-Xlinker", "-rpath", "-Xlinker", #}& /@ libraryDirs]
		];
		result = runCompiler[Join[{unit, FileNameJoin[{nativeDirectory, "wxfc.c"}], "-o", executable},
			pragmaFiles, links, runPathOptions], executable];
		If[FailureQ[result], Return[result]];

		(* RunProcess captures diagnostics; report successful compiler output once it exits. *)
		If[report =!= Automatic,
			Scan[
				If[StringLength[#] > 0, report[#]]&,
				{result["StandardError"], result["StandardOutput"]}
			]
		];

		If[$OperatingSystem === "Windows" && libraryDirs =!= {},
			dllPath = StringRiffle[libraryDirs, ";"];
			If[Quiet[Check[writeWorkerRunPath[executable, dllPath], $Failed]] === $Failed,
				Return[fail["OutputWriteFailed", "Cannot save the worker DLL search path."]]
			];
			probeEnvironment = workerProbeEnvironment[dllPath]
		];

		If[runtime && onNewSymbols =!= None,
			result = Quiet[Check[RunProcess[{executable, "--list-bindings"}, All, ProcessDirectory -> temporary, ProcessEnvironment -> probeEnvironment], $Failed]];
			symbolFile = FileNameJoin[{temporary, "binding-names"}];
			If[!AssociationQ[result] || result["ExitCode"] =!= 0 || !FileExistsQ[symbolFile],
				Return[fail["SymbolDiscoveryFailed", "Could not read the compiled worker bindings. " <> bindingProbeDiagnostic[result],
					<|"Result" -> result, "LibraryDirectories" -> libraryDirs|>]]
			];
			symbols = Quiet[Check[FromCharacterCode[BinaryReadList[symbolFile, "Byte"], "UTF-8"], $Failed]];
			If[!StringQ[symbols], Return[fail["SymbolDiscoveryFailed", "Cannot read the UTF-8 binding names."]]];
			symbols = StringSplit[symbols, FromCharacterCode[0]]
		];
		published = Quiet[Check[RenameFile[executable, output, OverwriteTarget -> True], $Failed]];
		If[!StringQ[published],
			Return[
				fail[
					"OutputWriteFailed",
					"Cannot replace executable: " <> output <>
						". Stop any worker using it and check directory permissions.",
					<|"Output" -> output|>
				]
			]
		];
		If[onNewSymbols =!= None, onNewSymbols[symbols]];
		output,
		Quiet[DeleteDirectory[temporary, DeleteContents -> True]]
	]
];

cCompile[___] := compileFailure[
	"InvalidArguments",
	"Use cCompile[CSourceText or File[\"source.c\"], \"outputName\", options]."
];
