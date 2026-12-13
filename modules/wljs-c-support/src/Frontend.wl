BeginPackage["CoffeeLiqueur`Extensions`CCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`"
}]


Needs["CoffeeLiqueur`Notebook`Cells`" -> "cell`"];
Needs["CoffeeLiqueur`Notebook`" -> "nb`"];

Begin["`Internal`"]

Needs["CoffeeLiqueur`Notebook`Kernel`" -> "GenericKernel`"];
Needs["CoffeeLiqueur`Notebook`Evaluator`" -> "StandardEvaluator`"];


Q[t_Transaction] := ( StringMatchQ[t["Data"], ".c"~~___] )

rootFolder = $InputFileName // DirectoryName;

evaluator  = StandardEvaluator`StandardEvaluator["Name" -> "WXFC Evaluator", "InitKernel" -> init, "Pattern" -> (_?Q), "Priority"->(9)];

    StandardEvaluator`ReadyQ[evaluator, k_] := (
        If[! TrueQ[k["ReadyQ"] ] || ! TrueQ[k["ContainerReadyQ"] ],
            EventFire[k, "Error", "Kernel is not ready"];
            Print[evaluator, "Kernel is not ready"];
            False
        ,
         (* load kernels stuff. i.e. do it on demand, otherwise it takes too long on the startup *)
         With[{p = Import[FileNameJoin[{rootFolder, "Preload.wl"}], "String"] // Once},
            Module[{},

                GenericKernel`Send[k,   ImportString[p, "WL"]; , "Once"->True];
            ];
         ];


            True
        ]
    );

StandardEvaluator`EvaluateTransaction[evaluator, k_, t_] := Module[{list},
    t["Evaluator"] = Internal`Kernel`CEvaluator;
    t["Data"] = StringDrop[t["Data"], 3];

    Print[evaluator, "GenericKernel`SubmitTransaction!"];
    GenericKernel`SubmitTransaction[k, t];    
];  

StandardEvaluator`TerminateTransactions[evaluator, k_] := With[{},
    Echo["[CWorker] Interrupt C kernel (sent to WL kernel)"];
    GenericKernel`Send[k, Internal`Kernel`CEvaluator`Interrupt[]];
]

init[k_] := Module[{},
    Print["nothing to do..."];
]




End[]

EndPackage[]