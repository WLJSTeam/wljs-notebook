directory = DirectoryName[$InputFileName, 2];
checks = 0;
check[label_, value_] := If[TrueQ[value], ++checks; Print["PASS ", label], Print["FAIL ", label, ": ", value, " ", llinkLoadResult]; Exit[1]];
Get[FileNameJoin[{directory, "Kernel", "llink.wl"}]];
check["prebuilt selected and all exports loaded", llinkLoadResult === True && StringContainsQ[llinkLibrary, FileNameJoin[{"LibraryResources", $SystemID}]] && Head[llPageSize] === LibraryFunction];
bundledWorker = llinkWorker;
If[$OperatingSystem === "MacOSX",
  v8Probe = Quiet[LibraryFunctionLoad[FileNameJoin[{directory, "LibraryResources",
    $SystemID <> "-v8", "llink.dylib"}], "llABI", {}, Integer]];
  expected = If[Head[v8Probe] === LibraryFunction, "-v8", "-v7"];
  check["preferred compatible macOS pair selected",
    FileNameTake[DirectoryName[llinkLibrary]] === $SystemID <> expected &&
    DirectoryName[llinkLibrary] === DirectoryName[bundledWorker]]
];
check["platform capability reported", llZeroCopy[] === If[$OperatingSystem === "Windows", 0, 1]];
Quiet[Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]], General::shdw];
w = cLaunch[]; results = {};
check["default launch resolves bundled worker", MatchQ[w, _cWorker]];
cRun[w, MySymbol[42], (AppendTo[results, #])&];
Do[If[results =!= {}, Break[]]; Pause[.01], {300}];
check["bundled worker computes", results === {42}]; cKill[w];
fixture = CreateDirectory[];
Scan[CopyDirectory[FileNameJoin[{directory, #}], FileNameJoin[{fixture, #}]]&, {"Native", "Kernel"}];
If[$OperatingSystem === "MacOSX",
  resourceRoot = CreateDirectory[FileNameJoin[{fixture, "LibraryResources"}]];
  legacy = FileNameJoin[{resourceRoot, $SystemID <> "-v7"}];
  CopyDirectory[FileNameJoin[{directory, "LibraryResources", $SystemID <> "-v7"}], legacy];
  newer = FileNameJoin[{resourceRoot, $SystemID <> "-v8"}];
  Do[
    If[mode === "Corrupt",
      CreateDirectory[newer];
      Export[FileNameJoin[{newer, "llink.dylib"}], "invalid library", "Text"];
      CopyFile[bundledWorker, FileNameJoin[{newer, llinkWorkerName}]]];
    Get[FileNameJoin[{fixture, "Kernel", "llink.wl"}]];
    check[mode <> " v8 selects v7 host and worker", llinkLoadResult === True &&
      llinkLibrary === FileNameJoin[{legacy, "llink.dylib"}] &&
      llinkWorker === FileNameJoin[{legacy, llinkWorkerName}] && IntegerQ[llPageSize[]]];
    LibraryUnload[llinkLibrary],
    {mode, {"Missing", "Corrupt"}}];
  DeleteDirectory[resourceRoot, DeleteContents -> True]
];
Do[
  If[mode === "Corrupt",
    prebuilt = FileNameJoin[{fixture, "LibraryResources", $SystemID <> If[$OperatingSystem === "MacOSX", "-v8", ""]}];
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
