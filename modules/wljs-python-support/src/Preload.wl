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

startWorker[] := If[
    MatchQ[worker, _pyWorker] && MemberQ[{"Idle", "Running"}, pyWorkerInformation[worker]["State"]],
    worker,
    If[MatchQ[worker, _pyWorker], pyKill[worker]];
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

wrap[str_String] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: small; white-space: pre-wrap; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"
wrap[str_String, True] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: medium; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"

cellHTML[output_String, result_] := Which[
    output === "", toString[result],
    result === Null, escapeHTML[output],
    True, "<i>" <> escapeHTML[output] <> "</i>" <> If[StringEndsQ[output, "\n"], "", "\n"] <>
        "<code>" <> toString[result] <> "</code>"
];

finishedQ[t_, hash_][{output_String, result_}] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap[cellHTML[output, result], True], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |>];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]

failedQ[t_, hash_][data_, missingPython_:False] := With[{
    link = If[missingPython, "<a class=\"underline\" style=\"text-decoration: underline;\" href=\"https://www.python.org/downloads/\" target=\"_blank\" rel=\"noopener noreferrer\">Download Python</a><br>Restart WLJS Notebook after installation to use .py cells.", ""],
    status = Which[
        missingPython, "Python interpreter not found",
        MatchQ[data, Failure["PythonError", _]], "CPython exception",
        True, "Python evaluation failed"
    ]
},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap["<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\">⚠️ "<>toString[data]<>"</pre>"<>link], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Error", status];
]


Internal`Kernel`PyEvaluator`Interrupt[] := If[MatchQ[worker, _pyWorker], pyInterrupt[worker], False];

registerSymbols[names_List] := Scan[Function[name,
    If[Names[name] === {}, With[{s = Symbol[name]}, s::usage = "Python's defined symbol"]]
], names];

Internal`Kernel`PyEvaluator = Function[t, With[{hash = CreateUUID[]},
    Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
        With[{w = startWorker[]},
            If[FailureQ[w],
                failedQ[t, hash][Replace[w, $Failed -> "No compatible 64-bit CPython 3.9+ interpreter was found."], w === $Failed],
                With[{request = pyExec[w, t["Data"], finishedQ[t, hash], failedQ[t, hash],
                    "WorkingDirectory" -> Directory[], "SeparateOutput" -> True, "OnNewSymbols" -> registerSymbols]},
                    If[FailureQ[request], failedQ[t, hash][request]]
                ]
            ]
        ]
    ]
]];

PySubmit::failure = "``";

reportFailure[error_] := Message[PySubmit::failure, If[Head[error] === Failure, error["Message"], error]];

inactiveReason[] := Replace[worker, $Failed -> "No active Python worker. Evaluate a .py cell first."];

submit[expr_, onResult_, onFailure_] := If[FailureQ[worker],
    onFailure[inactiveReason[]]; $Failed,
    With[{request = pyRun[worker, expr, onResult, onFailure]},
        If[FailureQ[request], onFailure[request]];
        request
    ]
];

PySubmit[expr_] := submit[expr, None, reportFailure];

PyEvaluate = PyFetch;
PyEvaluateAsync = PyFetchAsync;

fetch[expr_, receive_] := submit[expr, receive, Function[error,
    reportFailure[error];
    receive[$Failed]
]];

PyFetchAsync[expr_] := If[FailureQ[worker],
    reportFailure[inactiveReason[]]; $Failed,
    With[{p = Promise[]},
        fetch[expr, Function[value, p["Resolve", value]]];
        p
    ]
];

(* A synchronous caller owns its reply; callbacks release their reference when the request finishes. *)
PyFetch[expr_] := With[{reply = CreateDataStructure["Queue"]},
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



