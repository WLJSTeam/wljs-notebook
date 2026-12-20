BeginPackage["CoffeeLiqueur`Extensions`PyCells`"];

PySubmit::usage = "PySubmit[expr] submits expr to the notebook's Python session for evaluation"

PyFetch::usage = "alias for PyEvaluate";
PyFetchAsync::usage = "alias for PyEvaluateAsync";

PyEvaluate::usage = "PyEvaluate[expr] evaluates expr in the notebook's Python session and returns the result";
PyEvaluateAsync::usage = "PyEvaluateAsync[expr] evaluates expr in the notebook's Python session and returns Promise";

Begin["`Private`"]

PySubmit::noactive = "No active Py session. Evaluate a .py cell first.";
Do[With[{c=c},
    c[_, OptionsPattern[]] := (Message[PySubmit::noactive]; ClearAll[c]; $Failed)
], {c, {PySubmit, PyFetch, PyFetchAsync, PyEvaluate, PyEvaluateAsync}}];


End[]

EndPackage[]
