BeginPackage["CoffeeLiqueur`Notebook`LTP`", {"CoffeeLiqueur`CUSockets`"}];

SendExpression::usage = "SendExpression[socket, expr] writes a held expression as an LTP frame.";
FrameHandler::usage = "FrameHandler[receive, disconnected] builds a stream handler for a connected LTP peer.";
RunServer::usage = "RunServer[listener, addresses] runs the child evaluation and frontend servers.";

Begin["`Private`"];

signature = StringToByteArray["LTP"];
SetAttributes[SendExpression, HoldRest];
SendExpression[socket_USocketObject, expr_] := With[{bytes = BinarySerialize[HoldComplete[expr]]},
    BinaryWrite[socket, Join[signature, ByteArray[Reverse[IntegerDigits[Length[bytes], 256, 4]]], bytes]]
];
SendExpression[_, _] := $Failed;

(* Each TCP connection owns its partial frame. A read may end inside the
   header or contain several messages. Consume a frame before dispatch. *)
FrameHandler[receive_, disconnected_] := Module[
    {header = ByteArray[{}], remaining = 0, chunks = CreateDataStructure["DynamicArray"]},
    Function[packet, Module[{bytes, pos = 1, count, part, payload},
        Switch[packet["Event"],
            "Closed" | "Error", disconnected[],
            "Received",
                bytes = packet["DataByteArray"];
                While[pos <= Length[bytes],
                    If[remaining == 0,
                        count = Min[7 - Length[header], Length[bytes] - pos + 1];
                        header = Join[header, bytes[[pos ;; pos + count - 1]]];
                        pos += count;
                        If[Length[header] < 7, Break[]];
                        remaining = FromDigits[Reverse[Normal[header[[4 ;; 7]]]], 256];
                        If[header[[1 ;; 3]] =!= signature || remaining == 0,
                            Close[packet["SourceSocket"]]; disconnected[]; Break[]];
                        header = ByteArray[{}];
                        If[pos > Length[bytes], Break[]];
                    ];
                    count = Min[remaining, Length[bytes] - pos + 1];
                    part = bytes[[pos ;; pos + count - 1]];
                    remaining -= count;
                    pos += count;
                    If[remaining > 0, chunks["Append", part],
                        payload = If[chunks["Length"] == 0, part,
                            chunks["Append", part]; Join @@ chunks["Elements"]];
                        chunks["DropAll"];
                        receive[BinaryDeserialize[payload]];
                    ];
                ]
        ];
        Null
    ]]
];

(* Before the notebook installs its cell-aware output streams, forward ordinary
   Print and message output on the result channel as well. *)
kernelStream[topic_] := With[{method = "WLJS-LTP-" <> topic},
    DefineOutputStreamMethod[method, {
        "ConstructorFunction" -> Function[{name, append, caller, options}, {True, {0, ByteArray[{}]}}],
        "StreamPositionFunction" -> Function[state, {First[state], state}],
        "WriteFunction" -> Function[{state, bytes},
            {Length[bytes], {First[state] + Length[bytes], Join[Last[state], ByteArray[bytes]]}}],
        "FlushFunction" -> Function[state,
            Block[{$Output = {}, $Messages = {}},
                If[Length[Last[state]] > 0,
                    System`EventFire[Internal`Kernel`RemoteEvent[Internal`Kernel`Hash],
                        topic, StringTrim[ByteArrayToString[Last[state]]]]
                ]
            ];
            {Null, {First[state], ByteArray[{}]}}
        ],
        "CloseFunction" -> Function[Null]
    }];
    OpenWrite[Method -> method]
];

(* WSTP identifies both loopback endpoints before accepting serialized code.
   Only out-of-band SendAsync uses a native asynchronous listener. Normal
   transactions, WS2 and results use the synchronous registry. *)
RunServer[listener_, {master_String, async_String}] := Module[
    {peer, control, running = True, queue = CreateDataStructure["Queue"], done, handler},
    done = Function[running = False];
    handler = FrameHandler[Function[frame, queue["Push", frame]], done];
    listener["Handler"] = Function[packet,
        If[packet["Event"] === "Accepted", With[{candidate = packet["AcceptedSocket"]},
            Switch[candidate["RemoteAddress"],
                master, peer = candidate; WLJS`CSockets`$CSockets[First[candidate], "Handler"] = handler;
                    Internal`Kernel`ResultSocket = peer;
                    $Output = {kernelStream["Print"]}; $Messages = {kernelStream["Warning"]},
                async, control = candidate;
                    SocketListen[control, FrameHandler[Function[frame, CheckAbort[ReleaseHold[frame], Null]], done]],
                _, Close[candidate]
            ];
            If[ValueQ[peer] && ValueQ[control], Close[listener]]
        ]];
        Null
    ];
    While[running,
        CheckAbort[
            If[queue["EmptyQ"], PollSocketServers[], ReleaseHold[queue["Pop"]]],
            Null
        ]
    ];
];

End[];
EndPackage[];
