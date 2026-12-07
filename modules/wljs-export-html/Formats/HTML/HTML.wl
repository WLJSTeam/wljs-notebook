(* Orchestrates static and replayable, self-contained HTML exports. *)

BeginPackage["CoffeeLiqueur`Extensions`ExportImport`HTML`", {
    "CoffeeLiqueur`Misc`Events`",
    "CoffeeLiqueur`Misc`Events`Promise`",
    "CoffeeLiqueur`WLX`",
    "CoffeeLiqueur`Misc`Async`",
    "CoffeeLiqueur`WLX`Importer`",
    "CoffeeLiqueur`WLX`WebUI`", 
    "CoffeeLiqueur`WLJS`Tools`","CoffeeLiqueur`WLJS`Transport`",
    "CoffeeLiqueur`Extensions`Editor`"
}];

Needs["CoffeeLiqueur`ExtensionManager`" -> "WLJSPackages`"];
Needs["CoffeeLiqueur`Notebook`AppExtensions`" -> "AppExtensions`"];
Needs["CoffeeLiqueur`Notebook`Kernel`" -> "GenericKernel`"];

Needs["CoffeeLiqueur`Notebook`Cells`" -> "cell`"];
Needs["CoffeeLiqueur`Notebook`" -> "nb`"];

Needs["CoffeeLiqueur`Extensions`FrontendObject`" -> "fe`"];

folder = $InputFileName // DirectoryName;
rootFolder = folder // ParentDirectory // ParentDirectory;

Needs["CoffeeLiqueur`Extensions`ExportImport`WidgetAPI`" -> "wapi`", FileNameJoin[{rootFolder, "DynamicsTools", "ESP.wl"}] ];

Needs["CoffeeLiqueur`Notebook`Loader`" -> "loader`"];

{saveNotebook, loadNotebook, renameNotebook, cloneNotebook}         = {loader`save, loader`load, loader`rename, loader`clone};


generateHTML     = ImportComponent[FileNameJoin[{folder, "Universal.wlx"}] ];


(* Direct export and import support for notebooks without sampled dynamics. *)
Begin["`Static`"]

export;
check;
decode;

export[outputPath_, notebookOnLine_nb`NotebookObj, path_, name_, ext_, settings_, proto_] := With[{},
    Module[{filename = outputPath},
        If[filename === Null, filename = path];
        If[DirectoryQ[filename], filename = FileNameJoin[{filename, name}] ];
        If[!StringMatchQ[filename, __~~".html"],  filename = filename <> ".html"];
        If[filename === ".html", filename = name<>filename];
        If[DirectoryName[filename] === "", filename = FileNameJoin[{path, filename}] ];
                    Then[generateHTML["MarkdownTransformer"->If[AssociationQ[proto] && KeyExistsQ[proto, "markdownTransformer"], proto["markdownTransformer"], Automatic], "Root"->rootFolder, "Settings"->settings, "DynamicQ"->False, "ExtensionTemplates" -> ext, "Notebook" -> notebookOnLine, "Title"->name], Function[generated,
                        Export[filename, generated // ToStringRiffle, "Text"];
                    ] ];
    ]
]

export[controls_, modals_, messager_, client_, notebookOnLine_nb`NotebookObj, path_, name_, ext_, settings_, proto_, dynamicQ_:False, compressed_:Null] := With[{

},
    With[{

    },
        
        With[{
            p = Promise[]
        },

       EventFire[modals, "SaveDialog", <|
           "Promise"->p,
           "title"->"Export as portable HTML notebook",
           "properties"->{"createDirectory", "dontAddToRecent"},
           "filters"->{<|"extensions"->"html", "name"->"HTML"|>}
       |>];

       Then[p, Function[result,
           Module[{filename = If[StringQ[result], URLDecode @ result, URLDecode @ result["filePath"] ] },
               If[!StringQ[filename] || TrueQ[result["canceled"] ] || StringLength[filename] === 0,
                 Echo["[wljs-export-html/HTML] Save operation was cancelled."]; Echo[result, "[wljs-export-html/HTML] operation result: "];
                 Return[];
               ];

                    If[!StringMatchQ[filename, __~~".html"],  filename = filename <> ".html"];
                    If[filename === ".html", filename = name<>filename];
                    If[DirectoryName[filename] === "", filename = FileNameJoin[{path, filename}] ];

                    Then[generateHTML["MarkdownTransformer"->proto["markdownTransformer"], "Root"->rootFolder, "Settings"->settings, "DynamicQ"->False, "ExtensionTemplates" -> ext, "Notebook" -> notebookOnLine, "Title"->name], Function[generated,
                        Export[filename, generated // ToStringRiffle, "Text"];

                        EventFire[messager, "Saved", "Exported to "<>filename];
                    ] ];



                ];
            ], Function[result, Echo["[wljs-export-html/HTML] Export completed successfully."]; Echo[result, "[wljs-export-html/HTML] operation result: "] ] ];
            
        ]
    ]
]

check[path_String | path_File] := Module[{str, result},
    Echo["[wljs-export-html/HTML] Checking notebook character encoding without conversion."];
    str = OpenRead[path];
    result = Find[str, "<meta serializer=\"hsfn-"] =!= EndOfFile;
    Echo[result, "[wljs-export-html/HTML] operation result: "];
    Close[str];
    Echo["[wljs-export-html/HTML] Finished collecting static HTML assets."];
    result
]

getVersion[path_String | path_File] := Module[{str, result},
    Echo["[wljs-export-html/HTML] Checking notebook character encoding."];
    str = OpenRead[path];
    Echo["[wljs-export-html/HTML] Find the string"];
    result = Find[str, "<meta serializer=\"hsfn-"];
    Echo[result, "[wljs-export-html/HTML] operation result: "];
    Close[str];
    Echo["[wljs-export-html/HTML] Finished collecting dynamic HTML assets."];
    If[StringContainsQ[result, "hsfn-5"], Return[5]];
    If[StringContainsQ[result, "hsfn-4"], Return[4]];
    result
]

decode[path_String | path_File, opts: OptionsPattern[] ] := Switch[getVersion[path],
    5,
        decodeHSFN5[path, opts],

    4,
        decodeHSFN4[path, opts],
    _,
        $Failed
]

readEmbeddedSection[text_String, start_String, end_String] := Module[{result},
    result = StringCases[text, start ~~ Shortest[content__] ~~ end :> content, 1];
    If[Length[result] === 1 && StringQ[First[result]], First[result], $Failed]
]

(* Modern format HSFN5 *)
decodeHSFN5[path_String | path_File, OptionsPattern[] ] := Module[{place, objects, symbols, html, raw, rawBytes, notebook, temporalFile, stream, reject}, With[{
    promise = Promise[],
    dir = AppExtensions`QuickNotesDir,
    name = FileBaseName[path],

    startStore = "<script id=\"wljs-store-data\" type=\"application/json\">",
    endStore = "</script>",
    startCompressed = "<script id=\"wljs-notebook-compressed\" type=\"text/plain\">",
    endCompressed = "</script>",

    spinner = Notifications`Spinner["Topic"->"Converting to notebook", "Body"->"Please, wait"](*`*),
    msg = OptionValue["Messager"]    
},
    place = FileNameJoin[{dir, name<>StringTake[CreateUUID[], 3]<>".wln"}];

    EventFire[msg, spinner, True];

    reject[message_] := (
        EventFire[spinner["Promise"], "Resolve", True];
        EventFire[promise, "Reject", Failure["InvalidHTMLNotebook", <|"Message" -> message|>]];
        promise
    );

    (* Read the document once and extract both payloads from the same text.
       This avoids stream buffering and delimiter scan timeout issues. *)
    html = Quiet @ Check[Import[path, "Text"], $Failed];
    If[!StringQ[html], Return[reject["The HTML notebook could not be read"]]];

    raw = readEmbeddedSection[html, startStore, endStore];
    If[!StringQ[raw], Return[reject["The embedded object store was not found"]]];

    raw = Quiet @ Check[ImportString[raw, "RawJSON"], $Failed];
    If[
        !AssociationQ[raw] ||
        !KeyExistsQ[raw, "objects"] || !StringQ[raw["objects"]] ||
        !KeyExistsQ[raw, "symbols"] || !StringQ[raw["symbols"]],
        Return[reject["The embedded object store is invalid"]]
    ];

    objects = Quiet @ Check[uncompress[raw["objects"]], $Failed];
    symbols = Quiet @ Check[uncompress[raw["symbols"]], $Failed];
    If[!AssociationQ[objects] || !AssociationQ[symbols],
        Return[reject["The embedded object store could not be decoded"]]
    ];

    raw = readEmbeddedSection[html, startCompressed, endCompressed];
    If[!StringQ[raw], Return[reject["The embedded notebook payload was not found"]]];

    rawBytes = Quiet @ Check[Uncompress[raw], $Failed];
    If[Head[rawBytes] =!= ByteArray,
        Return[reject["The embedded notebook payload could not be decoded"]]
    ];

    (* we have to write to a temporal file due to CR normalization issues... *)
    temporalFile = CreateFile[];
    stream = OpenWrite[temporalFile, BinaryFormat->True];
    BinaryWrite[stream, rawBytes];
    Close[stream];

    notebook = nb`LoadFromFile[temporalFile];
    DeleteFile[temporalFile];
    If[!MatchQ[notebook, _nb`NotebookObj],
        Return[reject["The embedded notebook payload is invalid"]]
    ];

    With[{n = notebook}, n["Objects"] = Map[<|"Public"->#|>&, objects]];
    With[{n = notebook}, n["Symbols"] = symbols];
    With[{n = notebook}, n["Path"] = .];

    Echo[notebook, "[wljs-export-html/HTML] notebook: "];
    
    
    Echo["[wljs-export-html/HTML] Saving exported content."];
    Then[saveNotebook[place, notebook, "NoCache"->True], Function[result,
        Echo[result, "[wljs-export-html/HTML] operation result: "];
        EventFire[spinner["Promise"], "Resolve", True];
        EventFire[promise, "Resolve",  place];
        Delete /@ notebook["Cells"];
        Delete[notebook];
        ClearAll[place, objects, symbols, html, raw, rawBytes, notebook, temporalFile, stream, reject];
    ] ];
    
    
    promise
]]

uncompress[s_String] :=
  ImportByteArray[
    ByteArray[
      Developer`RawUncompress[
        Normal @ BaseDecode[s]
      ]
    ],
    "ExpressionJSON"
  ]

(* Legacy format HSFN4 *)
decodeHSFN4[path_String | path_File, OptionsPattern[] ] := Module[{str, cells, objects, notebook, store, symbols, place, compressedFields},
With[{
    dir = AppExtensions`QuickNotesDir,
    name = FileBaseName[path],
    promise = Promise[],
    start = "<meta serializer=\"hsfn-4\"/><script id=\"json-objects\" type=\"application/json\">{\"storage\":",
    mid1 = "}</script><meta serializer=\"separator\"/><script id=\"cells-data\" type=\"application/json\">{\"storage\":",
    mid2 = "}</script><meta serializer=\"separator\"/><script id=\"json-storage\" type=\"application/json\">{\"storage\":",
    term = "}</script><meta serializer=\"end\"/>",

    startExtra = "<meta serializer=\"hsfn-extras\"/><script id=\"json-symbols\" type=\"application/json\">{\"storage\":",
    termExtra = "}</script><meta serializer=\"end-extras\"/>",

    spinner = Notifications`Spinner["Topic"->"Converting to notebook", "Body"->"Please, wait"](*`*),
    msg = OptionValue["Messager"]
}, 
    EventFire[msg, spinner, True];

    Echo["[wljs-export-html/HTML] Checking notebook character encoding."];
    str = OpenRead[path, BinaryFormat->True];
    ReadString[str, start, TimeConstraint->10];
    objects = ImportString[ReadString[str, mid1, TimeConstraint->10], "ExpressionJSON"];
    cells = ImportString[ReadString[str, mid2, TimeConstraint->10], "ExpressionJSON"];
    store = ImportString[ReadString[str, term, TimeConstraint->10], "ExpressionJSON"];

    ReadString[str, startExtra, TimeConstraint->10];
    symbols = ReadString[str, termExtra, TimeConstraint->10];
    If[symbols === EndOfFile, symbols = <||>,
      symbols = ImportString[symbols, "ExpressionJSON"];
    ];
    
    Close[str];


    If[KeyExistsQ[store, "__compressedFields"], 
        compressedFields = Uncompress[store["__compressedFields"] ];
        store = KeyDrop[store, "__compressedFields"];
    ,
        compressedFields = <||>
    ];

    notebook = nb`NotebookObj[];
    With[{n = notebook}, 
        n["Objects"] = (<|"Public"->#|>&/@ objects);
        n["Storage"] = store;
        n["Symbols"] = symbols;
        n["HaveToSaveAs"] = True;
        n["Quick"] = True;
        n["Cells"] = Function[cell, 
            cell`CellObj["Notebook"->n, "Data"->cell["Data"], "Display"->Lookup[cell, "Display", "codemirror"], "Type"->cell["Type"], "Props"->Lookup[cell, "Props", <||>], "Invisible"->Lookup[cell, "Invisible", False] ]
        ]/@ (cells["Cells"][[All,"Data"]]);

        Map[(
            n[#] = compressedFields[#]
        )&, Keys[compressedFields] ];

        n["ObjectFields"] = {"Objects", "Symbols", "Storage", "ExcalidrawImages", "RuntimeCache", "ZIPArchive"};
        n["PublicFields"] = {"HaveToSaveAs", "WorkingDirectory", "Quick", "AutoconnectKernel", "ObjectFields"};
    ];

    place = FileNameJoin[{dir, name<>StringTake[CreateUUID[], 3]<>".wln"}];


    Echo["[wljs-export-html/HTML] Saving exported content."];
    Then[saveNotebook[place, notebook, "NoCache"->True], Function[Null,
      EventFire[spinner["Promise"], "Resolve", True];
      EventFire[promise, "Resolve",  place];
      Delete /@ notebook["Cells"];
      Delete[notebook];
    ] ];
    
    
    promise
] ]

Options[decode] = {"Messager"->"", "Client"->Null}
Options[decodeHSFN4] = {"Messager"->"", "Client"->Null}
Options[decodeHSFN5] = {"Messager"->"", "Client"->Null}

End[]


(* Dynamic export discovers widgets, samples black boxes, then embeds them. *)
Begin["`Dynamic`"]

export;

analyser = ImportComponent[FileNameJoin[{rootFolder, "DynamicsTools", "Analyser.wlx"}] ];

Needs["CoffeeLiqueur`Extensions`ExportImport`DynamicAnalyzer`" -> "dynamicAnalyzer`", FileNameJoin[{rootFolder, "DynamicsTools", "DynamicAnalyzer.wl"}] ];
Needs["CoffeeLiqueur`Extensions`ExportImport`KernelSniffer`", FileNameJoin[{rootFolder, "DynamicsTools", "KernelSniffer.wl"}] ]

Needs["CoffeeLiqueur`Extensions`ExportImport`BlackBox`" -> "blackBox`", FileNameJoin[{rootFolder, "DynamicsTools", "BlackBox.wl"}] ]



(* Process black boxes serially to avoid overlapping sniffer lifecycles. *)
ApplySync[f_, w_, {first_, rest___}, final_, reject_] := f[w@@first, Function[Null, Echo["[wljs-export-html/HTML] Continuing with the next asynchronous step."]; ApplySync[f,w, {rest}, final, reject] ], Function[Null, reject[] ] ]
ApplySync[f_, w_, {}, final_, reject_] := final[];

export[controls_, modals_, messager_, client_, notebookOnLine_nb`NotebookObj, path_, name_, ext_, settings_, proto_] := Module[{}, With[{

},
    If[!TrueQ[notebookOnLine["Evaluator"]["Kernel"]["ContainerReadyQ"] ], 
        Block[{$CurrentWebSocket = client}, (* [FIXME] *)
            Echo[messager, "[wljs-export-html/HTML] messenger: "];
            Echo[client, "[wljs-export-html/HTML] client: "];
            EventFire[messager, "Warning", "Kernel is not attached or intialized"];
        ];
        Return[];
    ];

    With[{
        mode = Promise[]
    },
        EventFire[modals, "SelectBox", <|"Promise"->mode, "title"->"Mode", "message"->"Select the preset", "list"->{"Automatic","Manual sampling"}|>];
        Then[mode, Function[choise,
            Echo[choise, "[wljs-export-html/HTML] selected choice: "];

            Switch[choise,
                1,
                    automaticMode[controls, modals, messager, client, notebookOnLine, path, name, ext, settings, proto],
                2,
                    manualMode[controls, modals, messager, client, notebookOnLine, path, name, ext, settings, proto],
                _,
                    Null
            ]
        ] ]
    ]
] ]



automaticMode[controls_, modals_, messager_, client_, notebookOnLine_nb`NotebookObj, path_, name_, ext_, settings_, proto_] := Module[{que = {}}, With[{
    syncPromise = Promise[],
    notebookHash = notebookOnLine["Hash"]
},
    GenericKernel`Send[notebookOnLine["Evaluator"]["Kernel"],  (
        EventFire[Internal`Kernel`RemoteEvent[ syncPromise // First ], "Resolve", wapi`Tools`Serialize[] ]; 
    )];

    Then[syncPromise, Function[values,
        wapi`Tools`Flush[];
        wapi`Tools`Deserialize[values];

        Echo["[wljs-export-html/HTML] Synchronized the Wolfram API context."];
        With[{widgets = Select[Select[Values[wapi`Tools`HashMap], MatchQ[#, _wapi`Tools`WidgetLike]& ], Function[item, item["Notebook"] === notebookHash && item["Online"] ] ]},
            If[Length[widgets] == 0,
                Block[{$CurrentWebSocket = client}, (* [FIXME] *)
                    EventFire[messager, "Warning", "No active Widget-like expressions associated with opened notebook were found"];   
                ];     
                Return[];
            ];


            With[{socket = EventClone[client]},
                EventHandler[socket, {"Closed" ->Function[Null,
                    EventRemove[socket];
                    Echo["[wljs-export-html/HTML] Removed the temporary dynamic HTML notebook."];
                ]}]
            ];  

            WebUISubmit[fe`Tools`UIObjects["GarbageCollector", False], client ];

            With[{box = blackBox`findBest[#]},
                            Echo["[wljs-export-html/HTML] Selected black-box type:"];
                            Echo[box, "[wljs-export-html/HTML] black-box instance: "];


                            If[Head[box] =!= Missing, AppendTo[que,
                                blackBox`construct[box, #, notebookOnLine["Evaluator"]["Kernel"] ]
                            ] ];
            ]& /@ widgets;

            Echo["[wljs-export-html/HTML] Queued black-box instances:"];
            que = Flatten[que];
            Echo[que, "[wljs-export-html/HTML] black-box queue: "];

 

            Echo["[wljs-export-html/HTML] Finished processing the black-box queue."];

                        With[{p = Promise[]},
                          ApplySync[Then, blackBox`process, {
                                  #, {controls, modals, messager, client, notebookOnLine, path, name, ext, settings}
                              } &/@ que, Function[Null,

                              EventFire[p, "Resolve", True];
                          ], Function[Null,

                              EventFire[p, "Reject", True];
                          ] ];  

                          Then[p, Function[Null, 
                            Echo["[wljs-export-html/HTML] Processing completed."];
                            export[{"Final", que}, controls, modals, messager, client, notebookOnLine, path, name, ext, settings, proto];
                          ], Function[Null,
                            
                            Echo["[wljs-export-html/HTML] Export analysis was aborted."];
                            WebUISubmit[fe`Tools`UIObjects["GarbageCollector", True], client ];

                            blackBox`delete /@ que;
                            Delete /@ que;

                          ] ];
                        ] 

        ]
    ] ];
] ]

manualMode[controls_, modals_, messager_, client_, notebookOnLine_nb`NotebookObj, path_, name_, ext_, settings_, proto_] := Module[{task, que = {}, hash = 0}, With[{
    sniffer = CreateUUID[],
    snifferControls = CreateUUID[]
},
    With[{
        notification = Notifications`Custom[
            "Topic"->"Analysing dynamic bindings", 
            "Body"->analyser["Controls"->snifferControls, "Sniffer"->sniffer, "Client"->client, "Log"->messager, "Notebook"->notebookOnLine], 
            "Controls"->False
        ]
    },

        EventHandler[sniffer, {
            "Continue" -> Function[Null,
                Echo[Hold[task], "[wljs-export-html/HTML] task: "];
                Echo[CancelInterval[task], "[wljs-export-html/HTML] Sampling timer cancellation result: "];
                Delete[notification];
                ClearAll[hash];
                EventRemove[sniffer];
                EventRemove[snifferControls];

                WebUISubmit[fe`Tools`UIObjects["GarbageCollector", False], client ];



                Then[dynamicAnalyzer`report[notebookOnLine["Evaluator"]["Kernel"] ], Function[data, 
                    Echo[data[[All, "Summary"]], "[wljs-export-html/HTML] Dynamic-analysis summaries: "];

                    (* Fully stop discovery before a black box installs its sniffer. *)
                    Then[KernelSniffer[notebookOnLine["Evaluator"]["Kernel"], "Eject"], Function[Null,
                      Then[WebUIFetch[{
                        dynamicAnalyzer`Sniffer["Eject"],
                        dynamicAnalyzer`Sniffer["Retrack"]
                      }, client], Function[Null,

                    Map[Function[group,
                        With[{box = blackBox`findBest[group]},
                            Echo["[wljs-export-html/HTML] Selected black-box type:"];
                            Echo[box, "[wljs-export-html/HTML] black-box instance: "];


                            If[Head[box] =!= Missing, AppendTo[que,
                                blackBox`construct[box, group, notebookOnLine["Evaluator"]["Kernel"] ]
                            ] ];
                        ]
                    ], data];

                    Echo["[wljs-export-html/HTML] Black-box instances selected for processing:"];
                    Echo[que // Flatten, "[wljs-export-html/HTML] black-box queue: "];

                    With[{list = que // Flatten},
                        With[{p = Promise[]},
                          ApplySync[Then, blackBox`process, {
                                  #, {controls, modals, messager, client, notebookOnLine, path, name, ext, settings}
                              } &/@ list, Function[Null,

                              EventFire[p, "Resolve", True];
                          ], Function[Null,

                              EventFire[p, "Reject", True];
                          ] ];  

                          Then[p, Function[Null, 
                            Echo["[wljs-export-html/HTML] Processing completed."];
                            export[{"Final", list}, controls, modals, messager, client, notebookOnLine, path, name, ext, settings, proto];
                          ], Function[Null,
                            
                            Echo["[wljs-export-html/HTML] Export analysis was aborted."];
                            WebUISubmit[fe`Tools`UIObjects["GarbageCollector", True], client ];

                            blackBox`delete /@ list;
                            Delete /@ list;

                          ] ];
                        ] 
                    ];
                      ], Function[err,
                        Echo["[wljs-export-html/HTML] Failed to eject the frontend sniffer"];
                        Echo[err, "[wljs-export-html/HTML] error details: "];
                        EventFire[messager, "Warning", "Failed to stop manual sampling"];
                      ] ];
                    ], Function[err,
                      Echo["[wljs-export-html/HTML] Failed to eject the kernel sniffer"];
                      Echo[err, "[wljs-export-html/HTML] error details: "];
                      EventFire[messager, "Warning", "Failed to stop manual sampling"];
                    ] ];
                ] ];
            ],

            "Abort" -> Function[Null,
                CancelInterval[task];
                Delete[notification];
                EventRemove[sniffer];
                ClearAll[hash];

                KernelSniffer[notebookOnLine["Evaluator"]["Kernel"], "Eject"];
                WebUISubmit[dynamicAnalyzer`Sniffer["Eject"], client];
                WebUISubmit[dynamicAnalyzer`Sniffer["Retrack"], client];
                WebUISubmit[fe`Tools`UIObjects["GarbageCollector", True], client ];
            ]
        }];

        With[{socket = EventClone[client]},
            EventHandler[socket, {"Closed" ->Function[Null,
                EventRemove[socket];
                Echo["[wljs-export-html/HTML] Removed the temporary dynamic HTML notebook."];

                CancelInterval[task];
                Delete[notification];
                EventRemove[sniffer];
                ClearAll[hash];
                EventRemove[snifferControls];

                KernelSniffer[notebookOnLine["Evaluator"]["Kernel"], "Eject"];
            ]}]
        ];

        EventFire[messager, notification, True];

        Then[KernelSniffer[notebookOnLine["Evaluator"]["Kernel"], "Inject"], Function[Null,
            
            WebUISubmit[dynamicAnalyzer`Sniffer["Inject"], client];
            WebUISubmit[dynamicAnalyzer`Sniffer["Retrack"], client];

            task = SetInterval[With[{analyzed = dynamicAnalyzer`showAllConnections[notebookOnLine["Evaluator"]["Kernel"] ]},
                Echo["[wljs-export-html/HTML] Analyzer result:"];
                Echo[analyzed, "[wljs-export-html/HTML] analysis result: "];
                Then[analyzed, Function[data,
                    With[{newHash = Hash[data]},
                        If[newHash =!= hash,
                            If[Length[Flatten[#["Symbols"] &/@ data] ] > 8, Block[{$CurrentWebSocket = client}, (* [FIXME] *)
                                Echo["[wljs-export-html/HTML] Operation failed."];
                                Echo[err, "[wljs-export-html/HTML] error details: "];
                                ClearAll[hash];
                                CancelInterval[task];
                                Delete[notification];
                                EventRemove[sniffer];

                                KernelSniffer[notebookOnLine["Evaluator"]["Kernel"], "Eject"];
                                WebUISubmit[dynamicAnalyzer`Sniffer["Eject"], client];
                                WebUISubmit[dynamicAnalyzer`Sniffer["Retrack"], client];
                                WebUISubmit[fe`Tools`UIObjects["GarbageCollector", True], client ];  

                                EventFire[messager, "Warning", "The process was aborted. Too many symbols to track"];                            
                            ],
                                EventFire[snifferControls, "Load", <|"Client" -> client, "Data" -> data |> ];
                                hash = newHash;
                            ];
                        ];
                    ];
                ] , Function[err,
                    Echo["[wljs-export-html/HTML] Operation failed."];
                    Echo[err, "[wljs-export-html/HTML] error details: "];
                    ClearAll[hash];
                    CancelInterval[task];
                ] ]
            ];, 2000];

        ], Function[err,
            EventFire[messager, "Warning", err];
        ] ];

        
    ];
] ];

(* blackBox`export consumes each machine while producing embeddable data. *)
export[{"Final", machines_}, controls_, modals_, messager_, client_, notebookOnLine_nb`NotebookObj, path_, name_, ext_, settings_, proto_] := With[{
    machinesData = Map[blackBox`export, machines]
},
    With[{
        p = Promise[]
    },
        EventFire[modals, "SaveDialog", <|
            "Promise"->p,
            "title"->"Export as portable HTML notebook",
            "properties"->{"createDirectory", "dontAddToRecent"},
            "filters"->{<|"extensions"->"html", "name"->"HTML"|>}
        |>];

        Then[p, Function[result,
            Module[{filename = If[StringQ[result], URLDecode @ result, URLDecode @ result["filePath"] ] },
                If[!StringQ[filename] || TrueQ[result["canceled"] ] || StringLength[filename] === 0,
                    Echo["[wljs-export-html/HTML] Save operation was cancelled."]; Echo[result, "[wljs-export-html/HTML] operation result: "];
                    Return[];
                ];

                If[!StringMatchQ[filename, __~~".html"], filename = filename <> ".html"];
                If[filename === ".html", filename = name<>filename];
                If[DirectoryName[filename] === "", filename = FileNameJoin[{path, filename}] ];

                Then[proto["collectStaticData"], Function[Null,
                    Then[generateHTML[
                        "MarkdownTransformer"->proto["markdownTransformer"],
                        "Root"->rootFolder,
                        "Settings"->settings,
                        "DynamicQ"->True,
                        "MachinesData"->machinesData,
                        "ExtensionTemplates"->ext,
                        "Notebook"->notebookOnLine,
                        "Title"->name
                    ], Function[generated,
                        Export[filename, generated // ToStringRiffle, "Text"];

                        Block[{$CurrentWebSocket = client},
                            WebUISubmit[fe`Tools`UIObjects["GarbageCollector", True], client ];
                            EventFire[messager, "Saved", "Exported to "<>filename];
                        ];
                    ] ];
                ] ];
            ];
        ], Function[result, Echo["[wljs-export-html/HTML] Exported to HTML"]; Echo[result, "[wljs-export-html/HTML] operation result: "] ] ];
    ]
]



End[]


EndPackage[]
