#!/usr/bin/env wolframscript

(* LTP uses the historical three-byte signature and little-endian length. *)
root = DirectoryName[$InputFileName, 2];
PacletDirectoryLoad[root];
PacletDirectoryLoad[FileNameJoin[{root, "Packages"}]];
Needs["CoffeeLiqueur`Notebook`LTP`"];

received = {};
closed = False;
handler = FrameHandler[AppendTo[received, #] &, Function[closed = True]];
payload = ByteArray[Flatten[ConstantArray[Range[0, 255], 600]]];
expression = With[{data = payload}, HoldComplete[received = data]];
body = BinarySerialize[expression];
frame = Join[StringToByteArray["LTP"], ByteArray[Reverse[IntegerDigits[Length[body], 256, 4]]], body];

(* Split the header and body, then coalesce the tail with two full frames. *)
Scan[handler[<|"Event" -> "Received", "DataByteArray" -> #|>] &, {
    Take[frame, 1], frame[[2 ;; 4]], frame[[5 ;; 7]], frame[[8 ;; 65536]],
    Join[Drop[frame, 65536], frame, frame]
}];
If[closed || received =!= ConstantArray[expression, 3], Exit[1]];
handler[<|"Event" -> "Closed"|>];
If[!closed, Exit[1]];
Print["LTP fragmented and coalesced frames passed."];
