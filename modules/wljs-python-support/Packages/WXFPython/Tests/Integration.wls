root = DirectoryName[DirectoryName[$InputFileName]];
PacletDirectoryLoad[root];
Needs["CoffeeLiqueur`PyWorker`"];
handles = {}; checks = 0;
check[label_, value_] := If[TrueQ[value], ++checks; Print["PASS ", label],
  Print["FAIL ", label, " ", Short[value, 3]]; Scan[pyKill, handles]; Exit[1]];
SetAttributes[await, HoldFirst];
await[test_] := Module[{end = AbsoluteTime[] + 15},
  While[!TrueQ[test] && AbsoluteTime[] < end, Pause[.005]]; TrueQ[test]];
launch[args___] := Module[{w = pyLaunch[args]},
  If[!MatchQ[w, _pyWorker], Print[w]; Exit[1]]; AppendTo[handles, w]; w];
(* A synchronous adapter only for test assertions. *)
request[f_, w_, data_, opts___] := Module[{answer, id},
  id = f[w, data, (answer = #)&, (answer = #)&, opts];
  If[FailureQ[id], Return[id]];
  If[await[ValueQ[answer]], answer, Print["Timeout ", id]; Exit[1]]];
run[data_] := request[pyRun, worker, data];
execute[source_, opts___] := request[pyExec, worker, source, opts];

raised = {};
onEvent[args__] := AppendTo[raised, {args}];
onEvent["interrupt", True] := pyInterrupt[worker];
worker = launch["OnEvent" -> onEvent, "Packages" -> {"numpy"}, "BufferSize" -> 16 * 1024^2];
check["NumPy available at launch", TrueQ[execute["import numpy as np; np.__version__ != ''"]]];
check["events preserve payload, topic order and cell result",
  execute["kernel.io.fire('π', {'raw': bytes([0,255]), 'nested': [None, False]}); kernel.io.fire('π', 0, '進捗'); kernel.io.poke('π'); 42"] === 42 &&
  raised === {{"π", <|"raw" -> ByteArray[{0,255}], "nested" -> {Null, False}|>}, {"π", "進捗", 0}, {"π", True}}];
check["event handler can interrupt the running request",
  MatchQ[execute["import time; kernel.io.poke('interrupt'); time.sleep(30)"], Failure["Interrupted", _]]];
check["events emitted before an exception survive",
  FailureQ[execute["kernel.io.fire('failed', None); raise RuntimeError('bad')"]] && Last[raised] === {"failed", Null}];
check["events use the result codec for packed arrays",
  execute["kernel.io.fire('array', np.arange(100000))"] === Null && Last[raised] === {"array", Range[0,99999]}];
raised = {};
check["timer delivers its payload while the worker waits for the next command",
  execute["from threading import Timer\nfrom datetime import datetime\nTimer(5.0, lambda: kernel.io.fire('pyTimer', datetime.now().strftime('%Y-%m-%d %H:%M:%S'))).start()"] === Null &&
  pyWorkerInformation[worker]["State"] === "Idle" &&
  await[MatchQ[raised, {{"pyTimer", _String}}]] &&
  StringMatchQ[raised[[1, 2]], RegularExpression["[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"]]];
check["concurrent events arrive once each alongside the result",
  execute["from concurrent.futures import ThreadPoolExecutor\nwith ThreadPoolExecutor(4) as pool:\n    list(pool.map(lambda i: kernel.io.fire('thread', i), range(100)))\n17"] === 17 &&
  Sort[Cases[raised, {"thread", i_} :> i]] === Range[0,99]];
check["printed output", execute["print('hello')"] === "hello\n"];
check["printed output and result", execute["print('a'); 2+2"] === <|"Output"->"a\n", "Result"->4|>];
check["separate stdout preserves dictionary keys",
  execute["{'Output':'user', 'Result':6}", "SeparateOutput"->True] === {"", <|"Output"->"user","Result"->6|>} &&
  execute["print('hello'); {'count':3}", "SeparateOutput"->True] === {"hello\n", <|"count"->3|>}];
check["unsupported value", execute["object()"] === "[object]"];
check["display payload and trailing result",
  execute["print('start'); display({'image/png': bytes([137,80,78,71])}, raw=True); 42",
    "SeparateOutput" -> "Display"] === {{{"text/plain", "start\n"}, {"image/png", ByteArray[{137,80,78,71}]}}, "", 42}];
check["display survives a later cell error",
  MatchQ[execute["display({'text/markdown': '**ok**'}, raw=True); raise ValueError('bad')",
    "SeparateOutput" -> "Display"], Failure["PythonError", KeyValuePattern["DisplayOutput" -> {{"text/markdown", "**ok**"}}]]]];
check["persistent definitions", execute["
factor = 5
def my_symbol(args, env):
    a = interpretate(args[0], env)
    b = interpretate(args[1], env)
    return a * factor + b
def summarize(args, env):
    data = np.asanyarray(interpretate(args[0], env))
    return {'mean': data.mean(), 'doubled': data * 2}
core.SummarizeData = summarize
core.MySymbol = my_symbol
core.FirstOnly = lambda args, env: interpretate(args[0], env)
core.Info = lambda args, env: [args[0].flags.writeable, args[0].flags.owndata, list(args[0].shape)]
core.FromScope = lambda args, env: interpretate(args[0], {'scope': {'LocalX': lambda a,e: 12}})
"] === Null];
check["SummarizeData literal List",
  run[SummarizeData[{1, 2, 3, 4, 5}]] === <|"mean" -> 3., "doubled" -> {2, 4, 6, 8, 10}|>];
check["SummarizeData packed Range",
  run[SummarizeData[Range[1000]]] === <|"mean" -> 500.5, "doubled" -> 2 Range[1000]|>];
(* Each reply carries the additions made by that request, including an empty list. *)
events = CreateDataStructure["DynamicArray"];
record[tag_] := Function[value, events["Append", {tag, value}]];
pyExec[worker, "
ordinary_global = 1
core.Second = core.FirstOnly
setattr(core, 'Demo`First', core.FirstOnly)
core.Temporary = core.FirstOnly
del core.Temporary
42", record["result"], Print, "OnNewSymbols" -> record["first"]];
pyExec[worker, "core.Second = core.MySymbol", None, Print, Directory[],
  "OnNewSymbols" -> record["second"]];
check["queued core additions are local to each exec",
  await[events["Length"] === 3] && events["Elements"] === {
    {"result", 42}, {"first", {"Second", "Demo`First"}}, {"second", {}}
  }];
check["failed exec only calls error handler",
  FailureQ[execute["raise ValueError('bad')", "OnNewSymbols" -> record["unexpected"]]] &&
  events["Length"] === 3];
check["lazy nested dispatch", run[MySymbol[2,FirstOnly[MySymbol[1,2],UnknownHead[]]]] === 17];
pyRun[MySymbol[2,3], (shortAnswer = #)&, Print];
check["single worker shorthand", await[shortAnswer === 13]];
check["bare symbol and scope", run[FromScope[LocalX]] === 12];
check["associations and scalar types", run[FirstOnly[<|"π" -> {True,False,Null,2^100,-3,2.25,1.+2. I,ByteArray[{0,1,255}]}, 9 -> MySymbol[2,1]|>]] ===
  <|"π" -> {True,False,Null,2^100,-3,2.25,1.+2. I,ByteArray[{0,1,255}]}, 9 -> 11|>];
check["Python traceback", MatchQ[run[MissingCallback[1]], Failure["PythonError", _]]];
check["exception recovery", FailureQ[execute["raise RuntimeError('oops')"]] && execute["factor"] === 5];
dir = CreateDirectory[]; Export[FileNameJoin[{dir, "example_local.py"}], "value=39", "Text"];
before = execute["import os; os.getcwd()"];
check["working directory and imports", execute["import example_local; example_local.value", "WorkingDirectory"->dir] === 39];
check["directory restored on error", FailureQ[execute["raise ValueError()", dir]] && execute["os.getcwd()"] === before];
DeleteDirectory[dir, DeleteContents->True];

data = ArrayReshape[N[Range[1000000]], {1000,1000}];
check["large input is a borrowed read-only view", run[Info[data]] === {False,False,{1000,1000}}];
result = run[FirstOnly[data]];
check["8 MB packed round trip", Developer`PackedArrayQ[result] && result === data];
check["NumPy noncontiguous output", execute["np.arange(12).reshape(3,4).T"] === Transpose[Partition[Range[0,11],4]]];
Do[
  arr = NumericArray[{{1,2},{3,4}}, type];
  result = run[FirstOnly[arr]];
  check["NumericArray " <> type, Head[result] === NumericArray && NumericArrayType[result] === type && Normal[result] === Normal[arr]],
  {type, {"Integer8","Integer16","Integer32","Integer64","UnsignedInteger8","UnsignedInteger16",
          "UnsignedInteger32","UnsignedInteger64","Real32","Real64","ComplexReal32","ComplexReal64"}}];
check["too large output", FailureQ[execute["np.zeros(3000000)"]] && execute["6"] === 6];
w2 = launch["AutoInstall" -> False, "BufferSize" -> 4096];
check["events without a handler leave the worker usable",
  request[pyExec, w2, "kernel.io.poke('unhandled'); 31"] === 31 && FreeQ[raised, "unhandled"]];
check["invalid event arguments and oversize payloads fail only the request",
  AllTrue[{"kernel.io.fire(3, None)", "kernel.io.fire('test', None, 3)", "kernel.io.fire('big', bytes(8192))"},
    FailureQ[request[pyExec, w2, #]] &] && request[pyExec, w2, "2"] === 2];
check["ambiguous shorthand", MatchQ[pyRun[MySymbol[1,2], Print, Print], Failure["WorkerRequired", _]]];
check["isolated session", FailureQ[request[pyExec, w2, "factor"]]];
check["pyRun handlers can fire typed array payloads",
  execute["core.EmitArray = lambda args, env: kernel.io.fire('typed', interpretate(args[0], env))"] === Null &&
  run[EmitArray[NumericArray[{2,3}, "Real32"]]] === Null &&
  Last[raised] === {"typed", NumericArray[{2,3}, "Real32"]}];
check["standard library round trip", request[pyRun, w2, NumericArray[{1,2}, "Real32"]] === NumericArray[{1,2}, "Real32"]];
check["oversized input", MatchQ[pyRun[w2, data, None], Failure["InputTooLarge", _]]];
answers = {};
Do[pyExec[w2, ToString[k], (AppendTo[answers,#])&, Print], {k, 30}];
check["queue order", await[Length[answers] === 30] && answers === Range[30]];
cancelled = {};
pyExec[w2,"import time; time.sleep(3)",None,(AppendTo[cancelled,#])&];
pyRun[w2,1,None,(AppendTo[cancelled,#])&];
pyKill[w2];
check["cancel active and queued", MatchQ[cancelled, {Failure["Cancelled",_],Failure["Cancelled",_]}]];
check["crash reported", FailureQ[execute["import os; os._exit(23)"]] && pyWorkerInformation[worker]["State"] === "Failed"];
Scan[pyKill, handles];
Print["Passed ", checks, " integration checks."];
