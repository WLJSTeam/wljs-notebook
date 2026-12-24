BeginPackage["CoffeeLiqueur`Extensions`CCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`Extensions`FrontendObject`",
    "CoffeeLiqueur`Extensions`Communication`"
}];

CSubmit::usage = "CSubmit[expr] submits expr to the notebook's C session for evaluation"

CFetch::usage = "alias for CEvaluate";
CFetchAsync::usage = "alias for CEvaluateAsync";

CEvaluate::usage = "CEvaluate[expr] evaluates expr in the notebook's C session and returns the result";
CEvaluateAsync::usage = "CEvaluateAsync[expr] evaluates expr in the notebook's C session and returns Promise";

Begin["`Private`"]

wlCompilerCommand[] := Module[{driver, options, name, dir},
    Needs["CCompilerDriver`" -> None];
    driver = Quiet[CCompilerDriver`DefaultCCompiler[]];
    If[FailureQ[driver], Return[{}]];
    options = If[ListQ[CCompilerDriver`$CCompiler], Association[CCompilerDriver`$CCompiler], <||>];
    name = driver["ResolveCompilerName"][Lookup[options, "CompilerName", Automatic]];
    If[!StringQ[name], Return[{}]];
    dir = driver["ResolveInstallation"][Lookup[options, "CompilerInstallation", Automatic]];
    If[StringQ[dir] && FileNameTake[name] === name,
        name = SelectFirst[FileNameJoin /@ {{dir, name}, {dir, "bin", name}}, FileExistsQ, FileNameJoin[{dir, name}]]
    ];
    If[MemberQ[{"zig", "zig.exe"}, ToLowerCase[FileNameTake[name]]], {name, "cc"}, {name}]
];

(* Exercise the C11 preprocessor interface the worker build actually uses. *)
compilerAvailableQ[command_] := Module[{probe},
    probe = Quiet[Check[RunProcess[Join[command, {"-std=c11", "-E", "-P", "-x", "c", "-"}],
        All, "#if __STDC_VERSION__ >= 201112L\nwljs_c11_ready\n#endif\n"], $Failed]];
    AssociationQ[probe] && probe["ExitCode"] === 0 && StringTrim[probe["StandardOutput"]] === "wljs_c11_ready"
];

installedZigPaths[] := Switch[$OperatingSystem,
    "Windows", With[{local = Environment["LOCALAPPDATA"]},
        If[StringQ[local] && local =!= "", {FileNameJoin[{local, "Programs", "Zig", "zig.exe"}],
            FileNameJoin[{local, "Programs", "WLJS", "Zig", "zig.exe"}]}, {}]
    ],
    "MacOSX", {"/Applications/ZIG/zig", FileNameJoin[{"/Applications", "WLJS Zig (" <> $SystemID <> ")", "zig"}],
        FileNameJoin[{"/opt", "wljs", "zig", $SystemID, "zig"}]},
    "Unix", {FileNameJoin[{"/opt", "wljs", "zig", $SystemID, "zig"}]},
    _, {}
];

cellCompiler[] := Module[{bundled, commands, compiler, fallbacks},
    bundled = FileNameJoin[{CoffeeLiqueur`CWorker`Private`cWorkerDirectory, "CCompiler", $SystemID,
        If[$OperatingSystem === "Windows", "zig.exe", "zig"]}];
    commands = {#, "cc"} & /@ Join[{"zig"}, installedZigPaths[], {bundled}];
    compiler = SelectFirst[commands, compilerAvailableQ];
    If[!MissingQ[compiler], Return[compiler]];

    fallbacks = DeleteDuplicates[Cases[{wlCompilerCommand[], {"gcc"}, {"clang"}, {"cc"}}, {__String}]];
    fallbacks = Select[fallbacks, !MemberQ[commands, #] &];
    commands = Join[commands, fallbacks];
    SelectFirst[fallbacks, compilerAvailableQ, Failure["CompilerNotFound", <|
        "MessageTemplate" -> "No compatible C11 compiler was found. Tried " <>
            StringRiffle[StringRiffle /@ commands, ", "] <> ".",
        "Tried" -> commands|>]]
];

(* cLaunch uses a native host initialized at package load. Its build fallback
   reads llinkCompiler only when the packaged host and cache are unavailable. *)
Block[{CoffeeLiqueur`CWorker`Private`llinkCompiler},
    CoffeeLiqueur`CWorker`Private`llinkCompiler := cellCompiler[];
    Needs["CoffeeLiqueur`CWorker`", FileNameJoin[{"WXFC","Kernel","CWorker.wl"}]]
];

workers = <||>;

notebookKey[uid_String] := uid;
notebookKey[_] := If[Length[workers] == 0, CreateUUID[], RandomChoice[Keys[workers]]];

workerFor[uid_] := Lookup[workers, notebookKey[uid], $Failed];

crashes[_] := 0;

releaseWorker[uid_, w_cWorker] := With[{path = workerFile[w]},
    If[workers[uid] === w, KeyDropFrom[workers, uid]];
    cKill[w];
    workerFile[w] =.;
    If[StringQ[path] && FileExistsQ[path], DeleteFile[path]];
    True
];

onCrash[uid_][failure_] := ( 
    crashes[uid] = crashes[uid] + 1;
    If[crashes[uid] > 6,
        releaseWorker[uid, failure["Worker"]];
        crashes[uid] = 0;
        EchoLabel["Warning"]["C worker crashed more than 5 times. Please reevaluate cell or adjust the incoming data"];
    ,
        EchoLabel["Warning"]["C worker crashed. It will be restarted automatically"];
    ];
);

compile[uid_, text_, onOutput_, opts___Rule] := Module[{compiler = cellCompiler[], path, next, previous},
    If[FailureQ[compiler], Return[compiler]];
    path = cCompile[text, CreateUUID["wljs-c-"], "Compiler" -> compiler, opts];
    If[FailureQ[path], Return[path]];
    next = cLaunch[path, onCrash[uid], "OnEvent" -> (EventFire[#, True]&),
        "OnStandardOutput" -> onOutput, "AutoRestart" -> True, "MaxRestarts" -> 6];
    If[FailureQ[next], DeleteFile[path]; Return[next]];
    previous = workers[uid];
    workerFile[next] = path;
    workers[uid] = next;
    If[MatchQ[previous, _cWorker], crashes[uid] = 0; releaseWorker[uid, previous]];
    next
];

escapeHTML[str_String] := StringReplace[str, {
   "&" -> "&amp;",
   "<" -> "&lt;",
   ">" -> "&gt;",
   "\"" -> "&quot;",
   "'" -> "&#39;"
}]

toString[str_] := ToString[str]//escapeHTML
toString[_Missing] := ""
toString[a_Association] := "<i>"<>toString[a["Output"]] <>"</i>\n<code>"<> toString[a["Result"]] <> "</code>";

toString[f_Failure] := escapeHTML[Replace[f["Message"], Except[_String] :> ToString[f[[1]]]]]

wrap[str_String, size_String] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: " <> size <> "; padding-left: 0.1rem; padding-bottom: 0.15rem;\">" <> str <> "</div>"

preformatted[text_] := "<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\"><span>" <> text <> "</span></pre>";

cellResult[t_, hash_, stdout_, body_, size_] := With[{output = If[stdout === "", "", preformatted[escapeHTML[stdout]]]},
    EventFire[Internal`Kernel`RemoteEvent[t["Hash"]], "Result", <|"Data" -> wrap[output <> body, size], "Meta" -> Sequence["Display" -> "html", "Hash" -> hash]|>]
];

failedQ[t_, hash_][error_, stdout_String] := With[{
    missingCompiler = MatchQ[error, Failure["CompilerNotFound", _] |
        Failure["LibraryUnavailable", KeyValuePattern["Cause" -> Failure["CompilerNotFound", _]]]]
},
    cellResult[t, hash, stdout, preformatted["⚠️ " <> toString[error]] <>
        If[missingCompiler,
            "<a class=\"underline\" style=\"text-decoration: underline;\" href=\"https://github.com/WLJSTeam/wljs-notebook/releases\" target=\"_blank\" rel=\"noopener noreferrer\">Install C toolchain</a><br>" <>
            "Choose the <code>" <> escapeHTML[$SystemID] <> "</code> toolchain on the WLJS Releases page. " <>
            "Or install any C11 compiler on your system. We recommend <a class=\"underline\" style=\"text-decoration: underline;\" href=\"https://ziglang.org/download/\" target=\"_blank\" rel=\"noopener noreferrer\">Zig</a>. After installation, run the cell again. If you changed PATH, restart WLJS Notebook first.",
            ""], "small"];
    EventFire[Internal`Kernel`RemoteEvent[t["Hash"]], "Error", Which[
        missingCompiler, "C compiler not found",
        MatchQ[error, Failure["CompilationFailed", _]], "Compile-time error",
        MatchQ[error, Failure["LaunchFailed", _]], "C worker failed to start",
        True, "C evaluation failed"
    ]]
];

Internal`Kernel`CEvaluator`Interrupt[notebook_:System`$EvaluationContext["Notebook"]] := With[{uid = notebookKey[notebook]},
    With[{w = workers[uid]},
        If[MatchQ[w, _cWorker] && cWorkerInformation[w]["PendingRequests"] > 0,     
            crashes[uid] = 0;
            releaseWorker[uid, w]
        ]  
    ]
];

Internal`Kernel`CEvaluator = Function[t, With[{hash = CreateUUID[]},
    Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>], names = {}, stdout = ""},
        With[{result = compile[notebookKey[System`$EvaluationContext["Notebook"]], t["Data"], Function[text, stdout = text], "IncludeDirectories" -> {Directory[]},
            "OnNewSymbols" -> Function[heads, names = heads]]},
            If[FailureQ[result],
                failedQ[t, hash][result, stdout],
                Scan[Function[name,
                    If[Names[name] === {}, With[{s = Symbol[name]}, s::usage = "C worker callback"]]
                ], names];
                cellResult[t, hash, stdout, StringTemplate["PID: ``"][cWorkerInformation[result]["PID"]], "medium"];
                EventFire[Internal`Kernel`RemoteEvent[t["Hash"]], "Finished", True]
            ]
        ]
    ]
]];

CSubmit::failure = "``";

reportFailure[error_] := Message[CSubmit::failure, If[Head[error] === Failure, error["Message"], error]];

inactiveReason = "No active C worker. Evaluate a .c cell first.";

submit[$Failed, expr_, onResult_, onFailure_] := (onFailure[inactiveReason]; $Failed);
submit[w_, expr_, onResult_, onFailure_] := With[{request = cRun[w, expr, onResult, onFailure]},
    If[FailureQ[request], onFailure[request]];
    request
];

Options[CSubmit] = Options[CFetch] = Options[CFetchAsync] = {
    "Notebook" :> CoffeeLiqueur`Extensions`RemoteCells`RemoteNotebook[System`$EvaluationContext["Notebook"]]
};

CSubmit[expr_, OptionsPattern[]] := submit[workerFor[OptionValue["Notebook"][[1]]], expr, None, reportFailure];

CEvaluate = CFetch;
CEvaluateAsync = CFetchAsync;

fetch[w_, expr_, receive_] := submit[w, expr, receive, Function[error,
    reportFailure[error];
    receive[$Failed]
]];

CFetchAsync[expr_, OptionsPattern[]] := With[{w = workerFor[OptionValue["Notebook"][[1]]], p = Promise[]},
    fetch[w, expr, Function[value, p["Resolve", value]]];
    p
];

(* A synchronous caller owns its reply; callbacks release their reference when the request finishes. *)
CFetch[expr_, OptionsPattern[]] := With[{w = workerFor[OptionValue["Notebook"][[1]]], reply = CreateDataStructure["Queue"]},
    fetch[w, expr, Function[value, reply["Push", value]]];
    TimeConstrained[
        While[reply["EmptyQ"], Pause[0.03]];
        reply["Pop"],
        9999999, reportFailure["Timed out waiting for the worker."]; $Failed
    ]
];

End[]

EndPackage[]



