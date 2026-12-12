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
startWorker := (worker = pyLaunch["OnCrash" -> onCrash]) /; FailureQ[worker];

onCrash[msg_] := With[{},
    EchoLabel["Warning"]["Python worker crashed. Please, reevaluate .py cells to continue"];
    pyKill[worker];
    worker = $Failed;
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

toString[f_Failure] := f["Message"]//escapeHTML

wrap[str_String] := "<div class=\"text-sm\">"<>str<>"</div>"

finishedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap[toString[data]], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]

failedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap["⚠️ "<>toString[data]], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]

Internal`Kernel`PyEvaluator = Function[t,  With[{hash = CreateUUID[]},
        Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
            If[FailureQ[startWorker],
                failedQ[t, hash]["Failed to start python interpreter. See messages"];
                Return[];
            ];

            pyExec[worker, t["Data"], finishedQ[t, hash], failedQ[t, hash], "WorkingDirectory" -> Directory[]];
        ];
    ]
];

PySubmit::failure = "``";

PySubmit[expr_] := If[FailureQ[worker], $Failed, pyRun[worker, expr, Null, Function[result, Message[PySubmit::failure, result]]]]

PyEvaluate = PyFetch;
PyEvaluateAsync = PyFetchAsync;

PyFetchAsync[expr_] := If[FailureQ[worker], $Failed, With[{p = Promise[]},
    pyRun[worker, expr, Function[result, p["Resolve", result]], Function[result, p["Resolve", Message[PySubmit::failure, If[Head[result]===Failure, result["Message"], result]]; $Failed]]];
    p
]]

PyFetch[expr_] := If[FailureQ[worker], $Failed, WaitAll[PyFetchAsync[expr], 9999999]];

(* rebuild autocomplete *)
Internal`Kernel`RefreshAutocomplete[];

End[]

EndPackage[]



