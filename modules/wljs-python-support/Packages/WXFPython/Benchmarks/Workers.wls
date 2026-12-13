(* Run with wolframscript -file Benchmarks/Workers.wls.
   A sibling WXFC checkout enables the optional C comparison. *)
root = DirectoryName[DirectoryName[$InputFileName]];
PacletDirectoryLoad[root];
Needs["CoffeeLiqueur`PyWorker`"];
cRoot = FileNameJoin[{DirectoryName[root], "WXFC"}];
compare = FileExistsQ[FileNameJoin[{cRoot, "PacletInfo.wl"}]];
If[compare,
  PacletDirectoryLoad[cRoot];
  Needs["CoffeeLiqueur`CWorker`"]];
$HistoryLength = 0;
capacity = 40*1024^2;
cleanup[] := Null;
fail[reason_] := (Print["Benchmark failed ", Short[reason, 3]]; cleanup[]; Exit[1]);
waitPause = 0.;
SetAttributes[await, HoldFirst];
await[condition_] := Module[{deadline = AbsoluteTime[] + 30},
  While[!TrueQ[condition] && AbsoluteTime[] < deadline, Pause[waitPause]];
  If[!TrueQ[condition], fail["callback timeout"]]];

(* Stamp callback entry, excluding result checks and any remaining Pause. *)
trial[call_, expr_, expected_] := Module[{start, finish, submitted, id, value},
  start = AbsoluteTime[];
  id = call[worker, expr, Function[x, finish = AbsoluteTime[]; value = x], fail];
  submitted = AbsoluteTime[];
  If[!IntegerQ[id], fail[id]];
  await[ValueQ[finish]];
  If[value =!= expected, fail[{"unexpected result", value}]];
  N[10^6 {finish - start, submitted - start}]];
measure[label_, call_, expr_, expected_, n_] := Module[{samples, times},
  Do[trial[call, expr, expected], {3}];
  samples = Table[trial[call, expr, expected], {n}];
  times = samples[[All,1]];
  Print[label, "  n=", n, "  median_us=", Median[times],
    "  p95_us=", Quantile[times,.95], "  submit_us=", Median[samples[[All,2]]]]];

batch[call_, n_] := Module[{start, finish, count = 0, bad = False, ids},
  start = AbsoluteTime[];
  PreemptProtect[ids = Table[call[worker, MySymbol[k],
    Function[x, ++count; If[count === n, finish = AbsoluteTime[]]; If[x =!= count, bad = True]], fail], {k,n}]];
  If[!VectorQ[ids, IntegerQ], fail[ids]];
  await[count === n];
  If[bad, fail["queue order"]];
  N[n/(finish - start)]];

startPython[] := pyLaunch["BufferSize" -> capacity, "Packages" -> {"numpy"}];
startC[] := cLaunch[Automatic, None, "BufferSize" -> capacity, "MaxQueueBytes" -> Infinity];
runBenchmarks[title_, launch_, call_, kill_, info_, python_] := Module[
  {times, start, version, source, data, rates, elapsed, count},
  Print["\n", title];
  cleanup[] := kill[worker];
  (* Prime library and dependency caches before timing process startup. *)
  worker = launch[]; If[FailureQ[worker], fail[worker]]; kill[worker];
  times = Table[
    start = AbsoluteTime[]; worker = launch[];
    elapsed = 1000 (AbsoluteTime[] - start);
    If[FailureQ[worker], fail[worker]];
    If[i < 5, kill[worker]]; elapsed, {i,5}];
  Print["Launch median_ms=", N[Median[times]], "  n=5"];
  If[python,
    source = "
import sys, numpy as np
core.MySymbol = lambda args, env: interpretate(args[0], env)
core.MySymbol1 = lambda args, env: sum(interpretate(x, env) for x in args)
core.MySymbol2 = core.MySymbol
core.ArraySum = lambda args, env: interpretate(args[0], env).sum()
core.ScaleArray = lambda args, env: interpretate(args[0], env) * 2
[sys.version.split()[0], np.__version__]";
    If[!IntegerQ[pyExec[worker,source,(version = #)&,fail]], fail["setup"]];
    await[ValueQ[version]]; Print["Python / NumPy ", version]];
  Do[trial[call, MySymbol[42], 42], {50}];
  Block[{waitPause = .001},
    measure["Scalar identity (1 ms yield)", call, MySymbol[42], 42, 500]];
  measure["Scalar identity (zero yield)", call, MySymbol[42], 42, 1000];
  measure["Nested addition", call, MySymbol1[1,2,MySymbol1[3,4,5]], 15, 500];
  If[python, measure["pyExec expression", pyExec, "6 * 7", 42, 300]];
  rates = Table[batch[call,1000], {5}];
  Print["Queued scalar median_calls_per_s=", Median[rates], "  5 batches of 1000"];
  Do[
    data = N[Range[size]];
    If[!Developer`PackedArrayQ[data], fail["unpacked array"]];
    count = Which[size <= 10000, 200, size <= 1000000, 50, True, 25];
    measure[ToString[8 size] <> " B echo", call, MySymbol2[data], data, count];
    If[python,
      measure[ToString[8 size] <> " B sum", call, ArraySum[data], N[size (size+1)/2], count];
      measure[ToString[8 size] <> " B scale", call, ScaleArray[data], 2. data, count]],
    {size, {10000, 1000000, 4000000}}];
  If[info[worker]["PendingRequests"] =!= 0 || info[worker]["Restarts"] =!= 0,
    fail["unexpected worker state"]];
  kill[worker]; cleanup[] := Null];
Print[$Version, "  ", $SystemID, "  Buffer bytes per direction ", capacity];
runBenchmarks["WXFPython", startPython, pyRun, pyKill, pyWorkerInformation, True];
If[compare, runBenchmarks["WXFC", startC, cRun, cKill, cWorkerInformation, False]];
Print["All results validated."];
