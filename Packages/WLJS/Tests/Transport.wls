#!/usr/bin/env wolframscript

(* Run with wolframscript or symjascript -f Packages/WLJS/Tests/Transport.wls. *)
root = DirectoryName[$InputFileName, 4];
Get[FileNameJoin[{root, "Common", "LPM", "LPM.wl"}]];
LPMLoad["Directory" -> root, "DefaultName" -> "Packages"];
Needs["CoffeeLiqueur`WLJS`Transport`"];

assert[name_String, result_] := If[TrueQ[result],
    Print["PASS: ", name],
    Print["FAIL: ", name, " -> ", InputForm[result]]; Exit[1]
];

writes = {};
testSocket /: BinaryWrite[testSocket[1], data_ByteArray] :=
    (AppendTo[writes, data]; Length[data]);

(* Fixtures from interpretate.serializeWXF, independent of the backend encoder:
   [1, "probe", true, "Connected"] and [4, "probe", "1 + 1"]. *)
connected = ByteArray["ODpmBHMETGlzdEMBUwVwcm9iZXMEVHJ1ZVMJQ29ubmVjdGVk"];
fetch = ByteArray["ODpmA3METGlzdEMEUwVwcm9iZVMFMSArIDE="];

received = Null;
EventHandler["probe", {"Connected" -> Function[data,
    received = {data, $CurrentWebSocket}
]}];
WLJSTransportHandler[testSocket[1], connected];
assert["frontend Connected event is dispatched with its socket",
    received === {True, testSocket[1]}];

WLJSTransportHandler[testSocket[1], fetch];
assert["frontend fetch produces one reply", Length[writes] === 1];
reply = First[writes];
assert["fetch response is an ExpressionJSON text frame",
    reply[[1]] === 129 && reply[[2]] === Length[reply] - 2 &&
    ImportByteArray[Drop[reply, 2], "ExpressionJSON"] === WLJSIOPromiseResolve["probe", 2]];

(* Exercise the actual tracking callback, including outbound WXF serialization. *)
WLJSTransportHandler["AddTracking"][name_, qualified_, client_, callback_] :=
    callback[client, {1, 2, 3}];
Global`transportProbe = 0;
writes = {};
Block[{$CurrentWebSocket = testSocket[1]}, WLJSIOAddTracking["Global`transportProbe"]];
assert["tracked symbol update produces one reply", Length[writes] === 1];
reply = First[writes];
assert["tracked symbol update is a WXF binary frame",
    reply[[1]] === 130 && reply[[2]] === Length[reply] - 2 &&
    BinaryDeserialize[Drop[reply, 2]] === WLJSIOUpdateSymbol["Global`transportProbe", {1, 2, 3}]];

Print["Transport tests passed."];
