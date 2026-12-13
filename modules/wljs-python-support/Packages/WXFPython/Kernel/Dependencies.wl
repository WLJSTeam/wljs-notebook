(* Resolve dependencies outside the native launch timeout and queue lock. *)
pyLaunch::fallback = "NumPy setup failed. Using standard Python array views. `1`";

preparePython[path_, requested_, install_] := Module[{packages, command, result, response, error},
	packages = Which[
		AssociationQ[requested],
			requested,
		MatchQ[requested, {___String}],
			AssociationThread[requested -> requested],
		True,
			Return[problem["InvalidPackages"]]
	];
	If[!AllTrue[Join[Keys[packages], Values[packages]], StringQ] || !BooleanQ[install],
		Return[problem["InvalidPackages"]]
	];
	If[install,
		packages = Join[<|"numpy" -> "numpy"|>, packages]
	];
	command = {
		path,
		"-E",
		FileNameJoin[{rootDirectory, "Python", "setup_worker.py"}],
		FileNameJoin[{$UserBaseDirectory, "ApplicationData", "PyWorker", "Environments"}],
		ExportString[packages, "RawJSON", "Compact" -> True],
		If[install, "1", "0"]
	};
	result = Quiet[RunProcess[command]];
	If[!AssociationQ[result] || result["ExitCode"] =!= 0,
		Return[problem["DependencySetupFailed", <|"MessageTemplate" -> "Python could not run the dependency setup script.",
			"Diagnostics" -> If[AssociationQ[result], result["StandardError"], result]|>]]
	];
	response = Quiet[ImportString[result["StandardOutput"], "RawJSON"]];
	If[!AssociationQ[response],
		Return[problem["DependencySetupFailed", <|"MessageTemplate" -> "Python returned an invalid dependency setup response.",
			"Diagnostics" -> result["StandardError"]|>]]
	];
	If[StringQ[response["Python"]],
		Return[response["Python"]]
	];
	error = response["Error"];
	If[Length[requested] === 0 && install,
		Message[pyLaunch::fallback, error];
		Return[path]
	];
	problem["DependencySetupFailed", <|"Cause" -> error, "Diagnostics" -> result["StandardError"]|>]
];
