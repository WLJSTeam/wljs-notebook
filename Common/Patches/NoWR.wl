BeginPackage["CoffeeLiqueur`Patches`NoWR`"]

Begin["`Private`"]

root = $InputFileName//DirectoryName;

(* Credits to https://gist.github.com/trag1c/f74b2ab3589bc4ce5706f934616f6195 *)
nouns = StringSplit[Import[FileNameJoin[{root, "Nouns.txt"}], "Text"], "\n"];
nouns = Select[nouns, StringMatchQ[WordCharacter..] ];


Internal`NoWR`RandomWord[] := RandomChoice @ nouns;
Internal`NoWR`RandomWord[n_Integer] := RandomChoice[nouns, n];
Internal`NoWR`RandomWord[_, n_Integer] := RandomChoice[nouns, n];

endpointOKQ[url_String, timeout_: 2] :=
  TrueQ[$AllowInternet] &&
   Quiet[Check[
     With[{code = URLRead[
         HTTPRequest[url, <|"Method" -> "HEAD"|>],
         "StatusCode",
         TimeConstraint -> timeout,
         Interactive -> False
       ]},
       IntegerQ[code] && 200 <= code < 300
     ],
     False
   ]];

$noWRServicesQ = !If[!endpointOKQ["https://pacletserver.wolfram.com"],
 Block[{$AllowInternet = False},
  ExampleData[{"TestImage", "Lena"}] // ImageQ 
 ] // Quiet
,
 True 
];

If[(Internal`SymjaQ || $noWRServicesQ) && $ParentLink =!= Null,
    LinkWrite[$ParentLink, MessagePacket["Silent", "WR services are not available. Replacing RandomWord and ExampleData APIs with local fallbacks"]];
    
    Unprotect[RandomWord];
    ClearAll[RandomWord];
    
    RandomWord = Internal`NoWR`RandomWord;
    
    Unprotect[ExampleData];
    ClearAll[ExampleData];

    ExampleData::notfnd = "Example data section was not found. Use ExampleData[] to list all sections";
    ExampleData::subst = "Example data was missing, we replaced it with a similar one. Use ExampleData[key] to list all candidates";


    exampleData := exampleData = Import[FileNameJoin[{root, "exampleData.txt"}], "String"]//Uncompress;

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