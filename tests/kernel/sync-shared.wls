Get[FileNameJoin[{DirectoryName[$InputFileName], "..", "..", "Kernel", "Extensions.wl"}]];

passed = Module[{temp = CreateDirectory[], modules, shared, package, source, target, binary, cache},
  WithCleanup[
    modules = FileNameJoin[{temp, "modules"}];
    shared = FileNameJoin[{temp, "__shared"}];
    package = FileNameJoin[{modules, "py-test"}];
    source = FileNameJoin[{package, "Packages", "WXFPython"}];
    target = FileNameJoin[{shared, "WXFPython"}];
    binary[root_] := FileNameJoin[{root, "LibraryResources", "Windows-x86-64", "bridge.dll"}];
    CreateDirectory[DirectoryName[binary[source]], CreateIntermediateDirectories -> True];
    Export[FileNameJoin[{package, "package.json"}],
      <|"name" -> "py-test", "wljs-meta" -> <|"deferred" -> "Packages/WXFPython"|>|>, "RawJSON"];
    Export[FileNameJoin[{source, "PacletInfo.wl"}], "same version", "Text"];
    Export[binary[source], "old", "Text"];
    CoffeeLiqueur`ExtensionManager`Load[modules];
    CoffeeLiqueur`ExtensionManager`SyncShared[{modules}, shared];
    (* Change only a nested file, keeping even its length the same. *)
    Export[binary[source], "new", "Text"];
    CoffeeLiqueur`ExtensionManager`SyncShared[{modules}, shared];
    cache = FileNameJoin[{target, "__pycache__", "worker.pyc"}];
    CreateDirectory[DirectoryName[cache]];
    CreateFile[cache];
    CoffeeLiqueur`ExtensionManager`SyncShared[{modules}, shared];
    Import[binary[target], "Text"] === "new" && FileExistsQ[cache],
    DeleteDirectory[temp, DeleteContents -> True]
  ]
];
If[TrueQ[passed], Print["PASS nested worker update and unchanged second sync"], Exit[1]];
