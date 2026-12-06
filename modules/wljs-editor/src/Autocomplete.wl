BeginPackage["CoffeeLiqueur`Extensions`Autocomplete`", {
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`", 
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`WLX`WebUI`", 
    "CoffeeLiqueur`WLJS`Tools`","CoffeeLiqueur`WLJS`Transport`",    
    "CoffeeLiqueur`HTTPUHandler`",
    "CoffeeLiqueur`HTTPUHandler`Extensions`",
    "CoffeeLiqueur`UInternal`",
    "CoffeeLiqueur`UObjects`"
}]


Begin["`Private`"]

Needs["CoffeeLiqueur`Notebook`Cells`" -> "cell`"];
Needs["CoffeeLiqueur`Notebook`" -> "nb`"];

Needs["CoffeeLiqueur`Notebook`Kernel`" -> "GenericKernel`"];
Needs["CoffeeLiqueur`Notebook`AppExtensions`" -> "AppExtensions`"];



rootDir = $InputFileName // DirectoryName // ParentDirectory;

defaults = Get[
    FileNameJoin[{rootDir, "src", "AutocompleteDefaults.wl"}],
    CharacterEncoding -> "UTF-8"
];

testEndpoint[path_] := With[{}, 
    Echo["[Autocomplete] testing endpoint: ", ToString[path]]; 
    With[{test = Import[path, "Text", TimeConstraint->10]},
        TrueQ[StringContainsQ[test, "# Map"]]
    ]
];

endpoint := endpoint = SelectFirst[{
    "https://wljs.io/llms-full.txt",
    FileNameJoin[{rootDir, "dist", "llm.txt"}]
}, testEndpoint];

EventHandler[AppExtensions`AppEvents// EventClone, {
    "Autocomplete:llm.txt" -> Function[Null,
        Echo["[Autocomplete] using endpoint: ", ToString[endpoint]];
        endpoint
    ]
}];

(* Filter symbols for older versions of WL or different backend *)

toRemove = Complement[Select[defaults, Function[x, !TrueQ[x["preserve"]]]][[All, "label"]], Names["System`*"]];

defaults = Map[Function[item,
    If[MemberQ[toRemove, item["label"]],
        Nothing
    ,
        item
    ]
], defaults];


EventHandler[AppExtensions`AppEvents// EventClone, {
    "Loader:NewNotebook" ->  (Once[ attachListeners[#] ] &),
    "Loader:LoadNotebook" -> (Once[ attachListeners[#] ] &)
}];


GetDefaults := With[{},
    <|"hash" -> Hash[defaults], "data" -> defaults|>
]

UIAutocompleteConnect; (* private frontend symbol *)

attachListeners[notebook_nb`NotebookObj] := With[{},
    Echo["[wljs-editor/Autocomplete] Attaching extension event listeners to the notebook."];
    EventHandler[notebook // EventClone, {
        "OnWebSocketConnected" -> Function[payload,
            GenericKernel`Send[notebook["Evaluator"]["Kernel"], Unevaluated[
                CoffeeLiqueur`Extensions`Autocomplete`Private`StartTracking;
                CoffeeLiqueur`Extensions`Autocomplete`Private`BuildVocabularAsync;
            ], "Once"->True];
         

            WebUISubmit[UIAutocompleteConnect[Hash[defaults] ], payload["Client"] ];
        ]
    }]; 
]


makeURL[name_] := With[{},
        "https://wljs.io/search?q="<>URLEncode[StringTrim[name] ]
]

DocWindowHashMap = <||>;
initWindow[o_] := With[{uid = CreateUUID[]},
    o["UId"] = uid;
    DocWindowHashMap[uid] = o;
    o
];

CreateUType[DocWindow, initWindow, {}];

DocWindow /: DeleteObject[d_DocWindow] := With[{uid = d["UId"]},
    DocWindowHashMap[uid] = .;
    Delete[d];
]

findDocWindow[cli_] := SelectFirst[Values[DocWindowHashMap], Function[d, d["AssociatedSocket"] === cli] ];

EventHandler["autocompleteFindDoc", Function[label, With[{cli = $CurrentWebSocket}, {w = findDocWindow[cli]},
    If[MissingQ[w],
        With[{doc = DocWindow["Label"->label, "URL"->makeURL[label], "AssociatedSocket"->cli]},
            WebUILocation["/docFind/"<>doc["UId"], cli, "Target"->_];
        ];
    ,
        w["URL"] = makeURL[label];
        w["Refresh"][];
    ]
] ] ];

docsWindow = ImportComponent[FileNameJoin[{rootDir, "templates", "Docs.wlx"}] ];

With[{http = AppExtensions`HTTPUHandler},
    http["MessageHandler", "DocsFinder"] = AssocUMatchQ[<|"Path" -> ("/docFind/"~~___)|>] -> docsWindow;
];


End[]
EndPackage[]
