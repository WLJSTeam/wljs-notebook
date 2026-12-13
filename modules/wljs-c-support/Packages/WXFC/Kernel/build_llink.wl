(* Native build fallback. Commands are argument lists; paths never enter a shell.
   Set llinkCompiler = {"/path/to/zig", "cc"} before loading to override discovery. *)
llFindCompiler[override_:Automatic] := Module[{candidates, probe, compiler},
	candidates = If[override =!= Automatic,
		{override},
		If[ValueQ[llinkCompiler] && MatchQ[llinkCompiler, {__String}],
			{llinkCompiler},
			If[$OperatingSystem === "Windows",
				{{"zig", "cc"}, {"clang"}, {"gcc"}},
				{{"cc"}, {"clang"}, {"gcc"}, {"zig", "cc"}}
			]
		]
	];

	compiler = SelectFirst[
		candidates,
		(
			(* zig cc --version can create a.o in the caller's working directory. *)
			probe = Quiet[Check[RunProcess[Join[#, {"-std=c11", "-E", "-P", "-x", "c", "-"}],
				All, "#if __STDC_VERSION__ >= 201112L\nwxfc_c11_ready\n#endif\n"], $Failed]];
			AssociationQ[probe] && probe["ExitCode"] === 0 && StringTrim[probe["StandardOutput"]] === "wxfc_c11_ready"
		)&,
		Missing["Compiler"]
	];
	If[MissingQ[compiler], Return[Failure["CompilerNotFound", <|"Tried" -> candidates|>]]];
	compiler
];

llBuild[directory_String, destination_String] := Module[
	{
		compiler, include, extension, library, workerExecutable, common, link, commands, result,
		source = FileNameJoin[{directory, "Native", "llink.c"}]
	},
	If[!MemberQ[{"MacOSX", "Unix", "Windows"}, $OperatingSystem],
		Return[Failure["UnsupportedPlatform", <|"SystemID" -> $SystemID|>]]
	];
	compiler = llFindCompiler[];
	If[FailureQ[compiler], Return[compiler]];

	include = FileNameJoin[{$InstallationDirectory, "SystemFiles", "IncludeFiles", "C"}];
	If[!FileExistsQ[FileNameJoin[{include, "WolframLibrary.h"}]],
		Return[Failure["HeadersNotFound", <|"Path" -> include|>]]
	];

	If[!DirectoryQ[destination],
		Quiet[
			Check[
				CreateDirectory[destination, CreateIntermediateDirectories -> True],
				Return[Failure["BuildDirectory", <|"Path" -> destination|>]]
			]
		]
	];

	extension = Switch[$OperatingSystem,
		"MacOSX", ".dylib",
		"Windows", ".dll",
		_, ".so"
	];
	library = FileNameJoin[{destination, "llink" <> extension}];
	workerExecutable = FileNameJoin[
		{destination, "llink_worker" <> If[$OperatingSystem === "Windows", ".exe", ""]}
	];
	common = {"-O3", "-std=c11", "-D_POSIX_C_SOURCE=200809L"};
	link = Switch[$OperatingSystem,
		"MacOSX", {"-dynamiclib", "-pthread"},
		"Windows", {"-shared"},
		_, {"-shared", "-fPIC", "-pthread"}
	];

	commands = {
		Join[compiler, common, link, {"-isystem", include, source, "-o", library}],
		Join[
			compiler,
			common,
			{
				FileNameJoin[{directory, "Native", "llink_worker.c"}],
				FileNameJoin[{directory, "Native", "wxfc.c"}],
				"-o",
				workerExecutable
			}
		]
	};

	Do[
		result = Quiet[Check[RunProcess[command], $Failed]];
		If[!AssociationQ[result] || result["ExitCode"] =!= 0,
			Return[Failure["BuildFailed", <|"Command" -> command, "Result" -> result|>]]
		],
		{command, commands}
	];
	<|"Library" -> library, "Worker" -> workerExecutable|>
];
