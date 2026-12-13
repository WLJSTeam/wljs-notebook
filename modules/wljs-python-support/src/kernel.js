const codemirror = window.SupportedCells['codemirror'].context;

const keywords = new Set((
    'and as assert async await break class continue def del elif else except finally for ' +
    'from global if import in is lambda nonlocal not or pass raise return try while with yield'
).split(' '));

const number = /^(?:0x(?:_?[\da-f])+|0o(?:_?[0-7])+|0b(?:_?[01])+|(?:\d(?:_?\d)*(?:\.(?:\d(?:_?\d)*)?)?|\.\d(?:_?\d)*)(?:e[+-]?\d(?:_?\d)*)?j?)/i;

function readString(stream, state) {
    while (!stream.eol()) {
        if (stream.match(state.quote)) {
            state.quote = null;
            break;
        }
        if (stream.next() === '\\') {
            if (stream.eol()) return 'string';
            stream.next();
        }
    }
    if (state.quote?.length === 1) state.quote = null;
    return 'string';
}

const python = codemirror.StreamLanguage.define({
    name: 'python',
    startState: () => ({quote: null}),
    blankLine(state) {
        if (state.quote?.length === 1) state.quote = null;
    },
    token(stream, state) {
        if (state.quote) return readString(stream, state);
        if (stream.eatSpace()) return null;
        if (stream.eat('#')) {
            stream.skipToEnd();
            return 'comment';
        }

        const string = stream.match(/^(?:[rubft]|br|rb|fr|rf|tr|rt)?("""|'''|"|')/i);
        if (string) {
            state.quote = string[1];
            return readString(stream, state);
        }
        if (stream.match(number)) return 'number';

        const word = stream.match(/^[_\p{ID_Start}][_\p{ID_Continue}]*/u);
        if (word) {
            if (keywords.has(word[0])) return 'keyword';
            if (word[0] === 'True' || word[0] === 'False') return 'bool';
            if (word[0] === 'None') return 'null';
            return 'variableName';
        }

        if (stream.eat(/[+\-*\/%@&|^~<>=!:]/)) return 'operator';
        stream.next();
        return null;
    }
});

window.SupportedLanguages.push({
    check: (r) => r !== null && /\.py$/.test(r[0]),
    plugins: [python, codemirror.EditorView.editorAttributes.of({class: 'clang-py'})],
    name: python.name
});
