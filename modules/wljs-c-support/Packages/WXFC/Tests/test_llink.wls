Get[FileNameJoin[{DirectoryName[$InputFileName], "test_llink_platform.wl"}]];
Get[FileNameJoin[{DirectoryName[$InputFileName, 2], "Kernel", "llink.wl"}]];
checks = 0;
check[label_, condition_] := If[TrueQ[condition], checks++; Print["PASS ", label],
  Print["FAIL ", label, ": ", condition]; Quiet[llRelease[]]; Exit[1]];
SetAttributes[failed, HoldAll];
failed[expression_] := MatchQ[Quiet[expression], _LibraryFunctionError];
finish[timeout_] := Module[{status = llWait[timeout]},
  If[MemberQ[{2, 3, 4}, status], llAcknowledge[llRequestID[]]];
  status
];

n = 65539; (* Also tests a final partial page. *)
page = llPageSize[];
input = ByteArray[ConstantArray[7, n + 2 page]];
output = ByteArray[ConstantArray[99, n + 2 page]];
check["undersized arrays rejected", failed[llBind[ByteArray[{1}], ByteArray[{2}], n]]];
check["same array rejected", failed[llBind[input, input, n]]];
range = llBind[input, output, n];
check["bound interior pages", MatchQ[range, {_Integer, _Integer, n}]];
{inputFirst, outputFirst, length} = range;
check["duplicate binding rejected", failed[llBind[input, output, n]]];
check["missing executable handled", failed[llStart["/no/such/llink-worker"]]];
pid = llStart[llinkWorker];
check["spawn and mapping handshake", IntegerQ[pid] && pid > 0];
check["ready", finish[0] === 0];
check["duplicate spawn rejected", failed[llStart[llinkWorker]]];
check["submit", llSubmit[1, 5, 400] === 1];
check["busy submission rejected", failed[llSubmit[2, 1, 0]]];
check["timeout leaves worker running", finish[10] === 1];
check["WL can read while job runs", output[[outputFirst]] === 99];
Pause[1]; (* Deliberately do not call host code before reading the result. *)
If[llZeroCopy[] === 1,
  check["zero-copy visibility before Wait", output[[outputFirst]] === 12 && output[[outputFirst + n - 1]] === 12],
  check["Windows output waits for synchronization", output[[outputFirst]] === 99]];
check["completion notification", finish[5000] === 2 && llDetail[] === 0];
expected = ConstantArray[99, n + 2 page];
expected[[outputFirst ;; outputFirst + n - 1]] = ConstantArray[12, n];
check["exact output and unchanged padding", Normal[output] === expected];
check["input unchanged", Normal[input] === ConstantArray[7, n + 2 page]];
check["reuse worker", llSubmit[2, 31, 0] === 1 && finish[-1] === 2 && output[[outputFirst]] === 31];
check["worker signal reported", llSubmit[3, 0, 0] === 1 && finish[5000] === 4 && llDetail[] === crashCode];
check["WL survives and output persists", output[[outputFirst]] === 31 && 2 + 2 === 4];
check["restart with same arrays", IntegerQ[llStart[llinkWorker]]];
check["input OS protection faults in worker", llSubmit[5, 0, 0] === 1 && finish[5000] === 4 && MemberQ[If[testWindows, {crashCode}, {10, 11}], llDetail[]]];
check["input still intact after fault", input[[inputFirst]] === 7];
check["restart after protection fault", IntegerQ[llStart[llinkWorker]]];
check["normal nonzero exit reported", llSubmit[4, 17, 0] === 1 && finish[5000] === 3 && llDetail[] === 17];
check["start after normal exit", IntegerQ[llStart[llinkWorker]]];
check["cancel sleeping worker", llSubmit[1, 1, 10000] === 1 && llStop[] === 5];
check["binding survives stop", IntegerQ[llStart[llinkWorker]] && llSubmit[1, 8, 0] === 1 && finish[5000] === 2];
check["updated output", output[[outputFirst]] === 15];
Clear[input]; (* Library must keep its own Shared reference alive. *)
check["retained input survives Clear", llSubmit[1, 9, 0] === 1 && finish[5000] === 2 && output[[outputFirst]] === 16];
check["release active worker and binding", llRelease[] === 0];
check["WL output survives release", output[[outputFirst]] === 16];
check["release is idempotent", llRelease[] === 0];
Do[
  input = ByteArray[ConstantArray[k, n + 2 page]];
  output = ByteArray[ConstantArray[0, n + 2 page]];
  range = llBind[input, output, n];
  check["rebind/restart cycle " <> ToString[k], ListQ[range] && IntegerQ[llStart[llinkWorker]] &&
    llSubmit[1, 2, 0] === 1 && finish[5000] === 2 && output[[range[[2]]]] === k + 2 && llRelease[] === 0],
  {k, 1, 10}];
input = ByteArray[ConstantArray[3, n + 2 page]];
output = ByteArray[ConstantArray[0, n + 2 page]];
llBind[input, output, n];
pid = llStart[llinkWorker];
llSubmit[1, 1, 10000];
LibraryUnload[llinkLibrary];
check["unload kills and reaps busy worker", !alive[pid]];
Print["Passed ", checks, " LibraryLink integration checks."];
