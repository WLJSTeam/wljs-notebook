---
title: Python cells in WLJS
desc: Run .py cells in a notebook session and expose Python handlers to Wolfram Language with PyEvaluate or PyEvaluateAsync.
---

# Python cells

Use 64-bit CPython 3.9 or later. Put `.py` alone on the first line of an input
cell. Its final expression supplies the displayed value. Python cells in the same
notebook share variables and imports. Each notebook has its own Python process.

```python
.py
values = [2, 4, 6]
sum(values)
```

Use `display(obj)` for rich output anywhere in a cell. It works without
IPython. For example, to send a Matplotlib figure to the notebook:

```python
.py
import matplotlib.pyplot as plt

fig, ax = plt.subplots()
ax.plot([1, 2])
display(fig)
```

An object can provide a MIME bundle or a representation such as `_repr_html_()`
or `_repr_latex_()`. To provide the representation directly, use
`display({"text/markdown": "**hello**"}, raw=True)`. Displays and printed
text appear in call order when the cell finishes. PNG and JPEG outputs use
the `image` display type and carry a data URL for its renderer.

## Calling Python from Wolfram Language

Register a handler on `core` and evaluate the defining cell before calling its
Wolfram symbol. The handler receives unevaluated arguments and an environment.
Use the provided `interpretate(arg, env)` to get each value, including the result
of a nested Python call.

```python
.py
def offset(args, env):
    value = interpretate(args[0], env)
    delta = interpretate(args[1], env)
    return value + delta

core.PyOffset = offset
```

```wolfram
PyEvaluate[PyOffset[PyOffset[3, 4], 5]]
(* 12 *)
```

## Lists and numeric arrays

Ordinary lists arrive as Python lists. With NumPy installed, packed lists arrive
as read-only arrays and `NumericArray` arrives as a `wxf.NumericArray` subclass.
Use `np.asanyarray` when one handler should accept all three and preserve the
subclass. Copy incoming array views before modifying or saving them for a later call.

```python
.py
import numpy as np

def double_values(args, env):
    data = np.asanyarray(interpretate(args[0], env))
    return 2 * data

core.DoubleValues = double_values
```

```wolfram
PyEvaluate[DoubleValues[{1, 2, 3}]]
(* {2, 4, 6} *)
```

On return, nonempty ordinary arrays with supported signed integer, real, or
complex dtypes become packed lists. Unsigned arrays and supported
`wxf.NumericArray` results become `NumericArray`. Empty numeric arrays return
`{}`. Without NumPy, packed inputs arrive as read-only `memoryview` objects.

## Asynchronous calls

`PyEvaluateAsync` returns a promise. Capture the notebook when creating a control
so its callback addresses the Python session where the handler was registered.

```wolfram
With[{nb = EvaluationNotebook[]},
  Button["Add five",
    Then[PyEvaluateAsync[PyOffset[7, 5], "Notebook" -> nb], Print]
  ]
]
```

[Python cell reference](https://wljs.io/llms.mdx/frontend/Cell-types/Python)
