BeginPackage["CoffeeLiqueur`Extensions`WLXCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`Extensions`FrontendObject`",
    "CoffeeLiqueur`Extensions`Communication`"
}];


Begin["`Private`"]

Needs["CoffeeLiqueur`Notebook`Kernel`" -> "GenericKernel`"];

CoffeeLiqueur`Extensions`WLXCells`Private`dispose;

Internal`Kernel`WLXEvaluator = Function[t,  With[{hash = CreateUUID[]},
        Block[{System`$EvaluationContext = Join[t["EvaluationContext"], <|"ResultCellHash" -> hash|>]},
            With[{result = ProcessString[t["Data"], "Localize"->False]  // ReleaseHold},
                With[{string = If[ListQ[result], StringRiffle[Map[ToString, Select[result, (# =!= Null)&]], ""], ToString[result] ]},
                    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> string, "Meta" -> Sequence["Display"->"wlx", "Hash"->hash] |> ];
                    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
                ];
            ];
        ];
    ]
];



System`WLXForm;

(* fix for Symja backend *)
If[Internal`SymjaQ, ToBoxes[expr_, WLXForm] := MakeBoxes[expr, WLXForm]];

(* convert explicitly to WLX form string *)
WLXForm[expr_ ] := StringTrim[ToStringRiffle[ ToBoxes[expr, WLXForm] ] ]

(*CoffeeLiqueur`WLX`Private`IdentityTransform[EventObject[assoc_]] := If[KeyExistsQ[assoc, "View"], CreateFrontEndObject[ assoc["View"]], EventObject[assoc] ]*)
EventObject /: MakeBoxes[EventObject[assoc_], WLXForm] := If[KeyExistsQ[assoc, "View"],
    With[{o = CreateFrontEndObject[assoc["View"]]},
        MakeBoxes[o, WLXForm]
    ]
,
    EventObject[assoc]
]

Unprotect[PageBreakAbove]
Unprotect[PageBreakBelow]

PageBreakAbove /: MakeBoxes[PageBreakAbove, WLXForm] := "<div class=\"print:breakabove\"> </div>"
PageBreakBelow /: MakeBoxes[PageBreakBelow, WLXForm] := "<div class=\"print:breakbelow\"> </div>"



CoffeeLiqueur`WLX`Private`IdentityTransform[x_] := ToBoxes[x , WLXForm]

(* supply context in WLX for symbols too *)
(* this allows easier frontend symbol generation in isolated contexts *)
(* then the context won't be stripped upon transformation *)
(* it is not done globally for the whole WLX transformer (master kernel) to avoid conflicts with legacy frontend code *)
(* [TODO]: Move me to Packages/WLX *)
WLXForm /: MakeBoxes[s_Symbol, WLXForm] := If[Context[s] == "Global`" || Context[s] == "System`", SymbolName[s], Context[s]<>SymbolName[s]]

(* convert directly to strings *)
FrontEndExecutable /: MakeBoxes[f_FrontEndExecutable, WLXForm] := ToString[f]

End[]

EndPackage[]



