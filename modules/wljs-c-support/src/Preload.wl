BeginPackage["CoffeeLiqueur`Extensions`CCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`Extensions`FrontendObject`",
    "CoffeeLiqueur`Extensions`Communication`"
}];

CSubmit::usage = "CSubmit[expr] submits expr for evaluation on active C session"

CFetch::usage = "alias for CEvaluate";
CFetchAsync::usage = "alias for CEvaluateAsync";

CEvaluate::usage = "CEvaluate[expr] evaluates expr in active C session and returns the result";
CEvaluateAsync::usage = "CEvaluateAsync[expr] evaluates expr in active C session and returns Promise";

Begin["`Private`"]

Needs["CCompilerDriver`"];

wlCompilerCommand[] := Module[{driver, options, name, dir},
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

cellCompiler[] := Module[{commands},
    commands = DeleteDuplicates[Cases[{wlCompilerCommand[], {"zig", "cc"}, {"gcc"}, {"clang"}, {"cc"}}, {__String}]];
    SelectFirst[commands, compilerAvailableQ, Failure["CompilerNotFound", <|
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

worker = $Failed;

releaseWorker[w_cWorker] := Module[{path = workerFile[w]},
    If[worker === w, worker = $Failed];
    cKill[w];
    workerFile[w] =.;
    If[StringQ[path] && FileExistsQ[path], DeleteFile[path]];
];

onCrash[failure_] := (
    releaseWorker[failure["Worker"]];
    EchoLabel["Warning"]["C worker crashed. Please reevaluate the .c cell to resume."];
);

compile[text_, opts___Rule] := Module[{compiler = cellCompiler[], path, next, previous},
    If[FailureQ[compiler], Return[compiler]];
    path = cCompile[text, CreateUUID["wljs-c-"], "Compiler" -> compiler, opts];
    If[FailureQ[path], Return[path]];
    next = cLaunch[path, onCrash];
    If[FailureQ[next], DeleteFile[path]; Return[next]];
    previous = worker;
    workerFile[next] = path;
    worker = next;
    If[MatchQ[previous, _cWorker], releaseWorker[previous]];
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

wrap[str_String] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: medium; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"

finishedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap[toString[data]], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]

failedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap["<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\">⚠️ "<>toString[data]<>"</pre>"], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]


Internal`Kernel`CEvaluator`Interrupt[] := If[MatchQ[worker, _cWorker], releaseWorker[worker]];

Internal`Kernel`CEvaluator = Function[t, Module[{hash = CreateUUID[], names = {}, result},
    Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
        result = compile[t["Data"], "IncludeDirectories" -> {Directory[]},
            "OnNewSymbols" -> Function[heads, names = heads]];
        If[FailureQ[result],
            failedQ[t, hash][result],
            Scan[Function[name,
                If[Names[name] === {}, With[{s = Symbol[name]}, s::usage = "C worker callback"]]
            ], names];
            finishedQ[t, hash][StringTemplate["PID: ``"][cWorkerInformation[result]["PID"]]]
        ]
    ]
]];

CSubmit::failure = "``";

CSubmit[expr_] := If[FailureQ[worker], $Failed,
    cRun[worker, expr, None, Function[result, Message[CSubmit::failure, result]]]];

CEvaluate = CFetch;
CEvaluateAsync = CFetchAsync;

CFetchAsync[expr_] := Module[{p = Promise[], request, failed},
    failed = Function[error, Message[CSubmit::failure, error]; p["Resolve", $Failed]];
    request = cRun[worker, expr, Function[value, p["Resolve", value]], failed];
    If[FailureQ[request], failed[request]];
    p
];

CFetch[expr_] := If[FailureQ[worker], $Failed, WaitAll[CFetchAsync[expr], 9999999]];

(* rebuild autocomplete *)
Internal`Kernel`RefreshAutocomplete[];

End[]

EndPackage[]



