Get[FileNameJoin[{DirectoryName[$InputFileName], "test_llink_platform.wl"}]];
Get[FileNameJoin[{DirectoryName[$InputFileName, 2], "Kernel", "llink.wl"}]];
checks = 0;
check[label_, condition_] := If[TrueQ[condition], checks++; Print["PASS ", label],
  Print["FAIL ", label, ": ", condition]; Quiet[llRelease[]]; Exit[1]];
SetAttributes[failed, HoldAll];
failed[expression_] := MatchQ[Quiet[expression], _LibraryFunctionError];
capacity = 1024*1024; page = llPageSize[];
input = ByteArray[ConstantArray[0, capacity + 2 page]];
output = ByteArray[ConstantArray[0, capacity + 2 page]];
{inputFirst, outputFirst, capacity} = llBind[input, output, capacity];
events = {};
task = llOnEvent[(AppendTo[events, {#2, #3}]) &];
check["handler registered before spawning", MatchQ[task, _AsynchronousTaskObject]];
pid = llStart[llinkWorker];
check["persistent worker started", llWorkerPID[] === pid];
bytes = ExportByteArray[MyDelay[600, MySymbol1[2, 3, 4]], "WXF", PerformanceGoal -> "Speed"];
inputLength = llLoadInput[bytes];
check["exact serialized input length", inputLength === Length[bytes]];
check["staged bytes in bound region", input[[inputFirst ;; inputFirst + inputLength - 1]] === bytes];
check["oversized request rejected", failed[llLoadInput[ByteArray[ConstantArray[0, capacity + 1]]]]];
check["wrong invocation length rejected", failed[llInvoke[inputLength + 1]]];
{elapsed, id} = AbsoluteTiming[llInvoke[inputLength]];
check["invoke returns before 600 ms calculation", IntegerQ[id] && elapsed < .3];
check["WL continues other work", Total[Range[10000]] === 50005000];
check["poll does not wait", llPoll[] === 1];
check["early output access rejected", failed[llOutputLength[id]]];
check["early acknowledgement rejected", failed[llAcknowledge[id]]];
check["input overwrite while busy rejected", failed[llLoadInput[bytes]]];
check["second invocation while busy rejected", failed[llInvoke[inputLength]]];
check["combined submission also rejects overwrite", failed[llSubmitWXF[bytes]]];
Pause[1]; (* Lets Wolfram dispatch events; no llPoll/llWait is called. *)
check["completion pushed into WL without polling", events === {{"Completed", {id, 2, 0, 4}}}];
check["completed output protected until consumed", failed[llInvoke[inputLength]] && failed[llLoadInput[bytes]]];
check["stale acknowledgement rejected", failed[llAcknowledge[id + 1]]];
check["precise WXF output length", llOutputLength[id] === 4];
check["slice imports exact result", ImportByteArray[output[[outputFirst ;; outputFirst + llOutputLength[id] - 1]], "WXF"] === 9];
check["reading length alone does not release slot", failed[llInvoke[inputLength]]];
check["read helper imports and acknowledges", llReadResult[output, outputFirst, id] === 9];
check["duplicate acknowledgement rejected", failed[llAcknowledge[id]]];
check["old result handle rejected", failed[llOutputLength[id]]];

cases = {
  {MySymbol1[1, 2, 3], 6},
  {MySymbol1[MySymbol1[1, 2, 3], 4, 5], 15},
  {MySymbol2[Range[5]], Range[5]},
  {MySymbol2[Developer`ToPackedArray[Range[10000]]], Range[10000]},
  {MySymbol2[NumericArray[{0, 255}, "UnsignedInteger8"]], NumericArray[{0, 255}, "UnsignedInteger8"]},
  {MySymbol["Héy", 1, 4.5], "Héy"},
  {MySymbol[{{1, 2}, {3, 4, 5}}, 33., 90.], {{1, 2}, {3, 4, 5}}},
  {MySymbol2[{{}, {1, 2}, {}}], {{}, {1, 2}, {}}},
  {MySymbol2[{{1., 2.}, {3., 4.}}], {{1., 2.}, {3., 4.}}},
  {MySymbol1[2, 3, 4], 9} (* Short request after long ones: ignore stale tails. *)
};
Do[
  length = llLoadInput[ExportByteArray[pair[[1]], "WXF", PerformanceGoal -> "Speed"]];
  newID = llInvoke[length];
  check["monotonic invocation ID", newID > id];
  check["stale ID cannot read newer output", failed[llOutputLength[id]]];
  check["WXF result " <> ToString[index], llWait[5000] === 2 && llReadResult[output, outputFirst, newID] === pair[[2]]];
  check["same child for every invocation", llWorkerPID[] === pid];
  id = newID,
  {index, Length[cases]}, {pair, {cases[[index]]}}];

(* Polling and event delivery can race; each ID must still be notified once. *)
events = {}; task = llOnEvent[(AppendTo[events, {#2, #3}]) &];
racedIDs = Table[
  job = llSubmitWXF[ExportByteArray[MySymbol1[k, 1, 2], "WXF", PerformanceGoal -> "Speed"]];
  llWait[5000]; llReadResult[output, outputFirst, job]; job,
  {k, 1, 30}];
Pause[.3];
check["polling cannot steal or duplicate completion events", Sort[Cases[events, {"Completed", {job_, 2, 0, _}} :> job]] === racedIDs];

(* Test callbacks that import/acknowledge and immediately submit the next job. *)
chainResults = {}; chainIDs = {}; chainErrors = {}; chainCount = 20;
Clear[chainHandler];
chainHandler[_, "Completed", {job_, 2, 0, size_}] := Module[{value, length},
  value = llReadResult[output, outputFirst, job];
  AppendTo[chainResults, value]; AppendTo[chainIDs, job];
  If[Length[chainResults] < chainCount,
    llSubmitWXF[ExportByteArray[MySymbol1[Length[chainResults], 1, 1], "WXF", PerformanceGoal -> "Speed"]]
  ];
];
chainHandler[_, event_, payload_] := AppendTo[chainErrors, {event, payload}];
task = llOnEvent[chainHandler];
llSubmitWXF[ExportByteArray[MySymbol1[0, 1, 1], "WXF", PerformanceGoal -> "Speed"]];
Pause[2];
check["20 invocations driven only by completion handlers", chainResults === Range[2, chainCount + 1] && chainErrors === {}];
check["callback IDs unique and ordered", Length[chainIDs] === chainCount && And @@ Thread[Differences[chainIDs] > 0]];
check["callback chain kept the original child", llWorkerPID[] === pid];

(* Keep registration across failure/restart; do not call host code before event. *)
events = {}; task = llOnEvent[(AppendTo[events, {#2, #3}]) &];
llSubmit[3, 0, 0]; crashedID = llRequestID[];
Pause[.5];
check["signal death pushed without polling", events === {{"Crashed", {crashedID, 4, crashCode, 0}}}];
check["crash prevents result import", failed[llOutputLength[crashedID]]];
check["failure must be acknowledged before restart", failed[llStart[llinkWorker]]];
check["crash status remains available", llPoll[] === 4 && llDetail[] === crashCode];
llAcknowledge[crashedID];
restartedPID = llStart[llinkWorker];
check["restart is explicit after a crash", IntegerQ[restartedPID] && restartedPID =!= pid];
events = {};
id = llInvoke[llLoadInput[ExportByteArray[MySymbol1[20, 1, 2], "WXF", PerformanceGoal -> "Speed"]]];
Pause[.5];
check["handler registration survives restart", Length[events] === 1 && events[[1, 1]] === "Completed" && events[[1, 2, 1]] === id];
check["result after restart", llReadResult[output, outputFirst, id] === 23];
events = {};
llSubmit[4, 17, 0]; exitID = llRequestID[];
Pause[.5];
check["normal nonzero exit pushed", events === {{"Exited", {exitID, 3, 17, 0}}}];
llAcknowledge[exitID]; llStart[llinkWorker];
events = {};
id = llInvoke[llLoadInput[ByteArray[{56, 58, 255}]]];
Pause[.5];
check["malformed WXF crashes only the worker and notifies WL", Length[events] === 1 && MemberQ[If[testWindows, {"Crashed", "Exited"}, {"Crashed"}], events[[1, 1]]] && events[[1, 2, 1]] === id && MemberQ[If[testWindows, {3, 4}, {4}], llPoll[]]];
llAcknowledge[id]; llStart[llinkWorker];
id = llInvoke[llLoadInput[ExportByteArray[MyDelay[10000, MySymbol1[1, 2, 3]], "WXF", PerformanceGoal -> "Speed"]]];
check["release safely stops listener and busy worker", llRelease[] === 0];
Do[
  llBind[input, output, capacity];
  task = llOnEvent[(AppendTo[events, {#2, #3}]) &];
  llStart[llinkWorker];
  llSubmitWXF[ExportByteArray[MySymbol1[1, 2, 3], "WXF", PerformanceGoal -> "Speed"]];
  check["listener teardown racing completion " <> ToString[k], llRelease[] === 0],
  {k, 1, 10}];
llBind[input, output, capacity];
task = llOnEvent[(AppendTo[events, {#2, #3}]) &];
pid = llStart[llinkWorker];
llSubmitWXF[ExportByteArray[MyDelay[10000, MySymbol1[1, 2, 3]], "WXF", PerformanceGoal -> "Speed"]];
LibraryUnload[llinkLibrary];
check["unload joins listener and reaps busy worker", !alive[pid]];
Print["Passed ", checks, " asynchronous WXF checks. Submit returned in ", elapsed, " seconds for a 0.6-second job."];
