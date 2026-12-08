BeginPackage["CoffeeLiqueur`CUSockets`EventsExtension`", {"CoffeeLiqueur`CUSockets`", "CoffeeLiqueur`Misc`Events`"}]; 

CSocketsClosingHandler = (EventFire["csocket-"<>ToString[#2 // First], #1, True])&

Begin["`Private`"]

With[{socketHead = USocketObject},
    socketHead /: EventFire[socketHead[uid_], opts__] := EventFire["csocket-"<>ToString[uid], opts ];
    socketHead /: EventRemove[socketHead[uid_] ] := EventRemove["csocket-"<>ToString[uid] ];
    socketHead /: EventClone[socketHead[uid_] ]  := EventClone["csocket-"<>ToString[uid] ];
    socketHead /: EventHandler[socketHead[uid_], opts__ ]  := EventHandler["csocket-"<>ToString[uid], opts ]
];

End[]
EndPackage[]