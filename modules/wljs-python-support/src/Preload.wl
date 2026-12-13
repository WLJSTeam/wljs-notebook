BeginPackage["CoffeeLiqueur`Extensions`PyCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`Extensions`FrontendObject`",
    "CoffeeLiqueur`Extensions`Communication`"
}];

PySubmit::usage = "PySubmit[expr] submits expr for evaluation on active Python session"

PyFetch::usage = "alias for PyEvaluate";
PyFetchAsync::usage = "alias for PyEvaluateAsync";

PyEvaluate::usage = "PyEvaluate[expr] evaluates expr in active Python session and returns the result";
PyEvaluateAsync::usage = "PyEvaluateAsync[expr] evaluates expr in active Python session and returns Promise";

Begin["`Private`"]

Needs["CoffeeLiqueur`PyWorker`", FileNameJoin[{"WXFPython","Kernel","PyWorker.wl"}]];

worker = $Failed;

startWorker[] := Module[{},
    If[MatchQ[worker, _pyWorker],
        If[MemberQ[{"Idle", "Running"}, pyWorkerInformation[worker]["State"]], Return[worker]];
        pyKill[worker]
    ];
    worker = pyLaunch["OnCrash" -> onCrash]
];

onCrash[msg_] := (
    If[worker === msg["Worker"], worker = $Failed];
    pyKill[msg["Worker"]];
    EchoLabel["Warning"]["Python worker crashed. Please reevaluate a .py cell to resume."];
);

escapeHTML[str_String] := StringReplace[str, {
   "&" -> "&amp;",
   "<" -> "&lt;",
   ">" -> "&gt;",
   "\"" -> "&quot;",
   "'" -> "&#39;"
}]

toString[str_] := ToString[str]//escapeHTML
toString[_Missing] := ""
toString[a_Association] := escapeHTML[ToString[a, InputForm]];

toString[f_Failure] := f["Message"]//escapeHTML

wrap[str_String] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: medium; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"

cellHTML[output_String, result_] := Which[
    output === "", toString[result],
    result === Null, toString[output],
    True, "<i>" <> toString[output] <> "</i>\n<code>" <> toString[result] <> "</code>"
];

finishedQ[t_, hash_][{output_String, result_}] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap[cellHTML[output, result]], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]

failedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap["<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\">⚠️ "<>toString[data]<>"</pre>"], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]


Internal`Kernel`PyEvaluator`Interrupt[] := If[MatchQ[worker, _pyWorker], pyInterrupt[worker], False];

Internal`Kernel`PyEvaluator = Function[t, Module[{hash = CreateUUID[], request},
    Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
        If[FailureQ[startWorker[]],
            failedQ[t, hash]["Failed to start python interpreter. See messages"];
            Return[]
        ];

        request = pyExec[worker, t["Data"], finishedQ[t, hash], failedQ[t, hash],
            "WorkingDirectory" -> Directory[], "SeparateOutput" -> True,
            "OnNewSymbols" -> Function[names,
                Scan[Function[name,
                    If[Names[name] === {}, With[{s = Symbol[name]}, s::usage = "Python's defined symbol"]]
                ], names]
            ]
        ];
        If[FailureQ[request], failedQ[t, hash][request]]
    ]
]];

PySubmit::failure = "``";

PySubmit[expr_] := If[FailureQ[worker], $Failed, pyRun[worker, expr, None, Function[result, Message[PySubmit::failure, result]]]]

PyEvaluate = PyFetch;
PyEvaluateAsync = PyFetchAsync;

PyFetchAsync[expr_] := If[FailureQ[worker], $Failed, Module[{p = Promise[], request, failed},
    failed = Function[error,
        Message[PySubmit::failure, If[Head[error] === Failure, error["Message"], error]];
        p["Resolve", $Failed]
    ];
    request = pyRun[worker, expr, Function[value, p["Resolve", value]], failed];
    If[FailureQ[request], failed[request]];
    p
]];

PyFetch[expr_] := If[FailureQ[worker], $Failed, WaitAll[PyFetchAsync[expr], 9999999]];

(* rebuild autocomplete *)
Internal`Kernel`RefreshAutocomplete[];

End[]

EndPackage[]



