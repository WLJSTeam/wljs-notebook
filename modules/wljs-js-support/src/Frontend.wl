BeginPackage["CoffeeLiqueur`Extensions`JSCells`", {
    "CoffeeLiqueur`Notebook`Transactions`",
    "CoffeeLiqueur`Misc`Events`"
}]


Begin["`Internal`"]

Needs["CoffeeLiqueur`Notebook`Cells`" -> "cell`"];
Needs["CoffeeLiqueur`Notebook`" -> "nb`"];

Needs["CoffeeLiqueur`Notebook`Evaluator`" -> "StandardEvaluator`"];
Needs["CoffeeLiqueur`Notebook`Kernel`" -> "GenericKernel`"];


JSQ[t_Transaction] := (StringMatchQ[t["Data"], ".js\n"~~___] )

evaluator  = StandardEvaluator`StandardEvaluator["Name" -> "JS Evaluator", "InitKernel" -> init, "Pattern" -> (_?JSQ), "Priority"->(3)];

StandardEvaluator`ReadyQ[evaluator, k_] := (
    If[! TrueQ[k["ReadyQ"] ] || ! TrueQ[k["ContainerReadyQ"] ],
        EventFire[t, "Error", "Kernel is not ready"];
        Print[evaluator, "Kernel is not ready"];
        False
    ,
        GenericKernel`Send[k, 
                Notebook`Kernel`JSEvaluator = Function[t, 
                    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Result", <|"Data" -> t["Data"], "Meta" -> Sequence["Display"->"js"] |> ];
                    EventFire[Internal`Kernel`RemoteEvent[ t["Hash"] ], "Finished", True];
                ];

                (* populate autocomplete with symbols defined on JS side *)
                EventHandler["_jsKernelSymbols_populate", Function[list,
                 If[Length[Names[#]]==0,
                  With[{s = Symbol[#]},
                    s::usage = "Frontend's defined symbol"
                  ];
                 ]&/@list;
                ]];
                
        , "Once"->True];

        True
    ]
);



StandardEvaluator`EvaluateTransaction[evaluator, k_, t_] := Module[{list},
    t["Evaluator"] = Notebook`Kernel`JSEvaluator;
    t["Data"] = StringDrop[t["Data"], 4];

    Print[evaluator, "Kernel`SubmitTransaction!"];
    GenericKernel`SubmitTransaction[k, t];    
];  

init[k_] := Module[{},
    Print["Kernel init..."];
    
]


MJSQ[t_Transaction] := (StringMatchQ[t["Data"], ".mjs\n"~~___] )

mjs  = StandardEvaluator`StandardEvaluator["Name" -> "MJS Evaluator", "InitKernel" -> (#&), "Pattern" -> (_?MJSQ), "Priority"->(3)];

StandardEvaluator`ReadyQ[mjs, k_] := (True)

SystemShellRun[exec : {___String}, opts : OptionsPattern[]] := 
 SystemShellRun[StringRiffle[exec, " "], All, opts]
 
SystemShellRun[exec_String, opts : OptionsPattern[]] := 
 SystemShellRun[exec, All, opts]
 
SystemShellRun[exec_String, prop : _String | All, 
  opts : OptionsPattern[]] := 
 RunProcess[{$SystemShell, 
   If[StringContainsQ[$OperatingSystem, "Windows"], "/c", "-c"], exec}, 
  prop, opts]
 
SystemShellRun[exec_String, props_List, opts : OptionsPattern[]] := 
 With[{run = SystemShellRun[exec, All, opts]}, 
  run[[props]] /; AssociationQ[run]]
 
Options[SystemShellRun] = {ProcessEnvironment -> Inherited, 
  ProcessDirectory -> Inherited}

processEnv = Inherited;
If[$OperatingSystem === "MacOSX", processEnv = <|"PATH"->Import["!source ~/.bash_profile; echo $PATH", "Text"]|>];

processError[result_, fallback_] := If[AssociationQ[result] && StringQ[result["StandardError"]] &&
    StringLength[StringTrim[result["StandardError"]]] > 0, result["StandardError"], fallback];

checkPackageJSON[path_] := Module[{jsonPath = FileNameJoin[{path, "package.json"}], command, result},
    command = If[FileExistsQ[jsonPath],
        If[StringContainsQ[Import[jsonPath, "Text"], "esbuild"], Return[True]];
        "npm i esbuild",
        "npm i esbuild --prefix ."
    ];
    result = SystemShellRun[command, ProcessDirectory -> path, ProcessEnvironment -> processEnv];
    If[!AssociationQ[result] || result["ExitCode"] =!= 0,
        Return[processError[result, "Could not run npm to install esbuild."]]
    ];
    If[FileExistsQ[jsonPath], True, "Failed to create package.json"]
];

buildESM[path_, source_] := With[{executable = FileNameJoin[If[$OperatingSystem === "Windows",
    {path, "node_modules", "@esbuild", "win32-x64", "esbuild.exe"},
    {path, "node_modules", "esbuild", "bin", "esbuild"}
]]},
    Quiet[RunProcess[{executable, "--bundle", "--format=esm", "--define:this=g0this"}, All, source,
        ProcessDirectory -> path, ProcessEnvironment -> processEnv]]
];

(* Probe only on a tool startup or installation failure, using the build environment. *)
missingTool[path_, tools_] := SelectFirst[tools, Function[tool,
    Quiet[SystemShellRun[tool <> " --version", "ExitCode", ProcessDirectory -> path,
        ProcessEnvironment -> processEnv]] =!= 0
], None];

mjsFailure[t_, message_String, status_String, tool_:None] := With[{
    escaped = StringReplace[message, {"&" -> "&amp;", "<" -> "&lt;", ">" -> "&gt;"}],
    link = If[tool === None, "", If[tool === "node", "Node.js", "npm"] <>
        " is unavailable. <a class=\"underline\" style=\"text-decoration: underline;\" href=\"https://nodejs.org/en/download\" target=\"_blank\" rel=\"noopener noreferrer\">Download Node.js</a><br>Restart WLJS Notebook after installation to use .mjs cells."]
},
    EventFire[t, "Result", <|"Data" -> "<div style=\"font-size: small;\"><pre style=\"font-size: inherit; white-space: pre-wrap;\">⚠️ " <> escaped <> "</pre>" <> link <> "</div>",
        "Meta" -> Sequence["Display" -> "html"]|>];
    EventFire[t, "Error", Switch[tool, "node", "Node.js is unavailable", "npm", "npm is unavailable", _, status]];
];

StandardEvaluator`EvaluateTransaction[mjs, k_, t_] := Module[{refCell, path, check, result, tool},
    t["Data"] = StringTrim[StringDrop[t["Data"], 5]];
    If[!MemberQ[t["Properties"], "EvaluationContext"],
        Return[mjsFailure[t, "EvaluationContext is missing", "MJS evaluation context is missing"]]
    ];
    refCell = cell`HashMap[t["EvaluationContext"]["Ref"]];
    If[!MatchQ[refCell, _cell`CellObj], Return[mjsFailure[t, "Reference cell not found", "Reference cell not found"]]];

    path = refCell["Notebook"]["Path"];
    If[!DirectoryQ[path], path = DirectoryName[path]];
    check = checkPackageJSON[path];
    If[check =!= True, Return[mjsFailure[t, check, "MJS dependency setup failed", missingTool[path, {"node", "npm"}]]]];

    result = buildESM[path, t["Data"]];
    If[AssociationQ[result] && result["ExitCode"] === 0,
        EventFire[t, "Result", <|"Data" -> result["StandardOutput"], "Meta" -> Sequence["Display" -> "mjs"]|>];
        EventFire[t, "Finished", True],
        tool = If[!AssociationQ[result] || MemberQ[{126, 127, 9009}, result["ExitCode"]],
            missingTool[path, {"node", "npm"}], None];
        mjsFailure[t, StringTake[processError[result, "Could not start esbuild in the notebook directory."], UpTo[1000]], "MJS build failed", tool]
    ]
];


End[]

EndPackage[]
