directory = DirectoryName[$InputFileName, 2];
Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]];
exe = CoffeeLiqueur`CWorker`Private`llinkWorker;
checks = 0; handles = {};
check[label_, condition_] := If[TrueQ[condition], ++checks; Print["PASS ", label],
  Print["FAIL ", label, ": ", condition]; Scan[cKill, handles]; Exit[1]];
SetAttributes[await, HoldFirst];
await[condition_, seconds_:5] := Module[{end = AbsoluteTime[] + seconds},
  While[!TrueQ[condition] && AbsoluteTime[] < end, Pause[.01]]; TrueQ[condition]];
launch[args___] := Module[{w = cLaunch[exe, args]}, AppendTo[handles, w]; w];
Get[FileNameJoin[{directory, "Tests", "test_llink_platform.wl"}]];
check["invalid options rejected", FailureQ[cLaunch[exe, None, "BufferSize" -> 0]]];
check["missing executable rejected", FailureQ[cLaunch["/no/such/worker"]]];
check["failed spawn releases allocated worker state", FailureQ[cLaunch["/dev/null"]] && Names["CoffeeLiqueur`CWorker`Private`worker$*"] === {}];
results1 = {}; results2 = {}; errors = {}; crashes = {};
w1 = launch[(AppendTo[crashes, #])&, "BufferSize" -> 65536];
w2 = launch["BufferSize" -> 65536];
pid1 = cWorkerInformation[w1]["PID"]; pid2 = cWorkerInformation[w2]["PID"];
check["two independent live processes", MatchQ[w1, _cWorker] && MatchQ[w2, _cWorker] && pid1 =!= pid2 && alive[pid1] && alive[pid2]];
start = AbsoluteTime[];
{submitTime, first} = AbsoluteTiming[cRun[w1, MyDelay[600, MySymbol[33]], (AppendTo[results1, #])&, (AppendTo[errors, #])&]];
second = cRun[w1, MySymbol[21], (AppendTo[results1, #])&, (AppendTo[errors, #])&];
cRun[w2, MyDelay[600, MySymbol[99]], (AppendTo[results2, #])&, (AppendTo[errors, #])&];
check["submission is nonblocking and second call queues", submitTime < .3 && {first, second} === {1, 2} && cWorkerInformation[w1]["QueuedRequests"] === 1];
check["two workers complete concurrently", await[Length[results1] === 2 && Length[results2] === 1] && AbsoluteTime[] - start < 1.15];
check["FIFO and separate result routing", results1 === {33, 21} && results2 === {99} && errors === {}];
check["same child reused and queue payloads released", cWorkerInformation[w1]["PID"] === pid1 && cWorkerInformation[w1]["PendingRequests"] === 0 && cWorkerInformation[w1]["RetainedRequestBytes"] === 0];
(* Snapshot the expression once, at submission. *)
x = 42; cRun[w1, MyDelay[100, MySymbol[x]], (AppendTo[results1, #])&]; x = 7;
check["request values captured at submission", await[Length[results1] === 3] && Last[results1] === 42];
check["oversized input returns Failure without acceptance", FailureQ[cRun[w1, MySymbol[StringRepeat["x", 70000]], Identity]]];
(* Thousands of queue entries must not accumulate completed payloads. *)
fifo = {}; Do[cRun[w1, MySymbol[k], (AppendTo[fifo, #])&, (AppendTo[errors, #])&], {k, 1, 300}];
check["300 queued requests preserve order", await[Length[fifo] === 300, 10] && fifo === Range[300]];
check["completed queue is empty", cWorkerInformation[w1]["RetainedRequestBytes"] === 0 && cWorkerInformation[w1]["PendingRequests"] === 0];
(* Per-worker cancellation cannot disrupt another worker. *)
cancel = {}; cRun[w1, MyDelay[5000, MySymbol[1]], Identity, (AppendTo[cancel, #])&];
cRun[w1, MySymbol[2], Identity, (AppendTo[cancel, #])&]; cKill[w1];
check["kill reaps process and cancels all accepted calls once", !alive[pid1] && Length[cancel] === 2 && And @@ (MatchQ[#, Failure["Cancelled", _]]& /@ cancel)];
check["killed handles cannot submit and kill is idempotent", FailureQ[cRun[w1, MySymbol[1], Identity]] && cKill[w1] === Null];
cRun[w2, MySymbol[100], (AppendTo[results2, #])&];
check["killing worker leaves other worker usable", await[Length[results2] === 2] && Last[results2] === 100 && cWorkerInformation[w2]["PID"] === pid2];
(* Queue limits include the active request count; byte limit counts retained WXF. *)
limited = launch[None, "MaxQueueLength" -> 2, "MaxQueueBytes" -> 1000];
cRun[limited, MyDelay[5000, MySymbol[1]], Identity]; cRun[limited, MySymbol[2], Identity];
check["bounded request count", MatchQ[cRun[limited, MySymbol[3], Identity], Failure["QueueFull", _]]]; cKill[limited];
limited = launch[None, "MaxQueueBytes" -> 16];
check["bounded serialized memory", MatchQ[cRun[limited, MySymbol[StringRepeat["a",100]], Identity], Failure["QueueBytesExceeded", _]]]; cKill[limited];
(* Kill a running job; retry same serialized command before later requests. *)
r = {}; e = {}; crashes = {};
w = launch[(AppendTo[crashes, #])&, "AutoRestart" -> True];
old = cWorkerInformation[w]["PID"];
j1 = cRun[w, MyDelay[200, MySymbol[123]], (AppendTo[r, #])&, (AppendTo[e, #])&];
j2 = cRun[w, MySymbol[456], (AppendTo[r, #])&, (AppendTo[e, #])&]; kill[old];
check["automatic restart retries before advancing queue", await[Length[r] === 2] && r === {123,456} && e === {} && Length[crashes] === 1];
check["crash callback identifies retry and stable request ID", crashes[[1]]["RequestID"] === j1 && TrueQ[crashes[[1]]["Retrying"]] && cWorkerInformation[w]["PID"] =!= old];
(* Crash immediately before submission; hold event dispatch to test submit failure. *)
r = {}; crashes = {};
PreemptProtect[kill[cWorkerInformation[w]["PID"]]; Pause[.02]; cRun[w, MySymbol[789], (AppendTo[r,#])&, (AppendTo[e,#])&]];
check["death during submission recovers and retries", await[r === {789}] && Length[crashes] === 1 && TrueQ[crashes[[1]]["Retrying"]] && crashes[[1]][[1]] === "SubmissionFailed"];
(* Poison request deterministically aborts checked worker; bounded retry, then advance. *)
r = {}; e = {}; crashes = {};
cRun[w, NoSuchCFunction[1], (AppendTo[r,#])&, (AppendTo[e,#])&];
cRun[w, MySymbol[55], (AppendTo[r,#])&, (AppendTo[e,#])&];
check["poison request fails once after bounded retry", await[Length[e] === 1 && r === {55}] && Length[crashes] === 2 && crashes[[1]]["Retrying"] === True && crashes[[2]]["Retrying"] === False];
check["terminal callback reports final attempt", e[[1]]["Attempt"] === 2]; cKill[w];
(* Restart failure is terminal for every accepted request, with no silent queue. *)
temporary = CreateTemporary[]; DeleteFile[temporary];
If[testWindows, temporary = temporary <> ".exe"]; CopyFile[exe, temporary];
If[!testWindows, RunProcess[{"/bin/chmod", "u+x", temporary}]];
e={}; crashes={}; w=cLaunch[temporary,(AppendTo[crashes,#])&,"AutoRestart"->True]; AppendTo[handles,w];
cRun[w,MyDelay[5000,MySymbol[1]],Identity,(AppendTo[e,#])&];
cRun[w,MySymbol[2],Identity,(AppendTo[e,#])&];
PreemptProtect[kill[cWorkerInformation[w]["PID"]]; DeleteFile[temporary]];
check["failed restart drains all accepted requests", await[Length[e]===2] && Length[crashes]===1 && crashes[[1]]["Restarted"]===False && cWorkerInformation[w]["State"]==="Failed"]; cKill[w];
(* Restart without replay, keeping later jobs. *)
r={}; e={}; w=launch[None, "AutoRestart"->True, "RetryFailedCommand"->False];
cRun[w, MyDelay[5000,MySymbol[1]], (AppendTo[r,#])&, (AppendTo[e,#])&];
cRun[w, MySymbol[2], (AppendTo[r,#])&, (AppendTo[e,#])&]; kill[cWorkerInformation[w]["PID"]];
check["restart can skip failed command and continue", await[r === {2} && Length[e] === 1]]; cKill[w];
(* With restart disabled, drain terminal errors instead of hanging queued calls. *)
e={}; crashes={}; w=launch[(AppendTo[crashes,#])&];
cRun[w, MyDelay[5000,MySymbol[1]], Identity, (AppendTo[e,#])&];
cRun[w, MySymbol[2], Identity, (AppendTo[e,#])&]; kill[cWorkerInformation[w]["PID"]];
check["disabled restart fails running and queued calls", await[Length[e] === 2] && Length[crashes] === 1 && cWorkerInformation[w]["State"] === "Failed"];
check["failed worker rejects new calls", FailureQ[cRun[w,MySymbol[3],Identity]]]; cKill[w];
(* Bound idle crash/restart loops too. *)
crashes={}; w=launch[(AppendTo[crashes,#])&, "AutoRestart"->True,"MaxRestarts"->1];
kill[cWorkerInformation[w]["PID"]];
check["idle worker crash is reported and recovered", await[Length[crashes] === 1] && crashes[[1]]["RequestID"] === None && cWorkerInformation[w]["State"] === "Idle"];
kill[cWorkerInformation[w]["PID"]];
check["total restart budget is enforced", await[Length[crashes] === 2] && cWorkerInformation[w]["State"] === "Failed"]; cKill[w];
(* Callback reentrancy, failures, and killing with completion already queued. *)
r={}; w=launch[];
cRun[w, MySymbol[1], Function[value, AppendTo[r,value]; cRun[w,MySymbol[2],(AppendTo[r,#])&]]];
check["result callback can submit to same worker", await[r === {1,2}]];
cRun[w,MySymbol[3],(Throw["callback throw"])&];
cRun[w,MySymbol[4],(AppendTo[r,#])&];
check["callback throw cannot strand queue", await[r === {1,2,4}]];
cRun[w,MySymbol[5],(Abort[])&];
cRun[w,MySymbol[6],(AppendTo[r,#])&];
check["callback abort cannot strand queue", await[r === {1,2,4,6}]];
e={}; PreemptProtect[cRun[w,MySymbol[7],(cKill[w])&];
cRun[w,MyDelay[5000,MySymbol[8]], Identity,(AppendTo[e,#])&]];
check["callback may kill worker with next job running", await[Length[e]===1] && MatchQ[e[[1]],Failure["Cancelled",_]]];
(* Crash handler may cancel a newly restarted worker and its retry. *)
e={}; w=launch[(cKill[w])&,"AutoRestart"->True];
cRun[w,MyDelay[5000,MySymbol[1]],Identity,(AppendTo[e,#])&]; kill[cWorkerInformation[w]["PID"]];
check["crash callback may kill its own worker safely", await[Length[e]===1] && MatchQ[e[[1]],Failure["Cancelled",_]]];
(* Simultaneous array payloads expose accidental cross-context buffer routing. *)
r1={}; r2={}; a=launch["BufferSize"->262144]; b=launch["BufferSize"->262144];
aa=Developer`ToPackedArray[Range[10000]]; bb=Developer`ToPackedArray[N[Range[7000]]];
Do[cRun[a,MySymbol2[aa],(AppendTo[r1,#===aa])&]; cRun[b,MySymbol2[bb],(AppendTo[r2,#===bb])&],{20}];
check["concurrent buffers and lengths stay isolated", await[Length[r1]===20 && Length[r2]===20] && And@@Join[r1,r2]];
cKill[a]; cKill[b];
(* Context zero remains independent even with raw functions loaded globally. *)
Get[FileNameJoin[{directory, "Kernel", "llink.wl"}]];
rawInput=llNewBuffer[65536+2 llPageSize[]]; rawOutput=llNewBuffer[65536+2 llPageSize[]];
rawRange=llBind[rawInput,rawOutput,65536]; rawResult=Null;
rawTask=llOnEvent[Function[{task,event,data},If[event==="Completed",rawResult=llReadResult[rawOutput,rawRange[[2]],data[[1]]]]]];
llStart[llinkWorker]; llSubmitWXF[ExportByteArray[MySymbol[12345],"WXF",PerformanceGoal->"Speed"]];
cRun[w2,MySymbol[101],(AppendTo[results2,#])&];
check["default raw context coexists with queued workers", await[rawResult===12345 && Last[results2]===101] && cWorkerInformation[w2]["PID"]===pid2];
llRelease[];
(* All unique state symbols (and their buffers) are removed on kill. *)
Scan[cKill, handles];
check["all worker state and queues freed", Length[Names["CoffeeLiqueur`CWorker`Private`worker$*"]] === 0];
(* Native library unload must reap every context, not only the selected one. *)
a=launch[]; b=launch[];
pids=cWorkerInformation[#]["PID"]& /@ {a,b};
cRun[a,MyDelay[5000,MySymbol[1]],Identity]; cRun[b,MyDelay[5000,MySymbol[2]],Identity];
LibraryUnload[CoffeeLiqueur`CWorker`Private`llinkLibrary];
check["library unload reaps all live native contexts", And@@(!alive[#]& /@ pids)];
Print["Passed ", checks, " queued multi-worker checks. Submission: ", submitTime, " seconds."];
