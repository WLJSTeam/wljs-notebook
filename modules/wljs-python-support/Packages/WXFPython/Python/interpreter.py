"""Persistent Python namespace and lazy WL symbol dispatch."""
import ast
import contextlib
import io
import os
import sys
from types import SimpleNamespace

import cell_display
from wxf import Association, Call, Symbol


core = SimpleNamespace()


def interpretate(expr, env=None):
    if env is None:
        env = {}
    if isinstance(expr, list):
        return [interpretate(item, env) for item in expr]
    if isinstance(expr, Association):
        return {interpretate(k, env): interpretate(v, env) for k, v in expr.pairs}
    if isinstance(expr, Symbol):
        head, args = expr, None
    elif isinstance(expr, Call):
        head, args = expr
    else:
        return expr
    if not isinstance(head, Symbol):
        raise TypeError("Expected a symbol as the function head")
    name = head.name
    short = name.rsplit("`", 1)[-1]
    for namespace in (env.get("scope", {}), vars(core)):
        for key in (name, short):
            if key in namespace:
                return namespace[key](args, env)
    if name == "Complex":
        return complex(*(interpretate(x, env) for x in args))
    if name == "Rational":
        return interpretate(args[0], env) / interpretate(args[1], env)
    raise NameError(f"Unknown Python symbol: {name}")


namespace = {"__name__": "__main__", "core": core, "interpretate": interpretate}


@contextlib.contextmanager
def working_directory(directory):
    if directory is None:
        yield
        return
    previous, paths = os.getcwd(), sys.path[:]
    try:
        os.chdir(directory)
        sys.path.insert(0, os.getcwd())
        yield
    finally:
        sys.path[:] = paths
        os.chdir(previous)


class CellDisplayError(Exception):
    """Preserve already-displayed output alongside a failed cell's traceback."""


def execute(source, directory, separate_output=False):
    # A single module retains future imports and evaluates the last expression once.
    tree = ast.parse(source, filename="<pyExec>")
    key = "__pyworker_last_value__"
    if tree.body and isinstance(tree.body[-1], ast.Expr):
        last = tree.body[-1]
        tree.body[-1] = ast.copy_location(ast.Assign(
            targets=[ast.Name(id=key, ctx=ast.Store())], value=last.value), last)
        ast.fix_missing_locations(tree)
    output = io.StringIO()
    records = []
    with contextlib.ExitStack() as stack:
        if separate_output == "Display":
            namespace.setdefault("display", cell_display.display)
            stack.enter_context(cell_display.stderr.capture(output))
            stack.enter_context(cell_display.capture(output, records))
        stack.enter_context(working_directory(directory))
        stack.enter_context(contextlib.redirect_stdout(output))
        try:
            exec(compile(tree, "<pyExec>", "exec"), namespace)
        except Exception as exc:
            if separate_output == "Display":
                cell_display.flush_text(output, records)
            if records:
                raise CellDisplayError(records) from exc
            raise
        finally:
            value = namespace.pop(key, None)
    text = output.getvalue()
    if separate_output == "Display":
        return [records, text, value]
    if separate_output:
        return [text, value]
    if text and value is not None:
        return {"Output": text, "Result": value}
    return text if text else value


def dispatch(request):
    op, *args = request
    if op == "exec":
        return execute(*args)
    if op == "execWithNewSymbols":
        previous = set(vars(core))
        result = execute(*args)
        names = [name for name in vars(core) if isinstance(name, str) and name not in previous]
        return [result, names]
    if op == "run":
        return interpretate(args[0], {})
    raise ValueError(f"Unknown request: {op}")
