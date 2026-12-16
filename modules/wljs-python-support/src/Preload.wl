BeginPackage["CoffeeLiqueur`Extensions`PyCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`Extensions`FrontendObject`",
    "CoffeeLiqueur`Extensions`Communication`"
}];

PySubmit::usage = "PySubmit[expr] submits expr to the notebook's Python session for evaluation"

PyFetch::usage = "alias for PyEvaluate";
PyFetchAsync::usage = "alias for PyEvaluateAsync";

PyEvaluate::usage = "PyEvaluate[expr] evaluates expr in the notebook's Python session and returns the result";
PyEvaluateAsync::usage = "PyEvaluateAsync[expr] evaluates expr in the notebook's Python session and returns Promise";

Begin["`Private`"]

Needs["CoffeeLiqueur`PyWorker`", FileNameJoin[{"WXFPython","Kernel","PyWorker.wl"}]];

workers = <||>;

notebookKey[uid_String] := uid;
notebookKey[_] := If[Length[workers] == 0, CreateUUID[], RandomChoice[Keys[workers]]];

workerFor[uid_] := Lookup[workers, notebookKey[uid], $Failed];

startWorker[uid_] := With[{w = workers[uid]},
    If[MatchQ[w, _pyWorker] && MemberQ[{"Idle", "Running"}, pyWorkerInformation[w]["State"]],
        w,
        If[MatchQ[w, _pyWorker], KeyDropFrom[workers, uid]; pyKill[w]];
        With[{next = pyLaunch["OnCrash" -> onCrash[uid]]},
            If[MatchQ[next, _pyWorker], workers[uid] = next];
            next
        ]
    ]
];

onCrash[uid_][msg_] := With[{w = msg["Worker"]},
    If[workers[uid] === w, KeyDropFrom[workers, uid]];
    pyKill[w];
    EchoLabel["Warning"]["Python worker crashed. Please reevaluate a .py cell to resume."];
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


Internal`Kernel`PyEvaluator`Interrupt[notebook_:System`$EvaluationContext["Notebook"]] := With[{w = workerFor[notebook]},
    If[MatchQ[w, _pyWorker], pyInterrupt[w], False]
];

registerSymbols[names_List] := Scan[Function[name,
    If[Names[name] === {}, With[{s = Symbol[name]}, s::usage = "Python's defined symbol"]]
], names];

Internal`Kernel`PyEvaluator = Function[t, With[{hash = CreateUUID[]},
    Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
        With[{w = startWorker[notebookKey[System`$EvaluationContext["Notebook"]]]},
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

inactiveReason = "No active Python worker. Evaluate a .py cell first.";

submit[$Failed, expr_, onResult_, onFailure_] := (onFailure[inactiveReason]; $Failed);
submit[w_, expr_, onResult_, onFailure_] := With[{request = pyRun[w, expr, onResult, onFailure]},
    If[FailureQ[request], onFailure[request]];
    request
];

Options[PySubmit] = Options[PyFetch] = Options[PyFetchAsync] = {
    "Notebook" :> CoffeeLiqueur`Extensions`RemoteCells`RemoteNotebook[System`$EvaluationContext["Notebook"]]
};

PySubmit[expr_, OptionsPattern[]] := submit[workerFor[OptionValue["Notebook"][[1]]], expr, None, reportFailure];

PyEvaluate = PyFetch;
PyEvaluateAsync = PyFetchAsync;

fetch[w_, expr_, receive_] := submit[w, expr, receive, Function[error,
    reportFailure[error];
    receive[$Failed]
]];

PyFetchAsync[expr_, OptionsPattern[]] := fetchAsync[workerFor[OptionValue["Notebook"][[1]]], expr];

fetchAsync[$Failed, expr_] := (reportFailure[inactiveReason]; $Failed);
fetchAsync[w_, expr_] := With[{p = Promise[]},
    fetch[w, expr, Function[value, p["Resolve", value]]];
    p
];

(* A synchronous caller owns its reply; callbacks release their reference when the request finishes. *)
PyFetch[expr_, OptionsPattern[]] := With[{w = workerFor[OptionValue["Notebook"][[1]]], reply = CreateDataStructure["Queue"]},
    fetch[w, expr, Function[value, reply["Push", value]]];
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



