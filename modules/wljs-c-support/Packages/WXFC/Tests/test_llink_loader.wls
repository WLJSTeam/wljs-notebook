directory = DirectoryName[$InputFileName, 2];
checks = 0;
check[label_, value_] := If[TrueQ[value], ++checks; Print["PASS ", label], Print["FAIL ", label, ": ", value, " ", llinkLoadResult]; Exit[1]];
Get[FileNameJoin[{directory, "Kernel", "llink.wl"}]];
bundledDirectory = FileNameJoin[{directory, "LibraryResources", $SystemID}];
bundledWorker = FileNameJoin[{bundledDirectory, llinkWorkerName}];
check["prebuilt host and worker selected from the platform directory",
  llinkLoadResult === True && llinkLibrary === FileNameJoin[{bundledDirectory, "llink" <> llinkExtension}] &&
  llinkWorker === bundledWorker && Head[llPageSize] === LibraryFunction];
check["platform capability reported", llZeroCopy[] === If[$OperatingSystem === "Windows", 0, 1]];
Quiet[Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]], General::shdw];
w = cLaunch[]; results = {};
check["default launch resolves bundled worker", MatchQ[w, _cWorker]];
cRun[w, MySymbol[42], (AppendTo[results, #])&];
Do[If[results =!= {}, Break[]]; Pause[.01], {300}];
check["bundled worker computes", results === {42}]; cKill[w];
fixture = CreateDirectory[];
Scan[CopyDirectory[FileNameJoin[{directory, #}], FileNameJoin[{fixture, #}]]&, {"Native", "Kernel"}];
Do[
  If[mode === "Corrupt",
    prebuilt = FileNameJoin[{fixture, "LibraryResources", $SystemID}];
    CreateDirectory[prebuilt, CreateIntermediateDirectories -> True];
    Export[FileNameJoin[{prebuilt, "llink" <> llinkExtension}], "deliberately invalid binary", "Text"];
    CopyFile[bundledWorker, FileNameJoin[{prebuilt, llinkWorkerName}]]];
  userbase = CreateDirectory[];
  Block[{$UserBaseDirectory = userbase}, Get[FileNameJoin[{fixture, "Kernel", "llink.wl"}]]];
  check[mode <> " prebuilt builds and loads from user cache", llinkLoadResult === True && StringStartsQ[llinkLibrary, userbase] && IntegerQ[llPageSize[]]];
  check[mode <> " fallback also builds executable", FileExistsQ[llinkWorker]];
  cached = llinkLibrary;
  Block[{$UserBaseDirectory = userbase, llinkCompiler = {"/definitely/missing/compiler"}},
    Get[FileNameJoin[{fixture, "Kernel", "llink.wl"}]]];
  check[mode <> " fallback cache needs no compiler", llinkLoadResult === True && llinkLibrary === cached];
  LibraryUnload[llinkLibrary]; DeleteDirectory[userbase, DeleteContents -> True],
  {mode, {"Missing", "Corrupt"}}];
userbase = CreateDirectory[];
Block[{$UserBaseDirectory = userbase, llinkCompiler = {"/definitely/missing/compiler"}},
  Get[FileNameJoin[{fixture, "Kernel", "llink.wl"}]]];
check["missing compiler returns an actionable Failure", MatchQ[llinkLoadResult, Failure["CompilerNotFound", _]]];
DeleteDirectory[fixture, DeleteContents -> True]; DeleteDirectory[userbase, DeleteContents -> True];
Print["Passed ", checks, " loader checks."];
