PacletDirectoryLoad[DirectoryName[DirectoryName[$InputFileName]]];
Needs["CoffeeLiqueur`PyWorker`"];
checks = 0; crashes = {}; errors = {}; results = {}; handles = {};
crash[info_] := AppendTo[crashes, info];
error[info_] := AppendTo[errors, info];
ok[x_] := AppendTo[results, x];
check[label_, test_] := If[TrueQ[test], ++checks; Print["PASS ", label],
  Print["FAIL ", label, " ", {crashes, errors, results}]; Scan[pyKill, handles]; Exit[1]];
SetAttributes[await, HoldFirst];
await[test_] := Module[{end = AbsoluteTime[] + 5},
  While[!TrueQ[test] && AbsoluteTime[] < end, Pause[.005]]; TrueQ[test]];
launch[args___] := Module[{w = pyLaunch[args]},
  check["launch", MatchQ[w, _pyWorker]]; AppendTo[handles, w]; w];
check["missing interpreter", pyLaunch[FileNameJoin[{$TemporaryDirectory,CreateUUID[]}], crash] === $Failed && crashes === {}];
check["missing automatic interpreter", Block[{CoffeeLiqueur`PyWorker`Private`findPython},
  CoffeeLiqueur`PyWorker`Private`findPython[] := Missing["Python"]; pyLaunch[crash]] === $Failed && crashes === {}];
w = launch[crash];
pid = pyWorkerInformation[w]["PID"];
check["idle", pyInterrupt[w] === False];
pyExec[w, "
import os, time
saved = 41
def spin(args, env):
    while True:
        pass
core.SpinForever = spin
os.getcwd()", ok, error];
check["setup", await[Length[results] === 1]];
directory = First[results];
id = pyExec[w, "time.sleep(60)", ok, error, "WorkingDirectory" -> $TemporaryDirectory];
next = pyExec[w, "[saved + 1, os.getcwd()]", ok, error];
Pause[.1];
check["queued job cannot be interrupted", pyInterrupt[w, next] === False];
check["interrupt pyExec", pyInterrupt[w, id] === True];
check["one interrupted callback and directory restored", await[Length[results] === 2] &&
  Last[results] === {42, directory} && MatchQ[errors, {Failure["Interrupted", _]}] &&
  First[errors]["RequestID"] === id];
id = pyRun[w, SpinForever[], ok, error];
Pause[.1];
check["interrupt pyRun", pyInterrupt[w] === True && await[Length[errors] === 2] &&
  Last[errors]["RequestID"] === id && Last[errors][[1]] === "Interrupted"];
check["same process", pyWorkerInformation[w]["PID"] === pid && crashes === {}];
Do[
  id = pyExec[w, "while True: pass", ok, error];
  sent = pyInterrupt[w, id];
  pyExec[w, "saved", ok, error];
  If[!TrueQ[sent && await[Length[results] === 2 + k] && Last[results] === 41 &&
     Length[errors] === 2 + k && Last[errors]["RequestID"] === id], check["race", False]],
  {k, 50}];
check["50 immediate interrupts preserve following jobs", crashes === {} && pyWorkerInformation[w]["PID"] === pid];
pyExec[w, "1/0", ok, error];
check["errors do not report crashes", await[Length[errors] === 53] && crashes === {}];
pyExec[w, "os._exit(23)", ok, error];
check["unexpected exit reports once", await[Length[crashes] === 1 && Length[errors] === 54] &&
  First[crashes]["Code"] === 23];
pyKill[w];
w = launch["OnCrash" -> crash, "AutoInstall" -> False];
pyExec[w, "import os; os._exit(0)", ok, error];
check["clean exit skips crash handler", await[Length[errors] === 55] && Length[crashes] === 1];
pyKill[w];
w = launch["OnCrash" -> crash, "AutoInstall" -> False];
pyExec[w, "import os; os._exit(19)", ok, error];
check["OnCrash option", await[Length[crashes] === 2] && Last[crashes]["Code"] === 19];
pyKill[w];
w = launch[Automatic, crash, "AutoInstall" -> False];
pyExec[w, "while True: pass", ok, error];
pyKill[w]; Pause[.05];
check["pyKill skips crash handler", Length[crashes] === 2 && Last[errors][[1]] === "Cancelled"];
If[$OperatingSystem =!= "Windows",
  w = launch[Automatic, crash, "AutoRestart" -> True, "AutoInstall" -> False];
  pid = pyWorkerInformation[w]["PID"];
  pyExec[w, "import os, signal; os.kill(os.getpid(), signal.SIGKILL)", ok, error];
  check["signal crash and restart", await[Length[crashes] === 3] &&
    MatchQ[Last[crashes], Failure["Crashed", _]] && Last[crashes]["Restarted"] === True &&
    pyWorkerInformation[w]["PID"] =!= pid];
  pyExec[w, "6 * 7", ok, error];
  check["restarted worker usable", await[Last[results] === 42] && Length[crashes] === 3]];
Scan[pyKill, handles];
Print["Passed ", checks, " interrupt and lifecycle checks."];
