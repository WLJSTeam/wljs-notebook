const codemirror = window.SupportedCells['codemirror'].context;

const keywords = new Set((
    'auto break case const continue default do else enum extern for goto if inline ' +
    'register restrict return sizeof static struct switch typedef union volatile while ' +
    '_Alignas _Alignof _Atomic _Generic _Noreturn _Static_assert _Thread_local ' +
    'alignas alignof constexpr static_assert thread_local typeof typeof_unqual'
).split(' '));

const types = new Set((
    'void char short int long signed unsigned float double bool _Bool _BitInt _Complex _Imaginary ' +
    'size_t ptrdiff_t wchar_t intptr_t uintptr_t intmax_t uintmax_t FILE ' +
    'WxfArgs WxfArray WxfBinding WxfFunction WxfKind WxfListSize WxfNumberType WxfSlot WxfValue'
).split(' '));

const float = /^(?:0x(?:[\da-f]+(?:\.[\da-f]*)?|\.[\da-f]+)p[+-]?\d+|(?:\d+\.\d*|\.\d+)(?:e[+-]?\d+)?|\d+e[+-]?\d+)[fl]?/i;
const integer = /^(?:0x[\da-f]+|0b[01]+|\d+)(?:u(?:ll?)?|ll?u?)?/i;
const directive = /^[ \t]*#[ \t]*(?:include\b[ \t]*(?:<[^>]*>|"[^"]*")|[A-Za-z_]\w*)/;

function readBlockComment(stream, state) {
    if (stream.skipTo('*/')) {
        stream.match('*/');
        state.blockComment = false;
    } else {
        stream.skipToEnd();
    }
    return 'comment';
}

function readString(stream, state) {
    while (!stream.eol()) {
        const ch = stream.next();
        if (ch === state.quote) break;
        if (ch === '\\') {
            if (stream.eol()) return 'string';
            stream.next();
        }
    }
    state.quote = null;
    return 'string';
}

const c = codemirror.StreamLanguage.define({
    name: 'c',
    startState: () => ({blockComment: false, quote: null}),
    blankLine(state) { state.quote = null; },
    token(stream, state) {
        if (state.blockComment) return readBlockComment(stream, state);
        if (state.quote) return readString(stream, state);
        if (stream.sol() && stream.match(directive)) return 'meta';
        if (stream.eatSpace()) return null;
        if (stream.match('//')) {
            stream.skipToEnd();
            return 'comment';
        }
        if (stream.match('/*')) {
            state.blockComment = true;
            return readBlockComment(stream, state);
        }

        const literal = stream.match(/^(?:u8|[LuU])?(["'])/);
        if (literal) {
            state.quote = literal[1];
            return readString(stream, state);
        }
        if (stream.match(float) || stream.match(integer)) return 'number';

        const word = stream.match(/^[_\p{ID_Start}][_\p{ID_Continue}]*/u);
        if (word) {
            const name = word[0];
            if (keywords.has(name)) return 'keyword';
            if (types.has(name) || /^u?int(?:_fast|_least)?(?:8|16|32|64)_t$/.test(name)) return 'typeName';
            if (name === 'true' || name === 'false') return 'bool';
            if (name === 'NULL' || name === 'nullptr') return 'null';
            return 'variableName';
        }

        if (stream.eat(/[+\-*\/%&|^~<>=!?:.]/)) return 'operator';
        stream.next();
        return null;
    }
});

window.SupportedLanguages.push({
    check: (r) => r !== null && /\.c$/.test(r[0]),
    plugins: [c, codemirror.EditorView.editorAttributes.of({class: 'clang-c'})],
    name: c.name
});
