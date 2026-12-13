(* Exercise real Message output without changing Message or callback definitions. *)
directory = DirectoryName[$InputFileName, 2];
Get[FileNameJoin[{directory, "Kernel", "CWorker.wl"}]];
checks = 0;
check[label_, value_] := If[TrueQ[value], ++checks; Print["PASS ", label], Print["FAIL ", label]; Exit[1]];
SetAttributes[capture, HoldFirst];
capture[expression_] := Module[{file = CreateTemporary[], stream, text},
  stream = OpenWrite[file];
  Block[{$Messages = {stream}, $MessageList = {}}, expression];
  Close[stream]; text = Import[file, "Text"]; DeleteFile[file]; text
];
reset[] := (CoffeeLiqueur`CWorker`Private`messageWindowStart = 0.;
  CoffeeLiqueur`CWorker`Private`messageWindowCount = 0;);
reset[];
text = capture[failures = Table[cCompile[123, "invalid"], {30}]];
check["diagnostic burst is capped at three messages and one suppression notice",
  StringCount[text, "Use cCompile["] === 3 && StringCount[text, "Further CWorker messages"] === 1];
check["every suppressed compile error still returns Failure", Length[failures] === 30 && AllTrue[failures, FailureQ]];
text = capture[CoffeeLiqueur`CWorker`Private`safeCallback[(Throw["bad callback"])&, 1]];
check["compiler and callback diagnostics share the session budget", StringTrim[text] === ""];
(* Expire the window deterministically; no sleeps in a rate-limiter test. *)
CoffeeLiqueur`CWorker`Private`messageWindowStart = AbsoluteTime[] - 10;
text = capture[CoffeeLiqueur`CWorker`Private`safeCallback[(Throw["bad callback"])&, 1]];
check["diagnostics resume after the time window expires", StringContainsQ[text, "A callback aborted"]];
reset[];
text = capture[Block[{$cMessageLimit = 0}, cCompile[123, "invalid"];
  CoffeeLiqueur`CWorker`Private`safeCallback[(Abort[])&, 1]]];
check["zero limit suppresses diagnostics and suppression notice", StringTrim[text] === ""];
reset[];
text = capture[Block[{$cMessageLimit = 1},
  cCompile[123, "invalid"]; cCompile[123, "invalid"]; cCompile[123, "invalid"]]];
check["custom message limit is honored", StringCount[text, "Use cCompile["] === 1 &&
  StringCount[text, "Further CWorker messages"] === 1];
reset[];
text = capture[Block[{$cMessageLimit = Infinity},
  Do[CoffeeLiqueur`CWorker`Private`workerMessage[cCompile::error, "diagnostic " <> ToString[k]], {k, 2}]]];
check["Infinity disables the package rate limit", StringContainsQ[text, "diagnostic 1"] &&
  StringContainsQ[text, "diagnostic 2"] && !StringContainsQ[text, "Further CWorker messages"]];
(* Silencing the package must not silence code supplied by the user. *)
userTest::error = "User callback message.";
reset[]; called = 0;
file = CreateTemporary[]; stream = OpenWrite[file];
text = capture[Block[{$cMessageLimit = 0, $Output = {stream}},
  Do[CoffeeLiqueur`CWorker`Private`safeCallback[(++called; Print["user output"]; Message[userTest::error])&, k], {k, 2}]]];
Close[stream]; printed = Import[file, "Text"]; DeleteFile[file];
check["user callbacks, Print and Message remain unaffected", called === 2 &&
  StringCount[printed, "user output"] === 2 && StringCount[text, "User callback message."] === 2];
Print["Passed ", checks, " diagnostic rate-limit checks."];
