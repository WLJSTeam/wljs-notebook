(* Callback code must run after context restoration and outside the wrapper's
   PreemptProtect. This catches the scope problem behind frontend Print hangs;
   a real Windows/WLJS session is still needed to verify that frontend's I/O. *)
directory = DirectoryName[$InputFileName, 2];
Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]];
checks = 0; handles = {}; records = CreateDataStructure["DynamicArray"];
snapshots := records["Elements"]; printed = CreateDataStructure["DynamicArray"];
check[label_, condition_] := If[TrueQ[condition], ++checks; Print["PASS ", label],
  Print["FAIL ", label]; Scan[cKill, handles]; Exit[1]];
SetAttributes[await, HoldFirst];
await[condition_] := Module[{end = AbsoluteTime[] + 5},
  While[!TrueQ[condition] && AbsoluteTime[] < end, Pause[.01]]; TrueQ[condition]];
launch[args___] := Module[{w = cLaunch[Automatic, args]}, AppendTo[handles, w]; w];
(* A distinct raw context proves the wrapper restores the caller's selection. *)
context = CoffeeLiqueur`CWorker`Private`llNewContext[];
CoffeeLiqueur`CWorker`Private`llSelectContext[context];
record[tag_, value_] := Module[{stack = Stack[], previous},
  previous = CoffeeLiqueur`CWorker`Private`llSelectContext[context];
  CoffeeLiqueur`CWorker`Private`llSelectContext[previous];
  (* Native Append is atomic across async callbacks; WL AppendTo can lose
     samples if another callback interrupts its read/modify/write sequence. *)
  records["Append", {tag, FreeQ[stack, PreemptProtect], previous === context}]];

(* Exercise the actual Print output-stream path without a notebook dependency. *)
DefineOutputStreamMethod["CWorkerCallbackTest", {
  "ConstructorFunction" -> Function[{name, append, caller, options}, {True, 0}],
  "WriteFunction" -> Function[{state, bytes}, record["Print", None];
    printed["Append", bytes]; {Length[bytes], state + Length[bytes]}],
  "FlushFunction" -> Function[state, {Null, state}],
  "StreamPositionFunction" -> Function[state, {state, state}],
  "CloseFunction" -> Function[Null]
}];
stream = OpenWrite[Method -> "CWorkerCallbackTest"];
w = launch[];
Block[{$Output = {stream}},
  Do[cRun[w, MySymbol[k], Print], {k, 50}];
  finished = await[cWorkerInformation[w]["PendingRequests"] === 0 && printed["Length"] >= 50];
];
Close[stream];
check["repeated Print callbacks finish outside protected native operations",
  finished && Length[snapshots] >= 50 && And @@ Flatten[snapshots[[All, {2, 3}]]]];
cKill[w]; records["DropAll"];

w = launch[(record["Crash", #])&];
cRun[w, NoSuchCallback[1], None, (record["Failure", #])&];
check["crash and terminal failure callbacks restore the caller's context",
  await[Length[snapshots] === 2] && snapshots[[All, 1]] === {"Crash", "Failure"} &&
  And @@ Flatten[snapshots[[All, {2, 3}]]]];
cKill[w]; records["DropAll"];

w = launch[(record["SubmissionCrash", #])&];
(* Stop the native child without changing wrapper state to force submit failure. *)
CoffeeLiqueur`CWorker`Private`inContext[w[[1]], CoffeeLiqueur`CWorker`Private`llStop[]];
id = cRun[w, MySymbol[1], None, (record["SubmissionFailure", #])&];
check["submission failure callbacks run outside cRun's protected section",
  IntegerQ[id] && snapshots[[All, 1]] === {"SubmissionCrash", "SubmissionFailure"} &&
  And @@ Flatten[snapshots[[All, {2, 3}]]]];
cKill[w]; records["DropAll"];

w = launch[];
cRun[w, MyDelay[5000, MySymbol[1]], None, (record["Cancelled", #])&];
cRun[w, MySymbol[2], None, (record["Cancelled", #])&];
cKill[w];
check["cancellation callbacks run after release without blocking preemption",
  Length[snapshots] === 2 && And @@ Flatten[snapshots[[All, {2, 3}]]]];
Scan[cKill, handles];
CoffeeLiqueur`CWorker`Private`llSelectContext[0];
CoffeeLiqueur`CWorker`Private`llFreeContext[context];
check["callback scopes retain no worker state or deferred action list",
  Names["CoffeeLiqueur`CWorker`Private`worker$*"] === {} &&
  !ValueQ[CoffeeLiqueur`CWorker`Private`callbackActions]];
Print["Passed ", checks, " callback scope checks."];
