(* Compile the actual README examples and compare their results through WL. *)
directory = DirectoryName[$InputFileName, 2];
Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]];
checks = 0; handles = {}; executables = {};
prefix = CreateUUID["test-output-array-"];
cleanup[] := (Scan[cKill, handles]; Scan[If[StringQ[#] && FileExistsQ[#], DeleteFile[#]]&, executables]);
check[label_, value_] := If[TrueQ[value], ++checks; Print["PASS ", label],
  Print["FAIL ", label, ": ", value]; cleanup[]; Exit[1]];
SetAttributes[await, HoldFirst];
await[value_] := Module[{end = AbsoluteTime[] + 10},
  While[!TrueQ[value] && AbsoluteTime[] < end, Pause[.01]]; TrueQ[value]];

readme = Import[FileNameJoin[{directory, "README.md"}], "Text"];
snippets = StringCases[readme, RegularExpression["(?s)```c\\n(.*?)\\n```"] -> "$1"];
scratchSource = SelectFirst[snippets, StringContainsQ[#, "static void propagate_fire"]&];
directCallback = SelectFirst[snippets, StringContainsQ[#, "static WxfValue propagateFire"] &&
  StringContainsQ[#, "wxf_output_array"]&];
check["both README byte-grid examples are present", StringQ[scratchSource] && StringQ[directCallback]];
directSource = StringReplace[scratchSource,
  RegularExpression["(?s)static WxfValue propagateFire.*?(?=\\nstatic const WxfBinding)"] -> directCallback <> "\n"];
check["direct example replaces the scratch callback", StringContainsQ[directSource, "wxf_output_array"] &&
  !StringContainsQ[directSource, "wxf_alloc"]];

WithCleanup[
  sources = {scratchSource, directSource};
  Do[
    exe = cCompile[sources[[i]], prefix <> ToString[i]];
    AppendTo[executables, exe];
    check["README example compiles", StringQ[exe] && FileExistsQ[exe]];
    w = cLaunch[exe]; AppendTo[handles, w];
    check["README example launches", MatchQ[w, _cWorker]],
    {i, 2}];
  width = 17; height = 9; maximum = 69;
  initial = Table[If[y == height, maximum, 0], {y, height}, {x, width}];
  frame = NumericArray[initial, "UnsignedInteger8"];
  Do[
    results = <||>; failures = {};
    Do[With[{index = i},
      cRun[handles[[i]], propagateFire[width, height, maximum, frame],
        (AssociateTo[results, index -> #])&, (AppendTo[failures, #])&]], {i, 2}];
    check["both frame results arrive", await[Length[results] === 2 || failures =!= {}] && failures === {}];
    check["direct output preserves NumericArray type and dimensions",
      Head[results[2]] === NumericArray && NumericArrayType[results[2]] === "UnsignedInteger8" &&
      Dimensions[Normal[results[2]]] === {height, width}];
    check["direct and scratch versions produce the same frame", Normal[results[1]] === Normal[results[2]]];
    If[iteration === 1, check["input array remains unchanged", Normal[frame] === initial]];
    frame = results[2],
    {iteration, 3}];
  Print["Passed ", checks, " direct-output README integration checks."],
  cleanup[]
];
