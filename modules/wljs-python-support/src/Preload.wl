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
$lastId;
startWorker := (worker = pyLaunch["OnCrash" -> onCrash]) /; FailureQ[worker];

onCrash[msg_] := With[{},
    EchoLabel["Warning"]["Python worker crashed. Please, reevaluate .py cells to resume"];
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

wrap[str_String] := "<div class=\"text-sm\" style=\"font-family: 'Hasklig', monospace; font-size: medium; padding-left: 0.1rem; padding-bottom: 0.15rem;\">"<>str<>"</div>"

finishedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap[toString[data]], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]

failedQ[t_, hash_][data_] := With[{},
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> wrap["<pre style=\"margin: 0; font: inherit; white-space: pre; overflow-x: auto;\">⚠️ "<>toString[data]<>"</pre>"], "Meta" -> Sequence["Display"->"html", "Hash"->hash] |> ];
    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
]


Internal`Kernel`PyEvaluator`Interrupt[] := pyInterrupt[worker, $lastId];

Internal`Kernel`PyEvaluator = Function[t,  With[{hash = CreateUUID[]},
        Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
            If[FailureQ[startWorker],
                failedQ[t, hash]["Failed to start python interpreter. See messages"];
                Return[];
            ];

            $lastId = pyExec[worker, t["Data"], finishedQ[t, hash], failedQ[t, hash], "WorkingDirectory" -> Directory[], "OnNewSymbols" -> Function[names, 
                Map[Function[name,
                    If[Length[Names[name]] == 0,
                        With[{s = Symbol[name]},
                            s::usage = "Python's defined symbol"
                        ];
                    ];
                ], names];
            ]];
        ];
    ]
];

PySubmit::failure = "``";

PySubmit[expr_] := If[FailureQ[worker], $Failed, $lastId = pyRun[worker, expr, Null, Function[result, Message[PySubmit::failure, result]]]]

PyEvaluate = PyFetch;
PyEvaluateAsync = PyFetchAsync;

PyFetchAsync[expr_] := If[FailureQ[worker], $Failed, With[{p = Promise[]},
    $lastId = pyRun[worker, expr, Function[result, p["Resolve", result]], Function[result, p["Resolve", Message[PySubmit::failure, If[Head[result]===Failure, result["Message"], result]]; $Failed]]];
    p
]]

PyFetch[expr_] := If[FailureQ[worker], $Failed, WaitAll[PyFetchAsync[expr], 9999999]];

(* rebuild autocomplete *)
Internal`Kernel`RefreshAutocomplete[];

End[]

EndPackage[]



