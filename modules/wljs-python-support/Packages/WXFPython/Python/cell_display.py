"""Collect explicit rich displays and interleaved stdout for one notebook cell."""
import base64
import contextlib
import contextvars
import io
import pprint
import sys


_current = contextvars.ContextVar("cell_display", default=None)
# Prefer a rich representation over text/plain when an object offers both.
FORMATS = {
    "text/html": "_repr_html_",
    "image/svg+xml": "_repr_svg_",
    "image/png": "_repr_png_",
    "image/jpeg": "_repr_jpeg_",
    "text/latex": "_repr_latex_",
    "text/markdown": "_repr_markdown_",
    "text/plain": None,
}


def object_format(obj, mime, method_name):
    if mime == "text/plain":
        pretty = sys.modules.get("IPython.lib.pretty")
        return pretty.pretty(obj) if pretty else pprint.pformat(obj)
    method = getattr(obj, method_name, None)
    if callable(method):
        return method()
    if mime == "image/png":
        # Matplotlib normally registers an external formatter for Figure.
        figure_type = getattr(sys.modules.get("matplotlib.figure"), "Figure", ())
        if isinstance(obj, figure_type):
            buffer = io.BytesIO()
            obj.savefig(buffer, format="png")
            return buffer.getvalue()


def cell_payload(mime, value):
    if isinstance(value, tuple):
        value, _metadata = value
    if mime in ("image/png", "image/jpeg"):
        # IPython Image can supply base64, while other formatters return bytes.
        if isinstance(value, str):
            return base64.b64decode(value)
        if isinstance(value, (bytes, bytearray, memoryview)):
            return bytes(value)
    elif isinstance(value, str):
        if mime == "text/latex":
            # The WLJS LaTeX renderer expects the body of the math expression.
            value = value.strip()
            for left, right in (("$$", "$$"), ("$", "$"), (r"\[", r"\]"), (r"\(", r"\)")):
                if value.startswith(left) and value.endswith(right):
                    return value[len(left):-len(right)]
        return value


def representation(obj, raw, include, exclude):
    bundle = obj if raw else {}
    if not raw:
        method = getattr(obj, "_repr_mimebundle_", None)
        if callable(method):
            bundle = method(include=include, exclude=exclude)
            if isinstance(bundle, tuple):
                bundle, _metadata = bundle
    for mime, method_name in FORMATS.items():
        if (include is not None and mime not in include) or (exclude and mime in exclude):
            continue
        value = (bundle or {}).get(mime)
        if value is None and not raw:
            value = object_format(obj, mime, method_name)
        data = cell_payload(mime, value)
        if data is not None:
            return [mime, data]


def flush_stdout(output, records):
    text = output.getvalue()
    if text:
        records.append(["text/plain", text])
        output.seek(0)
        output.truncate()


def display(*objects, raw=False, include=None, exclude=None, metadata=None):
    """Append one output per object. A raw object is a MIME-keyed dictionary."""
    current = _current.get()
    if current is None:
        print(*objects)
        return
    output, records = current
    for obj in objects:
        item = representation(obj, raw, include, exclude)
        if item is not None:
            flush_stdout(output, records)
            records.append(item)


@contextlib.contextmanager
def capture(output, records):
    # Imported aliases must continue to refer to the current cell's collector.
    # IPython is optional; its display objects use the same representation hooks.
    try:
        import IPython.display as ip_display
        from IPython.core import display_functions
    except ImportError:
        modules = ()
    else:
        modules = (ip_display, display_functions)
    previous = [module.display for module in modules]
    token = _current.set((output, records))
    try:
        for module in modules:
            module.display = display
        yield
    finally:
        for module, original in zip(modules, previous):
            module.display = original
        _current.reset(token)
