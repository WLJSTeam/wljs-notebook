(* Upstream ships source for this revision. Prefer an already built paclet,
   including a developer checkout next to wljs-notebook. Cache a local build
   per platform and LibraryLink ABI for standalone installations. *)
Module[{revision = "30c91e2d81d31b00f0856d58aeb1d225b251b361", abi, relative,
        cache, roots, root, staging, archive, source, target, library},
    abi = $SystemID <> If[$VersionNumber >= 14.3, "-v8", "-v7"];
    relative = FileNameJoin[{"LibraryResources", abi, "csockets." <> Internal`DynamicLibraryExtension[]}];
    cache = FileNameJoin[{$UserBaseDirectory, "ApplicationData", "WLJS", "CSockets", revision, abi}];
    roots = Join[
        (#["Location"] &) /@ PacletFind[{"WLJS/CSockets", "1.0.26"}],
        {FileNameJoin[{DirectoryName[$InputFileName, 5], "CSockets"}], cache}
    ];
    root = SelectFirst[roots, FileExistsQ[FileNameJoin[{#, relative}]] &&
        FileExistsQ[FileNameJoin[{#, "PacletInfo.wl"}]] &&
        Get[FileNameJoin[{#, "PacletInfo.wl"}]]["Version"] === "1.0.26" &];
    If[MissingQ[root],
        If[!DirectoryQ[DirectoryName[cache]],
            CreateDirectory[DirectoryName[cache], CreateIntermediateDirectories -> True]];
        staging = CreateDirectory[FileNameJoin[{DirectoryName[cache, 3], StringTake[CreateUUID[], 8]}]];
        root = Internal`WithLocalSettings[Null, Catch[
            archive = FileNameJoin[{staging, "source.zip"}];
            If[RunProcess[{"curl", "--fail", "--location", "--silent", "--show-error",
                "--output", archive, "https://codeload.github.com/WLJSTeam/CSockets/zip/" <> revision},
                "ExitCode"] =!= 0 || FailureQ[ExtractArchive[archive, staging]], Throw[$Failed]];
            source = FileNameJoin[{staging, "CSockets-" <> revision}];
            target = CreateDirectory[DirectoryName[FileNameJoin[{source, relative}]], CreateIntermediateDirectories -> True];
            Needs["CCompilerDriver`"];
            library = CCompilerDriver`CreateLibrary[FileNames["*.c", FileNameJoin[{source, "Source"}]], "csockets",
                "TargetDirectory" -> target, "IncludeDirectories" -> {FileNameJoin[{source, "Source"}]}];
            If[!StringQ[library] || !FileExistsQ[FileNameJoin[{source, relative}]], Throw[$Failed]];
            If[!DirectoryQ[cache], RenameDirectory[source, cache]];
            If[FileExistsQ[FileNameJoin[{cache, relative}]], cache, $Failed]
        ], DeleteDirectory[staging, DeleteContents -> True]]
    ];
    If[!StringQ[root], Return[$Failed]];
    Get[FileNameJoin[{root, "Kernel", "CSockets.wl"}]]
]
