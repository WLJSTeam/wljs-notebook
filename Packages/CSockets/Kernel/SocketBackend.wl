(* Wolfram kernels use the synchronous CSockets registry. The alternative
   evaluators provide their own native socket implementation. *)
Internal`SymjaQ = StringStartsQ[ToString[$Version], "Symja"];
Internal`WoxiQ = StringStartsQ[ToString[$Version], "Woxi"];
If[TrueQ[Internal`SymjaQ] || TrueQ[Internal`WoxiQ],
    Get[FileNameJoin[{DirectoryName[$InputFileName], "CSockets.wl"}]],
    If[Get[FileNameJoin[{DirectoryName[$InputFileName], "LoadNative.wl"}]] === $Failed,
        Print["Could not load WLJS/CSockets 1.0.26."];
        Abort[]
    ]
];

BeginPackage["CoffeeLiqueur`CUSockets`"];

StartSocketServer::usage = "StartSocketServer[host, port, receive, socketEvent] opens a notebook TCP endpoint.";
PollSocketServers::usage = "PollSocketServers[] dispatches synchronous socket events and waits briefly when idle.";

If[TrueQ[Internal`SymjaQ] || TrueQ[Internal`WoxiQ],
    StartSocketServer[host_, port_, handler_, event_: StandardSocketEventsHandler] :=
        SocketListen[USocketOpen[host, port], handler, "SocketEventsHandler" -> event];
    PollSocketServers[] := Pause[0.01],
    USocketObject = WLJS`CSockets`CSocketObject;
    USocketOpen = WLJS`CSockets`CSocketOpen;
    USocketConnect = WLJS`CSockets`CSocketConnect;

    StartSocketServer[host_, port_, receive_, notify_: Function[Null]] :=
        With[{server = USocketOpen[host, port]},
            If[FailureQ[server], Return[server]];
            server["Handler"] = Function[packet,
                Switch[packet["Event"],
                    "Received", receive[packet],
                    "Accepted", notify["Accepted", packet["AcceptedSocket"]],
                    "Closed", notify["Closed", packet["ClosedSocket"]],
                    "Error", notify["Error", packet["ErrorSocket"]]
                ];
                Null
            ];
            server
        ];

    PollSocketServers[] := If[WLJS`CSockets`CSocketsHandle[] === {},
        (* Wait for readability so arriving packets wake the loop immediately.
           The deadline also services WSTP, timers and notebook microtasks. *)
        With[{ids = Keys @ Select[WLJS`CSockets`$CSockets, #Listener === Null &]},
            If[ids === {}, Pause[0.005],
                SocketWaitNext[USocketObject /@ ids, "Timeout" -> 0.005]]
        ]
    ]
];

EndPackage[];
