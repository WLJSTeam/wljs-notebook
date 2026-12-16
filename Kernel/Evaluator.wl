BeginPackage["CoffeeLiqueur`Notebook`Evaluator`", {"CoffeeLiqueur`UObjects`", "CoffeeLiqueur`Misc`Events`", "CoffeeLiqueur`Notebook`Transactions`"}]

(*
    Abstraction of evaluator objects
    
    This package initializes a container for various evaluators connecting single evaluation kernel and multiple abstract evaluators as well as patches signals (abortiong) between them.
*)

StandardEvaluator::usage = "StandardEvaluator[opts__] creates a basic Evaluator"
EvaluateTransaction;
TerminateTransactions;

ReadyQ;
Container::usage = "a static construction used for combinning StaticEvaluators and Kernels"
InitializedContainer;

Begin["`Private`"]

Needs["CoffeeLiqueur`Notebook`Kernel`" -> "GenericKernel`"];

init[o_] := With[{uid = CreateUUID[]},
    If[!ListQ[eList], eList = {}];
    eList = SortBy[Append[eList, o], #["Priority"]&];
    Echo["[Kernel/Evaluator] Registered a new evaluator."];
    o
];

CreateUType[StandardEvaluator, init, {"Priority"->Infinity, "InitKernel"->Identity, "Pattern"->(_), "Name"->"Untitled Static Evaluator"}]

(* static structure with a single instance or??? *)
Container[k_(*Kernel*)] := Module[{},
    (* perform initial tuning of a Kernel *)
    #["InitKernel"][k] &/@ eList;
    InitializedContainer[k]
]

InitializedContainer[k_]["Kernel"] := k;

InitializedContainer[k_(*Kernel*)][t_Transaction] := InitializedContainer[k][t, <||>]
InitializedContainer[k_(*Kernel*)][t_Transaction, context_Association] := Module[{evaluator, state},
    Print["Standard Eval"];

    t["EvaluationContext"] = context;
    evaluator = t /. Flatten[{#["Pattern"] -> #} &/@ eList]; (* apply patterns like t /. {_ -> evaluator 1, _?watever -> evaluator 2} *)

    state = (ReadyQ[evaluator, k]);
    If[!TrueQ[state], EventFire[t, "Error", state]; Return[t] ];

    EvaluateTransaction[evaluator, k, t];
    t 
]


TerminateTransactions[evaluator_, token_, kernel_, notebook_] := TerminateTransactions[evaluator, token];

InitializedContainer[k_(*Kernel*)][$Aborted, notebook_:Automatic] := Module[{diposableToken},
    Print["Termination Eval"];
    diposableToken = Function[Null,
        Echo["[Kernel/Evaluator] Aborting Kernel"];
        If[k["State"] === "Initialized", GenericKernel`AbortEvaluation[k] ];
        diposableToken = Null;
    ];

    TerminateTransactions[#, diposableToken, k, notebook] &/@ Flatten[eList];
    ClearAll[diposableToken];
]

StandardEvaluator /: ReadyQ[StandardEvaluator[o_(*Kernel*)] ] := True

StandardEvaluator /: Print[evaluator_StandardEvaluator, msg_] := Echo[StringJoin["[Kernel/Evaluator] ", evaluator["Name"], " >> ", ToString[msg]]]
StandardEvaluator /: Print[evaluator_StandardEvaluator, msg_, args__] := Echo[StringJoin["[Kernel/Evaluator] ", evaluator["Name"], " >> ", StringTemplate[msg // ToString][args]]]


End[]
EndPackage[]
