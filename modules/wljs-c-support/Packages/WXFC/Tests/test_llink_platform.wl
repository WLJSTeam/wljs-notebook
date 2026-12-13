(* Test-only OS helpers; the production wrapper never shells out to kill. *)
testWindows = $OperatingSystem === "Windows";
crashCode = If[testWindows, -1073741819, 9]; (* STATUS_ACCESS_VIOLATION vs SIGKILL *)
alive[pid_Integer] := If[testWindows,
  StringContainsQ[RunProcess[{"tasklist", "/FI", "PID eq " <> ToString[pid], "/FO", "CSV", "/NH"}, "StandardOutput"], "\"" <> ToString[pid] <> "\""],
  RunProcess[{"/bin/kill", "-0", ToString[pid]}, "ExitCode"] === 0];
kill[pid_Integer] := RunProcess[If[testWindows,
  {"taskkill", "/F", "/PID", ToString[pid]}, {"/bin/kill", "-KILL", ToString[pid]}], "ExitCode"];
