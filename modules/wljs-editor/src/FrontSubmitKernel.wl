

BeginPackage["CoffeeLiqueur`Extensions`Communication`", {
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`WLJS`Tools`","CoffeeLiqueur`WLJS`Transport`"
}]

(*Offload::usage = "Offload[exp] to keep it from evaluation on Kernel"*)

FrontSubmit::usage = "FrontSubmit[expr] submits expr for evaluation on frontend"
CurrentWindow::usage = "CurrentWindow[] gets current window representation"

FrontFetch::usage = "alias for FrontEvaluate"
FrontFetchAsync::usage = "alias for FrontEvaluateAsync"

FrontEvaluate::usage = "FrontEvaluate[expr] evaluates expr on the frontend and returns the result";
FrontEvaluateAsync::usage = "FrontEvaluateAsync[expr] evaluates expr on the frontend and returns Promise";

FrontInstanceGroup::usage = "FrontInstanceGroup[] a constructor for a frontend instance group wrapper"
FrontInstanceReference::usage = "FrontInstanceReference[] a constructor to make a pointer to a frontend instance"

FrontInstanceGroupRemove::usage = "Removes FrontInstanceGroup similar to Delete"

WindowObj::usage = "Represenation of a current window"

Begin["`Private`"]

FSAsk;

CoffeeLiqueur`Extensions`Communication`Internal`$lastClient;

CurrentWindow[] := WindowObj[<|"Socket" -> If[AssociationQ[System`$EvaluationContext], 
    System`$EvaluationContext["KernelWebSocket"], 
    If[Head[$CurrentWebSocket] === Symbol, 
        CoffeeLiqueur`Extensions`Communication`Internal`$lastClient, 
        CoffeeLiqueur`Extensions`Communication`Internal`$lastClient = $CurrentWebSocket
    ] 
] |>]

WindowObj[data_][key_String] := data[key]


FrontInstanceReference[] := With[{uid = CreateUUID[] // Hash},
    FrontInstanceReference[uid]
]

FrontInstanceReference /: MakeBoxes[f: FrontInstanceReference[uid_], StandardForm] := Module[{above, below},
        above = { 
          {BoxForm`SummaryItem[{"Ref: ", uid}]}
        };

        BoxForm`ArrangeSummaryBox[
           FrontInstanceReference, (* head *)
           f,      (* interpretation *)
           None,     (* icon, use None if not needed *)
           (* above and below must be in a format suitable for Grid or Column *)
           above,    (* always shown content *)
           Null (* expandable content. Currently not supported!*)
        ]
    ];

FrontInstanceGroup::nonexists = "Frontend instance group `` does not exist on the frontend"
FrontInstanceGroup[] := With[{uid = Hash @ CreateUUID[]},
    FrontInstanceGroup[uid]
]

FrontInstanceGroup[uid_][payload_] := FrontInstanceGroup[uid, payload]

groupRemove;

FrontInstanceGroup /: Delete[FrontInstanceGroup[uid_, ___] ] := With[{},
    With[{cli = CurrentWindow[]["Socket"]},
        WLJSTransportSend[groupRemove[uid], cli ]
    ]
]

groupRemoveAll;

FrontInstanceGroup /: Delete[list__FrontInstanceGroup ] := With[{l = List[list]},
    With[{cli = CurrentWindow[]["Socket"], uids = l[[All,1]]},
            WLJSTransportSend[groupRemoveAll[uids], cli ]
    ]
]

FrontInstanceGroupRemove[FrontInstanceGroup[uid_, ___], OptionsPattern[] ] := With[{},
    With[{cli = OptionValue["Window"]["Socket"]},
        WLJSTransportSend[groupRemove[uid], cli ]
    ]
]

FrontInstanceGroupRemove[list__FrontInstanceGroup, OptionsPattern[] ] := With[{l = List[list]},
    With[{cli = OptionValue["Window"]["Socket"], uids = l[[All,1]]},
            WLJSTransportSend[groupRemoveAll[uids], cli ]
    ]
]

FrontInstanceGroupRemove[list_List, OptionsPattern[] ] := With[{l = list},
    With[{cli = OptionValue["Window"]["Socket"], uids = l[[All,1]]},
            WLJSTransportSend[groupRemoveAll[uids], cli ]
    ]
]

Options[FrontInstanceGroupRemove] = {"Window" :> CurrentWindow[] }


FrontInstanceGroup /: MakeBoxes[f: FrontInstanceGroup[uid_], StandardForm] := Module[{above, below},
        above = { 
          {BoxForm`SummaryItem[{"State: ", "Empty"}]}
        };

        BoxForm`ArrangeSummaryBox[
           FrontInstanceGroup, (* head *)
           f,      (* interpretation *)
           None,     (* icon, use None if not needed *)
           (* above and below must be in a format suitable for Grid or Column *)
           None,    (* always shown content *)
           Null (* expandable content. Currently not supported!*)
        ]
    ]; 


exec;

FrontFetchAsync[expr_, OptionsPattern[] ] := With[{cli = OptionValue["Window"]["Socket"],  event = CreateUUID[], promise = Promise[]},
    EventHandler[event, Function[result,
        EventRemove[event];

        If[FailureQ[result],
            EventFire[promise, "Reject", result]
        ,
            EventFire[promise, "Resolve", result]
        ]
    ] ];

    If[FailureQ[WLJSTransportSend[FSAsk[expr, event], cli]],
        EventFire[promise, "Reject", $Failed]
    ];

    promise
]

FrontFetchAsync[expr_, FrontInstanceReference[m_], opts___] := FrontFetchAsync[exec[expr, m], opts]

FrontFetch[expr_, rest___] := WaitAll[FrontFetchAsync[expr, rest], 60]

Options[FrontFetch] = {"Window" :> CurrentWindow[]};
Options[FrontFetchAsync] = {"Window" :> CurrentWindow[]};

FrontEvaluate = FrontFetch;
FrontEvaluateAsync = FrontFetchAsync;

FrontSubmit[expr_String, opts: OptionsPattern[] ] := FrontSubmit[execJS[expr], opts ] 
FrontSubmit[expr_, OptionsPattern[] ] := With[{win = OptionValue["Window"]},
    If[Head[win] =!= WindowObj,     
        $Failed
    ,
        
        If[FailureQ[WLJSTransportSend[expr, win["Socket"] ] ], $Failed,
            CoffeeLiqueur`Extensions`Communication`Internal`$lastClient = win["Socket"];
            Null
        ]          
    ]
]


FrontSubmit[expr_, FrontInstanceReference[m_], opts___] := FrontSubmit[exec[expr, m], opts]


Options[FrontSubmit] = {"Window" :> CurrentWindow[], "Tracking" -> False}

End[]
EndPackage[]