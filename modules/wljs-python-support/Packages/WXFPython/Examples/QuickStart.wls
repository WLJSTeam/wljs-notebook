PacletDirectoryLoad[DirectoryName[DirectoryName[$InputFileName]]];
Needs["CoffeeLiqueur`PyWorker`"];
worker = pyLaunch[];
If[FailureQ[worker], Print[worker]; Exit[1]];

source = "
def my_symbol(args, env):
    a = interpretate(args[0], env)
    b = interpretate(args[1], env)
    return a * b

core.MySymbol = my_symbol
print('ready')
";
failed = False; finished = False;
onError = Function[err, Print[err]; failed = True; finished = True];
onResult = Function[value, Print[value]; finished = True];

(* Requests run in order, so we can submit the expression immediately. *)
first = pyExec[worker, source, Print, onError];
second = pyRun[worker, <|"product" -> MySymbol[6, MySymbol[2, 3]]|>, onResult, onError];
If[FailureQ[first] || FailureQ[second], Print[{first, second}]; failed = True,
  TimeConstrained[While[!finished, Pause[.01]], 15, failed = True]];
pyKill[worker];
If[failed, Exit[1]];
