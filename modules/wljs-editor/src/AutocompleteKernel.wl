BeginPackage["CoffeeLiqueur`Extensions`Autocomplete`", {
    "CoffeeLiqueur`WebUSocketHandler`",
    "CoffeeLiqueur`WLJS`Tools`","CoffeeLiqueur`WLJS`Transport`",
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`Misc`Async`",
    "CoffeeLiqueur`Extensions`Notifications`"
}];



Begin["`Private`"];

UIAutocompleteExtend;

definitions = {};
clients = {};

shareDefinitions[cli_, set_List] := With[{
    data = set
},
    If[FailureQ @ WLJSTransportSend[UIAutocompleteExtend[data], cli ], clients = clients /. {cli -> Nothing}];
]

information[x_, "Usage"] := ToExpression[x, InputForm, Function[sym, MessageName[sym, "usage"], HoldFirst]]

EventHandler["autocomplete", {
    "Connect" -> Function[Null,
        With[{client = $CurrentWebSocket},
  

            clients = Append[clients, client];
            
            (* just to populate *)
            CoffeeLiqueur`Extensions`Communication`Internal`$lastClient = client;
            
            If[Internal`Kernel`Type =!= "LocalKernel", Echo["[wljs-editor/AutocompleteKernel] Error. Autocomplete package can only for on LocalKernel. MasterKernel is not allowed!"]; EventRemove["autocomplete"]; Return[$Failed]; ];

            With[{s = EchoLabel["Spinner"]["Reindexing symbols"]},
                BuildVocabular;
                Delete[s];
            ];
 
            If[Length[definitions] != 0,
                
                shareDefinitions[client, definitions];
            ];
        ]     
    ]
}];

extend[set_] := shareDefinitions[#, set] &/@ clients;

(* a bug with a first defined symbol $InterfaceEnvironment that causes shutdown (BUT THIS IS A STRING!!!). No idea why *)
skip = -1;

blacklist = {"CodeParser`", "CoffeeLiqueur`Extensions`Autocomplete`","CoffeeLiqueur`CUSockets`EventsExtension`","CoffeeLiqueur`WLJS`Tools`","CoffeeLiqueur`WLJS`Transport`","CoffeeLiqueur`WebUSocketHandler`","CoffeeLiqueur`TCPUServer`","CoffeeLiqueur`UInternal`","CoffeeLiqueur`CUSockets`","HighlightingCompatibility`","System`","Global`", "Parallel`Developer`", "CUDACompileTools`", "Wolfram`Chatbook`"};

BuildVocabularAsync := With[{},
    BuildVocabularAsync = Null;
    SessionSubmit[BuildVocabular];
]

currentContextPath = $ContextPath;
getNames[pattern_] := Select[Names[pattern], FreeQ[Attributes[#], Temporary]&]

contextAliases = {};

ToFormattedString[expr_] := StringReplace[ToString[expr], "\n"->"<br/>"];

BuildVocabular := With[{},
    BuildVocabular = Null;
 
    If[Internal`Kernel`Type =!= "LocalKernel", Echo["[wljs-editor/AutocompleteKernel] Error. Autocomplete package can only for on LocalKernel. MasterKernel is not allowed!"]; Return[$Failed]; ];
    
    (* Echo["Buildind vocabular for autocomplete..."]; *)
    With[{r = Flatten[( ((*Echo[#]; *){#, ToFormattedString@information[#, "Usage"]}) &/@ Names[#<>"*"] ) &/@ Complement[$ContextPath, blacklist], 1]},
        definitions = Join[definitions, r] // DeleteDuplicates;
    ];

    currentContextPath = $ContextPath;
    contextAliases = Keys[$ContextAliases];

    Internal`AddHandler["GetFileEvent",
        If[checkContext[#], 
            If[TrueQ[Internal`Kernel`AutocompleteRescan], reBuildVocabulary];
        ]&
    ];
]

checkContext[HoldComplete[s_String, Identity, Last]] := checkContext[s]
checkContext[s_String] := StringTake[s, -1] == "`"
checkContext[_] := False

timer = Null;
lastTime = AbsoluteTime[];

Internal`Kernel`RefreshAutocomplete[] := reBuildVocabulary;

reBuildVocabulary := With[{},
    lastTime = AbsoluteTime[];

    If[timer === Null,
        timer = SetInterval[With[{now = AbsoluteTime[]},
            If[now - lastTime > 4,
                TaskRemove[timer];

                With[{
                    contexts = Complement[$ContextPath, currentContextPath],
                    aliases = Complement[Keys[$ContextAliases], contextAliases]
                }, 
                    currentContextPath = $ContextPath;

                    If[Length[aliases] > 0,
                     Module[{old = definitions, spinner = EchoLabel["Spinner"][  "Rebuilding aliases"]},

                            With[{r = Flatten[Function[f, {f, ToFormattedString@information[f, "Usage"]}] /@ StringReplace[getNames[#<>"*"], $ContextAliases[#]->#] &/@ Take[$ContextAliases//Keys ,-1], 1]},
                            definitions = Join[definitions, r] // DeleteDuplicates;
                        ];



                        extend[Complement[definitions, old] ];
                        spinner["Cancel"];
                        timer = Null;
                     ];
                    ];
                    
                    If[Length[contexts] > 0, 
                        Module[{old = definitions, spinner = EchoLabel["Spinner"]["Rebuilding vocabulary"]},

                            With[{r = Flatten[( ((*Echo[#]; *){#, ToFormattedString@information[#, "Usage"]}) &/@ getNames[#<>"*"] ) &/@ Complement[contexts, blacklist], 1]},
                                definitions = Join[definitions, r] // DeleteDuplicates;
                            ];



                            extend[Complement[definitions, old] ];
                            spinner["Cancel"];
                            timer = Null;
                        ];
                    ,
                        timer = Null;
                    ];

                ];


            ]
        ], 1000];
    ]
]

globalNames;
scanGlobalNames;

(* Never use $NewSymbol, it switches the context and slows down the evaluation!!! *)

makeUsage[symbolName_String] := If[StringContainsQ[(WordCharacter|DigitCharacter)..~~"`"][symbolName], "User's defined symbol", symbolName]
makeUsage[_] := "User's defined symbol";

StartTracking := (
    StartTracking = Null;
    globalNames = getNames["Global`*"];
    
    scanGlobalNames[] := Module[{current, added},
        If[Length[clients] == 0, Return[]];
        current = getNames["Global`*"];
        added = Complement[current, globalNames];
        globalNames = current;
    
        If[added =!= {},
            With[{
                new = {#, makeUsage[information[#, "Usage"]]} & /@ added
            },
                definitions = DeleteDuplicates@Join[definitions, new];
                extend[new];
            ];
        ];
    ];
    
    SetInterval[scanGlobalNames[], 4000];
)

End[]

EndPackage[]



