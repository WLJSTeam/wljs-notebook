BeginPackage["CoffeeLiqueur`PyWorker`"];

pyLaunch::usage =
	"pyLaunch[] starts a persistent system Python. pyLaunch[onCrash] or pyLaunch[path, onCrash, opts] registers a crash callback. The OnEvent handler receives the arguments of EventFire for each Python worker event. Missing Python returns $Failed.";

pyExec::usage =
	"pyExec[worker, source, onResult, onError, \"WorkingDirectory\" -> dir] queues Python code. Its globals persist. Use \"OnNewSymbols\" -> handler to receive the list of names added to core by this execution. Set \"SeparateOutput\" -> True to receive {printedText, result}, or use \"Display\" for {ordered MIME outputs, remaining printed text, result}. Returns a request ID.";

pyRun::usage =
	"pyRun[worker, expression, onResult, onError] queues an expression for Python dispatch and returns its request ID. With one live worker, pyRun[expression, onResult, onError] also works.";

pyInterrupt::usage =
	"pyInterrupt[worker] requests a KeyboardInterrupt for the current job without terminating Python. pyInterrupt[worker, id] only targets that active request. Returns True if sent, False if there is no matching job or it was already signalled.";

pyKill::usage =
	"pyKill[worker] stops Python, releases shared memory and reports cancellation to pending callbacks.";

pyWorker::usage =
	"pyWorker[id] identifies a Python session.";

pyWorkerInformation::usage =
	"pyWorkerInformation[worker] returns the interpreter path, process, queue and transport state.";

pyRun::callback =
	"A callback aborted or threw an uncaught value. The queue remains usable.";

Options[pyLaunch] = {
	"OnCrash" -> None,
	"OnEvent" -> None,
	"AutoInstall" -> True,
	"Packages" -> {},
	"BufferSize" -> 64 * 1024 * 1024,
	"MaxQueueLength" -> 1024,
	"MaxQueueBytes" -> Infinity,
	"AutoRestart" -> False,
	"RetryFailedCommand" -> False,
	"MaxRetries" -> 1,
	"MaxRestarts" -> 10
};

Options[pyExec] = {
	"WorkingDirectory" -> Automatic,
	"SeparateOutput" -> False,
	"OnNewSymbols" -> None
};

Begin["`Private`"];

kernelDirectory = DirectoryName[$InputFileName];
rootDirectory = DirectoryName[kernelDirectory];
entryPoint = FileNameJoin[{rootDirectory, "Python", "worker.py"}];

Get[FileNameJoin[{kernelDirectory, "Transport.wl"}]];
Get[FileNameJoin[{kernelDirectory, "Queue.wl"}]];
Get[FileNameJoin[{kernelDirectory, "Dependencies.wl"}]];
Get[FileNameJoin[{kernelDirectory, "Session.wl"}]];

End[];
EndPackage[];
