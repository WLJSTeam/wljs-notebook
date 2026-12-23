directory = DirectoryName[$InputFileName, 2];
Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]];
checks = 0; handles = {}; executables = {};
prefix = CreateUUID["test-worker-"];
workerName[name_] := prefix <> name;
workerDirectory = ExpandFileName[FileNameJoin[{$TemporaryDirectory, "CWorker", "Workers"}]];
root = CreateDirectory[FileNameJoin[{$TemporaryDirectory, CreateUUID["CWorker compile test, "]}]];
check[label_, value_] := If[TrueQ[value], ++checks; Print["PASS ", label],
  Print["FAIL ", label, ": ", value]; Scan[cKill, handles]; Exit[1]];
SetAttributes[await, HoldFirst];
await[value_] := Module[{end = AbsoluteTime[] + 5}, While[!TrueQ[value] && AbsoluteTime[] < end, Pause[.01]]; TrueQ[value]];
launch[path_] := Module[{w = cLaunch[path]}, AppendTo[handles, w]; check["custom executable launches", MatchQ[w, _cWorker]]; w];
source = Import[FileNameJoin[{directory, "Examples", "custom_worker.c"}], "Text"];
SetDirectory[root];
exe = cCompile[source, FileNameJoin[{"ignored output folder", workerName["custom worker"]}]];
ResetDirectory[]; AppendTo[executables, exe];
check["text compiles in OS tmp with full path and OS extension", StringQ[exe] && FileExistsQ[exe] && FileNameSplit[DirectoryName[exe]] === FileNameSplit[workerDirectory] &&
  FileNameTake[exe] === workerName["custom worker"] <> If[$OperatingSystem === "Windows", ".exe", ""]];
check["output path does not create artifacts in working directory", !DirectoryQ[FileNameJoin[{root,"ignored output folder"}]]];
w = launch[exe]; r = {}; cRun[w, PlusOne[41], (AppendTo[r, #])&];
check["text callbacks execute through automatic runtime", await[r === {42}]];
pid = cWorkerInformation[w]["PID"];
cRun[w, PlusOne[PlusOne[10]], (AppendTo[r, #])&];
check["custom worker persists and handles nested calls", await[r === {42, 12}] && cWorkerInformation[w]["PID"] === pid]; cKill[w];
check["compiled executable survives cKill", FileExistsQ[exe]];
(* Constructors also run in the binding probe. Only report the launched worker's stdout. *)
startupSource = "
#include <stdio.h>
#ifdef _WIN32
#include <process.h>
#define worker_pid _getpid
#else
#include <unistd.h>
#define worker_pid getpid
#endif
__attribute__((constructor)) static void announce(void) {
    for (int i = 0; i < 70000; ++i) putchar('x');
    printf(\" pid=%d\", (int)worker_pid());
}
static WxfValue EchoArg(WxfArgs *args, uint32_t n) {
    (void)n; puts(\"later output\"); return wxf_next(args);
}
static void setup(void) { printf(\" ready\"); }";
startupExe = cCompile[startupSource, workerName["stdout"], "OnNewSymbols" -> Function[names, Null]];
AppendTo[executables, startupExe];
outputs = {};
w = cLaunch[startupExe, "OnStandardOutput" -> (AppendTo[outputs, #]&)];
AppendTo[handles, w];
expectedOutput = {StringRepeat["x", 70000] <> " pid=" <> ToString[cWorkerInformation[w]["PID"]] <> " ready"};
check["startup stdout includes the actual PID and buffered final line", outputs === expectedOutput];
r = {}; cRun[w, EchoArg[42], (AppendTo[r, #]&)];
check["startup capture finishes before the first request", await[r === {42}] && outputs === expectedOutput];
cKill[w];
(* Events raised before readiness, while idle and during dispatch share the link. *)
signalExe = cCompile["
static int phase;
void setup(void) { wxf_raise(\"setup\"); }
void loop() {
    if (phase == 0) {
        ++phase;
        wxf_raise(\"idle\");
        while (wxf_pending() == 0) delay(1);
    }
    if (phase == 2) { ++phase; wxf_raise(\"idle again\"); }
}
static WxfValue Signal(WxfArgs *args, uint32_t argc) {
    delay(150);
    phase = 2;
    for (int i = 0; i < 8; ++i) wxf_raise(\"événement\");
    return wxf_next(args);
}", workerName["signals"]];
AppendTo[executables, signalExe];
signals = {}; r = {};
w = cLaunch[signalExe, "OnEvent" -> (AppendTo[signals, #]&)];
AppendTo[handles, w];
check["setup and idle loop can signal before the first request", await[signals === {"setup", "idle"}]];
started = AbsoluteTime[];
cRun[w, Signal[42], (AppendTo[r, #]&)];
check["pending yields to dispatch and signals preserve the command result",
  await[r === {42} && signals === Join[{"setup", "idle"}, ConstantArray["événement", 8], {"idle again"}]]];
check["delay takes milliseconds in a C cell", AbsoluteTime[] - started >= .14];
cKill[w];
(* File input preserves relative local includes, even when source/output paths contain spaces. *)
sourceDir = CreateDirectory[FileNameJoin[{root, "source folder"}]];
Export[FileNameJoin[{sourceDir, "amount.h"}], "#define AMOUNT 5\n", "Text"];
file = FileNameJoin[{sourceDir, "custom source.c"}];
Export[file, "#include \"amount.h\"\nstatic int amount;\nvoid setup() { amount += AMOUNT; }\n" <>
  StringReplace[source, "value + 1" -> "value + amount"], "Text"];
events = {};
exe2 = cCompile[File[file], workerName["file worker"], "OnNewSymbols" -> (AppendTo[events, #]&)];
check["explicit table reports its exact aliases once", events === {{"Global`PlusOne", "PlusOne"}}];
AppendTo[executables,exe2];
check["File input and neighboring header compile in OS tmp", StringQ[exe2] && FileExistsQ[exe2] && FileNameSplit[DirectoryName[exe2]] === FileNameSplit[workerDirectory]];
w = launch[exe2]; r={}; cRun[w, PlusOne[10], (AppendTo[r,#])&];
cRun[w, PlusOne[20], (AppendTo[r,#])&];
check["explicit bindings see setup state exactly once across requests", await[r === {15, 25}]]; cKill[w];
(* A single pragma selects the host archive and preserves explicit linker inputs. *)
libDir = CreateDirectory[FileNameJoin[{sourceDir, "native libs", $SystemID}], CreateIntermediateDirectories -> True];
zig = FileNameJoin[{directory, "CCompiler", $SystemID, If[$OperatingSystem === "Windows", "zig.exe", "zig"]}];
(* Raylib declares these names in the same translation unit as the Windows worker. *)
graphicsExe = cCompile["typedef struct Rectangle { float x, y, width, height; } Rectangle;
void CloseWindow(void);
void ShowCursor(void);
#ifdef DrawText
#error DrawText must be available to the cell
#endif", workerName["windows-graphics"], "Compiler" -> {zig, "cc", "-target", "x86_64-windows-gnu"}];
check["Windows cells can declare graphics APIs without Win32 name collisions", StringQ[graphicsExe] && FileExistsQ[graphicsExe]];
AppendTo[executables, graphicsExe];
Export[FileNameJoin[{libDir, "increment.c"}], "extern int step(void); int increment(void) { return step(); }", "Text"];
Export[FileNameJoin[{libDir, "step.c"}], "int step(void) { return 3; }", "Text"];
check["build pragma link fixtures", AllTrue[{
  {"cc", "-c", "increment.c", "-o", "increment.o"}, {"ar", "rcs", "libincrement.a", "increment.o"},
  {"cc", "-c", "step.c", "-o", "step.o"}
}, RunProcess[Prepend[#, zig], All, ProcessDirectory -> libDir]["ExitCode"] === 0 &]];
linkedSource = "#if 0\n#pragma link \"missing.a\"\n#endif\n" <>
  "#pragma link \"native libs/{SystemID}/increment\"\nextern int increment(void);\n" <>
  StringReplace[source, "value + 1" -> "value + increment()"];
Export[file, linkedSource, "Text"];
linkedExe = cCompile[File[file], workerName["linked"], "LinkerOptions" -> {FileNameJoin[{libDir, "step.o"}]}];
AppendTo[executables, linkedExe];
w = launch[linkedExe]; r = {}; cRun[w, PlusOne[10], (AppendTo[r, #] &)];
check["callback uses source-relative archive and explicit linker input", await[r === {13}]]; cKill[w];
(* The binding probe and the final worker must both find the shared library
   in its source directory, including when that directory is absent from PATH. *)
sharedName = Switch[$OperatingSystem, "MacOSX", "libstep.1.dylib", "Windows", "step.dll", _, "libstep.so.1"];
sharedFlags = Switch[$OperatingSystem,
  "MacOSX", {"-dynamiclib", "-Wl,-install_name,@rpath/" <> sharedName},
  "Windows", {"-shared", "-Wl,--export-all-symbols"},
  _, {"-shared", "-fPIC", "-Wl,-soname," <> sharedName}];
check["build shared library", RunProcess[Join[{zig, "cc"}, sharedFlags,
  {"step.c", "-o", sharedName}], All, ProcessDirectory -> libDir]["ExitCode"] === 0];
Export[file, "#pragma link \"native libs/{SystemID}/" <> sharedName <> "\"\nextern int step(void);\n" <>
  StringReplace[source, "value + 1" -> "value + step()"], "Text"];
events = {};
sharedExe = cCompile[File[file], workerName["shared"], "OnNewSymbols" -> (AppendTo[events, #]&)];
check["binding probe loads pragma-linked shared library", events === {{"Global`PlusOne", "PlusOne"}}];
AppendTo[executables, sharedExe];
w = launch[sharedExe]; r = {}; cRun[w, PlusOne[10], (AppendTo[r, #] &)];
check["published worker loads pragma-linked shared library", await[r === {13}]]; cKill[w];
(* Exercise the Windows search order on every test host. *)
dllStem = FileNameJoin[{libDir, "widget"}];
dllNames = FileNameJoin[{libDir, #}]& /@ {"widget.a", "widget.dll", "libwidget.dll"};
Scan[CreateFile, dllNames];
Do[
  check["Windows pragma resolves " <> FileNameTake[path],
    CoffeeLiqueur`CWorker`Private`pragmaLibraryFile[dllStem, "Windows"] === path];
  DeleteFile[path],
  {path, dllNames}
];
missingLib = cCompile["#pragma link \"absent/{SystemID}/missinglib\"", workerName["missing-lib"],
  "ReportFunction" -> (Null &)];
check["missing extensionless library reports candidate filenames", MatchQ[missingLib, Failure["LibraryNotFound", _]] &&
  MemberQ[FileNameTake /@ missingLib["Tried"], "libmissinglib.a"]];
badPragma = cCompile["#pragma link unquoted", workerName["bad-pragma"], "ReportFunction" -> (Null &)];
check["malformed link directive reports a build error", MatchQ[badPragma, Failure["InvalidLinkPragma", _]]];
(* Explicit include paths work for text, quoted headers and angle-bracket headers. *)
includeDir = CreateDirectory[FileNameJoin[{root, "extra headers"}]];
Export[FileNameJoin[{includeDir, "extra.h"}], "#define EXTRA 2\n", "Text"];
SetDirectory[root];
exeIncludes = cCompile["#include \"amount.h\"\n#include <extra.h>\n" <>
  StringReplace[source, "value + 1" -> "value + AMOUNT + EXTRA"], workerName["includes"],
  "IncludeDirectories" -> {"source folder", "extra headers"}];
ResetDirectory[]; AppendTo[executables, exeIncludes];
w = launch[exeIncludes]; r = {}; cRun[w, PlusOne[10], (AppendTo[r, #])&];
check["explicit relative include paths with spaces resolve both header forms", await[r === {17}]]; cKill[w];
(* Discover the active, file-scope callback definitions after preprocessing. *)
autoSource = "
/* static WxfValue inComment(WxfArgs *a, uint32_t n) { } */
static const char *sample = \"static WxfBinding bindings[] = {\";
static WxfValue prototype(WxfArgs *a, uint32_t n);
static WxfValue data;
static WxfValue oldStyleHelper() { return data; }
static WxfValue helper(int x) { return wxf_int(x); }
#if ENABLE_CALLBACK
#define CALLBACK static inline WxfValue
CALLBACK add_one(
    WxfArgs *args,
    uint32_t argc
) { return helper(wxf_next_int(args) + 1); }
#else
static WxfValue inactive(WxfArgs *a, uint32_t n) { return data; }
#endif
static WxfValue twice(WxfArgs *args, uint32_t argc) {
    return wxf_int(2 * wxf_next_int(args));
}";
events = {};
autoExe = cCompile[autoSource, workerName["auto"], "CompileOptions" -> {"-DENABLE_CALLBACK=1"},
  "OnNewSymbols" -> (AppendTo[events, #]&)];
AppendTo[executables, autoExe];
check["reports only callable definitions in source order", events === {{"Global`add$one", "Global`twice"}}];
w = launch[autoExe]; r = {}; cRun[w, twice[add$one[20]], (AppendTo[r, #])&];
check["automatically registered callbacks dispatch", await[r === {42}]]; cKill[w];
events = {};
emptyExe = cCompile["static WxfValue onlyData;", workerName["empty"],
  "OnNewSymbols" -> (AppendTo[events, #]&)];
AppendTo[executables, emptyExe];
check["a fragment without callbacks reports an empty list", FileExistsQ[emptyExe] && events === {{}}];
(* A custom reporter receives successful warnings without emitting WL messages. *)
reports = {}; messageSeen = False;
Check[exeWarning = cCompile["#warning ccompile_report_test\n" <> source, workerName["warning"],
  "ReportFunction" -> (AppendTo[reports, #]&)], messageSeen = True];
AppendTo[executables, exeWarning];
check["successful compiler warnings reach ReportFunction", !messageSeen && StringQ[exeWarning] &&
  AnyTrue[reports, StringContainsQ[#, "ccompile_report_test"]&]];
reports = {}; messageSeen = False;
Check[bad = cCompile["not valid C", exeWarning, "ReportFunction" -> (AppendTo[reports, #]&) ], messageSeen = True];
check["custom reporting replaces error Message and retains Failure diagnostics", !messageSeen &&
  MatchQ[bad, Failure["CompilationFailed", _]] && Length[reports] === 1 &&
  StringContainsQ[First[reports], bad["Result"]["StandardError"]]];
reports = {}; messageSeen = False;
Check[bad = cCompile[File[FileNameJoin[{root, "missing.c"}]], workerName["missing"],
  "ReportFunction" -> (AppendTo[reports, #]&) ], messageSeen = True];
check["custom reporting also handles setup failures", !messageSeen && Length[reports] === 1 &&
  MatchQ[bad, Failure["SourceNotFound", _]]];
Quiet[bad = cCompile[source, workerName["bad-includes"], "IncludeDirectories" -> "headers"]];
check["include directories require a list", MatchQ[bad, Failure["InvalidOptions", _]]];
(* More bindings than the old fixed 16-slot table can hold. *)
many = "static WxfValue identity(WxfArgs *a, uint32_t n) {(void)n;return wxf_next(a);}\nstatic const WxfBinding bindings[]={" <>
  StringRiffle[Table["{\"Global`Custom" <> ToString[k] <> "\",identity}", {k,32}], ","] <> "};\n";
exe3 = cCompile[many, workerName["many"]];
AppendTo[executables,exe3];
w = launch[exe3]; r={}; cRun[w, Custom32[99], (AppendTo[r,#])&];
check["dispatch table scales beyond 16 bindings", await[r === {99}]]; cKill[w];
(* Compilation failure reports a message, preserves the old binary and removes scratch files. *)
before = FileHash[exe]; messageSeen=False; events = {};
Quiet[Check[bad = cCompile["not valid C", exe, "OnNewSymbols" -> (AppendTo[events, #]&) ], messageSeen=True]];
check["compiler errors emit Message and return diagnostics", messageSeen && MatchQ[bad, Failure["CompilationFailed", _]] &&
  AssociationQ[bad["Result"]] && StringLength[bad["Result"]["StandardError"]] > 0];
check["default compiler is the platform's bundled Zig", Take[bad["Command"], 2] ===
  {FileNameJoin[{directory, "CCompiler", $SystemID, "zig" <> If[$OperatingSystem === "Windows", ".exe", ""]}], "cc"}];
check["failed build preserves previous executable without notifying", FileHash[exe] === before && events === {}];
check["temporary build directories removed", FileNames[".cCompile-*", workerDirectory] === {}];
messageSeen=False; Quiet[Check[bad=cCompile[File[FileNameJoin[{root,"missing.c"}]],FileNameJoin[{root,"none"}]],messageSeen=True]];
check["missing source emits Message and Failure", messageSeen && MatchQ[bad,Failure["SourceNotFound",_]]];
Quiet[bad=cCompile[source,FileNameJoin[{root,"none"}],"Compiler"->{"/missing/compiler"}]];
check["missing compiler returns Failure", MatchQ[bad,Failure["CompilerNotFound",_]]];
check["explicit compiler overrides bundled default", bad["Cause"]["Tried"] === {{"/missing/compiler"}}];
Quiet[bad=cCompile[source,FileNameJoin[{root,"none"}],"CompileOptions"->"-O2"]];
check["compiler options require argument lists", MatchQ[bad,Failure["InvalidOptions",_]]];
protected=FileNameJoin[{workerDirectory,workerName["protected.exe"]}]; Export[protected,source,"Text"];
Quiet[bad=cCompile[File[protected],protected]];
check["output cannot overwrite its source", MatchQ[bad,Failure["InvalidOutput",_]]]; DeleteFile[protected];
(* Complete worker programs may opt out of the generated entry point. *)
events = {};
exe4=cCompile["#include \"llink_worker.c\"",workerName["standalone"],"IncludeRuntime"->False,
  "OnNewSymbols" -> (AppendTo[events, #]&)];
check["standalone program reports no managed symbols", events === {{}}];
AppendTo[executables,exe4];
w=launch[exe4]; r={}; cRun[w,MySymbol[7],(AppendTo[r,#])&];
check["complete worker source can opt out of automatic runtime",await[r==={7}]]; cKill[w];
Scan[cKill,handles]; Scan[DeleteFile,executables]; DeleteDirectory[root,DeleteContents->True];
Print["Passed ", checks, " custom-worker compilation checks."];
