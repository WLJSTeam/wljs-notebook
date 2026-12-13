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

cellCompiler[] := With[{zig = FileNameJoin[{CoffeeLiqueur`CWorker`Private`cWorkerDirectory,
    "CCompiler", $SystemID, If[$OperatingSystem === "Windows", "zig.exe", "zig"]}]},
    If[FileExistsQ[zig] && compilerAvailableQ[{zig, "cc"}],
        {zig, "cc"},
        With[{commands = DeleteDuplicates[Cases[{wlCompilerCommand[], {"zig", "cc"}, {"gcc"}, {"clang"}, {"cc"}}, {__String}]]},
            SelectFirst[commands, compilerAvailableQ, Failure["CompilerNotFound", <|
                "MessageTemplate" -> "No compatible C11 compiler was found. Checked bundled Zig at " <> zig <>
                    " and tried " <> StringRiffle[StringRiffle /@ commands, ", "] <> ".",
                "Tried" -> Prepend[commands, {zig, "cc"}]|>]]
        ]
    ]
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

compile[text_, onOutput_, opts___Rule] := Module[{compiler = cellCompiler[], path, next, previous},
    If[FailureQ[compiler], Return[compiler]];
    path = cCompile[text, CreateUUID["wljs-c-"], "Compiler" -> compiler, opts];
    If[FailureQ[path], Return[path]];
    next = cLaunch[path, onCrash, "OnStandardOutput" -> onOutput];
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

wrap[str_String] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: small; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"

wrap[str_String, True] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: medium; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"

preformatted[text_] := "<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\"><span>" <> text <> "</span></pre>";

finishedQ[t_, hash_][data_, stdout_String] := With[{
    output = If[stdout === "", "", preformatted[escapeHTML[stdout]]],
    status = If[FailureQ[data], preformatted["⚠️ " <> toString[data]], toString[data]],
    link = If[MatchQ[data, Failure["CompilerNotFound", _] |
        Failure["LibraryUnavailable", KeyValuePattern["Cause" -> Failure["CompilerNotFound", _]]]],
        "<a class=\"underline\" href=\"https://ziglang.org/download/\" target=\"_blank\" rel=\"noopener noreferrer\">Download Zig</a>", ""]
},
    EventFire[Internal`Kernel`RemoteEvent[t["Hash"]], "Result", <|"Data" -> wrap[output <> status <> link, True], "Meta" -> Sequence["Display" -> "html", "Hash" -> hash]|>];
    EventFire[Internal`Kernel`RemoteEvent[t["Hash"]], "Finished", True];
]

Internal`Kernel`CEvaluator`Interrupt[] := If[MatchQ[worker, _cWorker], releaseWorker[worker]];

Internal`Kernel`CEvaluator = Function[t, With[{hash = CreateUUID[]},
    Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>], names = {}, stdout = ""},
        With[{result = compile[t["Data"], Function[text, stdout = text], "IncludeDirectories" -> {Directory[]},
            "OnNewSymbols" -> Function[heads, names = heads]]},
            If[FailureQ[result],
                finishedQ[t, hash][result, stdout],
                Scan[Function[name,
                    If[Names[name] === {}, With[{s = Symbol[name]}, s::usage = "C worker callback"]]
                ], names];
                finishedQ[t, hash][StringTemplate["PID: ``"][cWorkerInformation[result]["PID"]], stdout]
            ]
        ]
    ]
]];

CSubmit::failure = "``";

reportFailure[error_] := Message[CSubmit::failure, If[Head[error] === Failure, error["Message"], error]];

inactiveReason[] := Replace[worker, $Failed -> "No active C worker. Evaluate a .c cell first."];

submit[expr_, onResult_, onFailure_] := If[FailureQ[worker],
    onFailure[inactiveReason[]]; $Failed,
    With[{request = cRun[worker, expr, onResult, onFailure]},
        If[FailureQ[request], onFailure[request]];
        request
    ]
];

CSubmit[expr_] := submit[expr, None, reportFailure];

CEvaluate = CFetch;
CEvaluateAsync = CFetchAsync;

fetch[expr_, receive_] := submit[expr, receive, Function[error,
    reportFailure[error];
    receive[$Failed]
]];

CFetchAsync[expr_] := With[{p = Promise[]},
    fetch[expr, Function[value, p["Resolve", value]]];
    p
];

(* A synchronous caller owns its reply; callbacks release their reference when the request finishes. *)
CFetch[expr_] := With[{reply = CreateDataStructure["Queue"]},
    fetch[expr, Function[value, reply["Push", value]]];
    TimeConstrained[
        While[reply["EmptyQ"], Pause[0.03]];
        reply["Pop"],
        9999999, reportFailure["Timed out waiting for the worker."]; $Failed
    ]
];

(* rebuild autocomplete *)
Internal`Kernel`RefreshAutocomplete[];

End[]

EndPackage[]



