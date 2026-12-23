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
        With[{next = pyLaunch["OnCrash" -> onCrash[uid], "OnEvent" -> EventFire]},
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
   "'" -> "&#39;",
   "\n" -> "<br/>"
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
    True, escapeHTML[output] <> "<br/>" <>
        "<code>" <> toString[result] <> "</code>"
];

emitCell[t_, hash_, display_, data_] := EventFire[Internal`Kernel`RemoteEvent[t["Hash"]], "Result",
    <|"Data" -> data, "Meta" -> Sequence["Display" -> display, "Hash" -> hash]|>];

displayCell[t_, hash_, {"text/html" | "image/svg+xml", data_String}] := emitCell[t, hash, "html", data];
displayCell[t_, hash_, {"text/latex", data_String}] := emitCell[t, hash, "latex", data];
displayCell[t_, hash_, {"text/markdown", data_String}] := emitCell[t, hash, "markdown", data];
displayCell[t_, hash_, {"text/plain", data_String}] := emitCell[t, hash, "html", wrap[escapeHTML[data]]];
displayCell[t_, hash_, {mime : ("image/png" | "image/jpeg"), data_ByteArray}] :=
    emitCell[t, hash, "image", "data:" <> mime <> ";base64," <> BaseEncode[data]];

emitDisplays[t_, hash_, records_List] := Module[{next = hash},
    Scan[(displayCell[t, next, #]; next = CreateUUID[]) &, records];
    next
];

finishedQ[t_, hash_][{records_List, output_String, result_}] := With[{next = emitDisplays[t, hash, records]},
    If[records === {} || output =!= "" || result =!= Null,
        emitCell[t, next, "html", wrap[cellHTML[output, result], True]]
    ];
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
    With[{next = emitDisplays[t, hash, If[MatchQ[data, Failure["PythonError", _]], Lookup[data[[2]], "DisplayOutput", {}], {}]]},
        emitCell[t, next, "html", wrap["<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\">⚠️ "<>toString[data]<>"</pre>"<>link]]
    ];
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
                    "WorkingDirectory" -> Directory[], "SeparateOutput" -> "Display", "OnNewSymbols" -> registerSymbols]},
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

End[]

EndPackage[]



