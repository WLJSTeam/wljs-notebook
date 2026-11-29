BeginPackage["CoffeeLiqueur`Patches`NoWR`"]

Begin["`Private`"]

(* Credits to https://gist.github.com/trag1c/f74b2ab3589bc4ce5706f934616f6195 *)
nouns = StringSplit[Import[FileNameJoin[{$InputFileName//DirectoryName, "Nouns.txt"}], "Text"], "\n"];
nouns = Select[nouns, StringMatchQ[WordCharacter..] ];


Internal`NoWR`RandomWord[] := RandomChoice @ nouns;
Internal`NoWR`RandomWord[n_Integer] := RandomChoice[nouns, n];

If[Internal`SymjaQ,
    Unprotect[ExampleData];
    ClearAll[ExampleData];

    ExampleData::notfnd = "Example data section was not found. Use ExampleData[] to list all sections";
    ExampleData::subst = "Example data was missing, we replaced it with a similar one. Use ExampleData[key] to list all candidates";


    exampleData := exampleData = ImportByteArray[Import[FileNameJoin[{$InputFileName//DirectoryName, "exampleData.txt"}], "String"]//Uncompress, "WXF"];

    ExampleData[] := Keys[exampleData];
    ExampleData[key_String] := exampleData[key]//Keys;
    ExampleData[full:{key_String, secondary_String}] := With[{r = Lookup[exampleData, key, Message[ExampleData::notfnd]; $Failed]},
        If[FailureQ[r], Return[r]];
            If[MissingQ[r[full]],
                Message[ExampleData::subst];
                r[Keys[r][[Mod[Hash[secondary], Length[r]]+1]]]
            ,
            r[full]
        ]
    ];
];

End[]

EndPackage[]