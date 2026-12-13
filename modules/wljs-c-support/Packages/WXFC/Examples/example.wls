executable = FileNameJoin[{DirectoryName[ExpandFileName[$InputFileName], 2], "wxfc"}];
directory = CreateDirectory[];
request = FileNameJoin[{directory, "request.wxf"}];
response = FileNameJoin[{directory, "response.wxf"}];

callC[expression_] := Module[{process},
  Export[request, expression, "WXF", PerformanceGoal -> "Speed"];
  process = RunProcess[{executable, request, response}];
  If[process["ExitCode"] != 0,
    Print[process["StandardError"]];
    Return[$Failed]
  ];
  Import[response, "WXF"]
];

ragged = {{1, 2, 3}, {4, 5, 6, 7}, {5, 4, 5, 4}};
packed = Developer`ToPackedArray[Range[5]];
nestedPacked = {packed, Developer`ToPackedArray[Range[7]]};
numeric = NumericArray[{0, 255}, "UnsignedInteger8"];
cases = {
  {MySymbol1[1, 2, 3], 6},
  {MySymbol1[MySymbol1[1, 2, 3], 4, 5], 15},
  {MySymbol2[{1, 2, 3, 4, 5}], Range[5]},
  {MySymbol2[packed], packed},
  {MySymbol2[numeric], numeric},
  {MySymbol["Héy", 1, 4.5], "Héy"},
  {MySymbol[ragged, 33., 90.], ragged},
  {MySymbol2[nestedPacked], nestedPacked},
  {MySymbol2[{{}, {1, 2}, {}}], {{}, {1, 2}, {}}},
  {MySymbol2[{{1., 2.}, {3., 4.}}], {{1., 2.}, {3., 4.}}}
};

ok = WithCleanup[
  AllTrue[cases, Function[pair,
    With[{result = callC[pair[[1]]]},
      If[result === pair[[2]], True,
        Print["Unexpected result for ", InputForm[pair[[1]]], " -> ", InputForm[result]];
        False
      ]
    ]
  ]],
  DeleteDirectory[directory, DeleteContents -> True]
];

If[!TrueQ[ok], Exit[1]];
Print["Passed ", Length[cases], " Wolfram round trips."];
