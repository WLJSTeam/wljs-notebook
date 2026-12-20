BeginPackage["CoffeeLiqueur`Extensions`CCells`"];

CSubmit::usage = "CSubmit[expr] submits expr to the notebook's C session for evaluation"

CFetch::usage = "alias for CEvaluate";
CFetchAsync::usage = "alias for CEvaluateAsync";

CEvaluate::usage = "CEvaluate[expr] evaluates expr in the notebook's C session and returns the result";
CEvaluateAsync::usage = "CEvaluateAsync[expr] evaluates expr in the notebook's C session and returns Promise";

Begin["`Private`"]

CSubmit::noactive = "No active C worker. Evaluate a .c cell first.";
Do[With[{c=c},
    c[_, OptionsPattern[]] := (Message[CSubmit::noactive]; ClearAll[c]; $Failed)
], {c, {CSubmit, CFetch, CFetchAsync, CEvaluate, CEvaluateAsync}}];


End[]

EndPackage[]
