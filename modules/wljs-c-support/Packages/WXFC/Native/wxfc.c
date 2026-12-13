#include "wxfc.h"

#include <float.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
	MAX_RANK = 32,
	MAX_DEPTH = 64,
	PACKED = 0xc1,
	NUMERIC = 0xc2
};

_Static_assert(CHAR_BIT == 8 && sizeof(float) == 4 && sizeof(double) == 8 && FLT_RADIX == 2 &&
                   FLT_MANT_DIG == 24 && DBL_MANT_DIG == 53,
               "WXF requires 8-bit bytes and IEEE binary32/binary64");

typedef struct {
	const unsigned char *cursor;
	const unsigned char *end;
	unsigned char *scratch;
	size_t low;
	size_t high;
	const WxfSlot *slots;
	size_t slot_count;
	unsigned char *output;
	size_t output_size;
	const WxfArray *output_array;
	unsigned output_direct;
} Reader;

struct WxfArgs {
	Reader *reader;
	uint32_t remaining;
	unsigned depth;
};

typedef struct {
	unsigned char *cursor;
	unsigned char *end;
} Writer;

typedef struct {
	const unsigned char *data;
	uint32_t size;
} Text;

static void require(int condition, const char *message)
{
	if (!condition) {
		fprintf(stderr, "wxfc: %s\n", message);
		abort();
	}
}

/* Conditions are side-effect-free so the trusted build can erase them. */
#ifdef WXFC_UNCHECKED
#define check(condition, message) ((void)sizeof(condition))
#else
#define check(condition, message) require(!!(condition), message)
#endif

static const unsigned char *take(Reader *r, size_t size)
{
	check(size <= (size_t)(r->end - r->cursor), "truncated input");
	const unsigned char *data = r->cursor;
	r->cursor += size;
	return data;
}

static unsigned byte(Reader *r)
{
	return *take(r, 1);
}

static uint32_t varuint(Reader *r)
{
	uint32_t value = 0;
	for (unsigned shift = 0; shift <= 28; shift += 7) {
		unsigned next = byte(r);
		check(shift < 28 || next <= 15, "length exceeds 32 bits");
		value |= (uint32_t)(next & 127) << shift;
		if (next < 128)
			return value;
	}
	abort();
}

static Text read_text(Reader *r)
{
	uint32_t size = varuint(r);
	return (Text){take(r, size), size};
}

static int head_is(Text head, const char *name)
{
	return head.size == strlen(name) && memcmp(head.data, name, head.size) == 0;
}

static uint64_t hash_head(Text head)
{
	uint64_t hash = UINT64_C(14695981039346656037);
	for (uint32_t i = 0; i < head.size; ++i)
		hash = (hash ^ head.data[i]) * UINT64_C(1099511628211);
	return hash;
}

static size_t find_slot(const WxfSlot *slots, size_t count, Text head, uint64_t hash)
{
	size_t mask = count - 1;
	size_t first = (size_t)hash & mask;
	size_t index = first;
	do {
		const WxfSlot *slot = &slots[index];
		if (!slot->binding || (slot->hash == hash && head_is(head, slot->binding->head)))
			return index;
		index = (index + 1) & mask;
	} while (index != first);
	return count;
}

void wxf_dispatch_init(WxfSlot *slots, size_t slot_count, const WxfBinding *bindings,
                       size_t binding_count)
{
	require(slots && slot_count && !(slot_count & (slot_count - 1)) &&
	            binding_count <= slot_count && (bindings || !binding_count),
	        "invalid dispatch table capacity");
	for (size_t i = 0; i < slot_count; ++i)
		slots[i] = (WxfSlot){0};

	for (size_t i = 0; i < binding_count; ++i) {
		const WxfBinding *binding = &bindings[i];
		require(binding->head && binding->function, "invalid function binding");
		size_t length = strlen(binding->head);
		require(length && length <= UINT32_MAX, "invalid function head length");
		Text head = {(const unsigned char *)binding->head, (uint32_t)length};
		uint64_t hash = hash_head(head);
		size_t index = find_slot(slots, slot_count, head, hash);
		require(index < slot_count && !slots[index].binding, "duplicate function head");
		slots[index] = (WxfSlot){hash, binding};
	}
}

static const WxfBinding *lookup_head(const Reader *r, Text head)
{
	if (!r->slot_count)
		return NULL;
	size_t index = find_slot(r->slots, r->slot_count, head, hash_head(head));
	return index < r->slot_count ? r->slots[index].binding : NULL;
}

static int list_head(Text head)
{
	return head_is(head, "List") || head_is(head, "System`List");
}

static void *low_alloc(Reader *r, size_t size, size_t alignment)
{
	size_t padding = (-(uintptr_t)(r->scratch + r->low)) & (alignment - 1);
	check(padding <= r->high - r->low && size <= r->high - r->low - padding,
	      "scratch buffer exhausted");
	void *result = r->scratch + r->low + padding;
	r->low += padding + size;
	return result;
}

void *wxf_alloc(WxfArgs *args, size_t size)
{
	return low_alloc(args->reader, size, _Alignof(max_align_t));
}

static WxfListSize *push_override(Reader *r)
{
	check(sizeof(WxfListSize) <= r->high - r->low, "scratch buffer exhausted");
	r->high -= sizeof(WxfListSize);
	return (void *)(r->scratch + r->high);
}

static size_t width(WxfNumberType type)
{
	switch (type) {
	case WXF_I8:
	case WXF_U8:
		return 1;
	case WXF_I16:
	case WXF_U16:
		return 2;
	case WXF_I32:
	case WXF_U32:
	case WXF_F32:
		return 4;
	case WXF_I64:
	case WXF_U64:
	case WXF_F64:
		return 8;
	}
	require(0, "unsupported array element type");
	return 0;
}

static int is_unsigned(WxfNumberType type)
{
	return type >= WXF_U8 && type <= WXF_U64;
}

static int is_real(WxfNumberType type)
{
	return type == WXF_F32 || type == WXF_F64;
}

static uint32_t element_count(uint32_t rank, const uint32_t *dims)
{
	for (uint32_t i = 0; i < rank; ++i)
		if (!dims[i])
			return 0;

	uint32_t count = 1;
	for (uint32_t i = 0; i < rank; ++i) {
		check(count <= UINT32_MAX / dims[i], "too many array elements");
		count *= dims[i];
	}
	return count;
}

static size_t payload_size(uint32_t count, size_t stride)
{
	check(count <= SIZE_MAX / stride, "array payload is too large");
	return count * stride;
}

static int little_endian(void)
{
	const uint16_t one = 1;
	return *(const unsigned char *)&one;
}

static uint64_t load_le(const unsigned char *data, size_t stride)
{
	if (little_endian()) {
		switch (stride) {
		case 1:
			return *data;
		case 2: {
			uint16_t bits;
			memcpy(&bits, data, sizeof(bits));
			return bits;
		}
		case 4: {
			uint32_t bits;
			memcpy(&bits, data, sizeof(bits));
			return bits;
		}
		case 8: {
			uint64_t bits;
			memcpy(&bits, data, sizeof(bits));
			return bits;
		}
		}
	}
	uint64_t bits = 0;
	for (size_t i = 0; i < stride; ++i)
		bits |= (uint64_t)data[i] << (8 * i);
	return bits;
}

static uint64_t load_element(const WxfArray *array, uint32_t index)
{
	check(index < array->count, "array index out of bounds");
	size_t stride = width(array->type);
	const unsigned char *data = (const unsigned char *)array->data + index * stride;
	if (array->wire_order || little_endian())
		return load_le(data, stride);

	uint64_t bits = 0;
	for (size_t i = 0; i < stride; ++i)
		bits = (bits << 8) | data[i];
	return bits;
}

static int64_t signed_integer(uint64_t bits, size_t stride)
{
	uint64_t sign = UINT64_C(1) << (stride * 8 - 1);
	int64_t magnitude = (int64_t)(bits & (sign - 1));
	return bits & sign ? magnitude - (int64_t)(sign - 1) - 1 : magnitude;
}

static double real64(uint64_t bits)
{
	double value;
	memcpy(&value, &bits, sizeof(value));
	return value;
}

int64_t wxf_array_int(const WxfArray *array, uint32_t index)
{
	check(array->type <= WXF_I64, "expected signed integer array");
	return signed_integer(load_element(array, index), width(array->type));
}

uint64_t wxf_array_uint(const WxfArray *array, uint32_t index)
{
	check(is_unsigned(array->type), "expected unsigned integer array");
	return load_element(array, index);
}

double wxf_array_real(const WxfArray *array, uint32_t index)
{
	check(is_real(array->type), "expected real array");
	uint64_t bits = load_element(array, index);
	if (array->type == WXF_F64)
		return real64(bits);
	uint32_t single = (uint32_t)bits;
	float value;
	memcpy(&value, &single, sizeof(value));
	return value;
}

static void copy_elements(void *dest, const void *source, size_t bytes, size_t stride, int swap)
{
	if (!bytes)
		return;
	if (!swap || stride == 1) {
		memcpy(dest, source, bytes);
		return;
	}
	unsigned char *out = dest;
	const unsigned char *in = source;
	for (size_t offset = 0; offset < bytes; offset += stride)
		for (size_t j = 0; j < stride; ++j)
			out[offset + j] = in[offset + stride - 1 - j];
}

void wxf_array_copy_native(const WxfArray *array, void *dest)
{
	size_t stride = width(array->type);
	copy_elements(dest, array->data, payload_size(array->count, stride), stride,
	              array->wire_order && !little_endian());
}

static const WxfArray *save_array(Reader *r, WxfArray array)
{
	size_t dims_size = array.rank * sizeof(uint32_t);
	WxfArray *saved = low_alloc(r, sizeof(*saved) + dims_size, _Alignof(WxfArray));
	void *dims = saved + 1;
	memcpy(dims, array.dims, dims_size);
	array.dims = dims;
	memcpy(saved, &array, sizeof(array));
	return saved;
}

WxfValue wxf_make_array(WxfArgs *args, WxfNumberType type, const void *data, uint32_t rank,
                        const uint32_t *dims)
{
	check(rank && rank <= MAX_RANK, "unsupported array rank");
	uint32_t count = element_count(rank, dims);
	(void)payload_size(count, width(type));
	check(data || !count, "missing array data");
	WxfArray array = {.count = count,
	                  .rank = rank,
	                  .dims = dims,
	                  .data = data,
	                  .type = type,
	                  .numeric_array = is_unsigned(type)};
	return wxf_array(save_array(args->reader, array));
}

static WxfArray read_packed(Reader *r, unsigned token, uint32_t dims[MAX_RANK])
{
	WxfNumberType type = (WxfNumberType)byte(r);
	size_t stride = width(type);
	check(token == NUMERIC || !is_unsigned(type), "unsigned packed array");
	uint32_t rank = varuint(r);
	check(rank && rank <= MAX_RANK, "unsupported array rank");
	for (uint32_t i = 0; i < rank; ++i)
		dims[i] = varuint(r);
	uint32_t count = element_count(rank, dims);
	const void *data = take(r, payload_size(count, stride));
	return (WxfArray){.count = count,
	                  .rank = rank,
	                  .dims = dims,
	                  .data = data,
	                  .type = type,
	                  .wire_order = 1,
	                  .numeric_array = token == NUMERIC};
}

static size_t integer_width(unsigned token)
{
	switch (token) {
	case 'C':
		return 1;
	case 'j':
		return 2;
	case 'i':
		return 4;
	case 'L':
		return 8;
	default:
		return 0;
	}
}

static int64_t read_integer(Reader *r, size_t stride)
{
	return signed_integer(load_le(take(r, stride), stride), stride);
}

typedef struct {
	Reader *reader;
	uint32_t dims[MAX_RANK];
	uint32_t rank;
	uint32_t leaf_rank;
	uint32_t nodes;
	uint32_t overrides;
	WxfNumberType type;
} List;

static void list_node(List *list, uint32_t depth, uint32_t length)
{
	check(depth < MAX_RANK, "unsupported list rank");
	check(list->nodes < UINT32_MAX, "too many nested lists");
	if (depth == list->rank) {
		list->dims[depth] = length;
		++list->rank;
	} else if (list->dims[depth] != length) {
		Reader *r = list->reader;
		if (!list->overrides) {
			size_t padding = (uintptr_t)(r->scratch + r->high) & (_Alignof(WxfListSize) - 1);
			check(padding <= r->high - r->low, "scratch buffer exhausted");
			r->high -= padding;
		}
		WxfListSize size = {list->nodes, length};
		memcpy(push_override(r), &size, sizeof(size));
		++list->overrides;
	}
	++list->nodes;
}

static void list_leaf(List *list, uint32_t rank, WxfNumberType type)
{
	if (!list->leaf_rank) {
		list->leaf_rank = rank;
		list->type = type;
	}
	check(list->leaf_rank == rank, "list elements have different depths");
	check(list->type == type, "list elements have mixed numeric types");
}

static void packed_shape(List *list, const uint32_t *dims, uint32_t depth, uint32_t rank)
{
	list_node(list, depth, *dims);
	if (rank > 1)
		for (uint32_t i = 0; i < *dims; ++i)
			packed_shape(list, dims + 1, depth + 1, rank - 1);
}

static void collect_packed(List *list, uint32_t depth)
{
	Reader *r = list->reader;
	uint32_t dims[MAX_RANK];
	WxfArray packed = read_packed(r, PACKED, dims);
	check(depth + packed.rank <= MAX_RANK, "unsupported list rank");
	packed_shape(list, dims, depth, packed.rank);
	if (!packed.count)
		return;

	WxfNumberType type = is_real(packed.type) ? WXF_F64 : WXF_I64;
	list_leaf(list, depth + packed.rank, type);
	void *dest = low_alloc(r, payload_size(packed.count, 8), 1);
	if (packed.type == type) {
		wxf_array_copy_native(&packed, dest);
		return;
	}
	unsigned char *out = dest;
	for (uint32_t i = 0; i < packed.count; ++i, out += 8) {
		if (type == WXF_F64) {
			double value = wxf_array_real(&packed, i);
			memcpy(out, &value, sizeof(value));
		} else {
			int64_t value = wxf_array_int(&packed, i);
			memcpy(out, &value, sizeof(value));
		}
	}
}

static void collect_list(List *list, uint32_t length, uint32_t depth)
{
	list_node(list, depth, length);
	Reader *r = list->reader;
	for (uint32_t i = 0; i < length; ++i) {
		unsigned token = byte(r);
		size_t stride = integer_width(token);
		if (stride) {
			list_leaf(list, depth + 1, WXF_I64);
			int64_t value = read_integer(r, stride);
			memcpy(low_alloc(r, sizeof(value), 1), &value, sizeof(value));
		} else if (token == 'r') {
			list_leaf(list, depth + 1, WXF_F64);
			double value = real64(load_le(take(r, 8), 8));
			memcpy(low_alloc(r, sizeof(value), 1), &value, sizeof(value));
		} else if (token == 'f') {
			uint32_t children = varuint(r);
			unsigned head_token = byte(r);
			Text head = read_text(r);
			check(head_token == 's' && list_head(head), "expected List head");
			collect_list(list, children, depth + 1);
		} else if (token == PACKED) {
			collect_packed(list, depth + 1);
		} else {
			require(0, "expected numeric list element");
		}
	}
}

static WxfValue read_list(Reader *r, uint32_t length)
{
	const void *data = low_alloc(r, 0, _Alignof(max_align_t));
	size_t start = r->low;
	List list = {.reader = r, .type = WXF_I64};
	collect_list(&list, length, 0);
	check(!list.leaf_rank || list.leaf_rank == list.rank, "list elements have different depths");
	size_t count = (r->low - start) / 8;
	check(count <= UINT32_MAX, "too many list elements");

	/* Entries grow down from the end of scratch. Restore preorder. */
	unsigned char *entries = r->scratch + r->high;
	uint32_t overrides = list.overrides;
	for (uint32_t i = 0; i < overrides / 2; ++i) {
		unsigned char *first = entries + i * sizeof(WxfListSize);
		unsigned char *last = entries + (overrides - 1 - i) * sizeof(WxfListSize);
		WxfListSize temp;
		memcpy(&temp, first, sizeof(temp));
		memcpy(first, last, sizeof(temp));
		memcpy(last, &temp, sizeof(temp));
	}
	WxfArray array = {.count = (uint32_t)count,
	                  .rank = list.rank,
	                  .dims = list.dims,
	                  .data = data,
	                  .type = list.type,
	                  .override_count = overrides,
	                  .overrides = overrides ? (const void *)entries : NULL};
	return wxf_array(save_array(r, array));
}

/* Unread arguments are traversed without executing their heads. */
static void skip_value(Reader *r, unsigned depth)
{
	check(depth <= MAX_DEPTH, "expression nested too deeply");
	unsigned token = byte(r);
	size_t stride = integer_width(token);
	if (stride) {
		(void)take(r, stride);
		return;
	}
	switch (token) {
	case 'r':
		(void)take(r, 8);
		break;
	case 's':
	case 'S':
	case 'B':
	case 'I':
	case 'R':
		(void)read_text(r);
		break;
	case 'f': {
		uint32_t argc = varuint(r);
		skip_value(r, depth + 1);
		for (uint32_t i = 0; i < argc; ++i)
			skip_value(r, depth + 1);
		break;
	}
	case 'A': {
		uint32_t count = varuint(r);
		for (uint32_t i = 0; i < count; ++i) {
			unsigned rule = byte(r);
			check(rule == '-' || rule == ':', "expected association rule");
			skip_value(r, depth + 1);
			skip_value(r, depth + 1);
		}
		break;
	}
	case PACKED:
	case NUMERIC: {
		uint32_t dims[MAX_RANK];
		(void)read_packed(r, token, dims);
		break;
	}
	default:
		require(0, "unsupported WXF token");
	}
}

static WxfValue read_value(Reader *r, unsigned depth)
{
	check(depth <= MAX_DEPTH, "expression nested too deeply");
	unsigned token = byte(r);
	size_t stride = integer_width(token);
	if (stride)
		return wxf_int(read_integer(r, stride));

	switch (token) {
	case 'r':
		return wxf_real(real64(load_le(take(r, 8), 8)));
	case 'S': {
		Text value = read_text(r);
		check(!memchr(value.data, 0, value.size), "NUL in WXF string");
#if SIZE_MAX <= UINT32_MAX
		check(value.size < SIZE_MAX, "string is too long");
#endif
		char *string = low_alloc(r, (size_t)value.size + 1, 1);
		memcpy(string, value.data, value.size);
		string[value.size] = '\0';
		return wxf_string(string);
	}
	case PACKED:
	case NUMERIC: {
		uint32_t dims[MAX_RANK];
		return wxf_array(save_array(r, read_packed(r, token, dims)));
	}
	case 'f': {
		uint32_t argc = varuint(r);
		unsigned head_token = byte(r);
		check(head_token == 's', "expected symbolic function head");
		Text head = read_text(r);
		if (list_head(head))
			return read_list(r, argc);

		const WxfBinding *binding = lookup_head(r, head);
		check(binding != NULL, "unregistered function head");
		WxfArgs args = {r, argc, depth + 1};
		size_t low = r->low, high = r->high;
		WxfValue value = binding->function(&args, argc);
		while (args.remaining) {
			skip_value(r, args.depth);
			--args.remaining;
		}
		if (value.kind == WXF_INT || value.kind == WXF_REAL) {
			r->low = low;
			r->high = high;
		}
		return value;
	}
	default:
		require(0, "unsupported WXF token");
	}
	abort();
}

WxfValue wxf_next(WxfArgs *args)
{
	check(args->remaining, "read past last function argument");
	--args->remaining;
	return read_value(args->reader, args->depth);
}

int64_t wxf_next_int(WxfArgs *args)
{
	WxfValue value = wxf_next(args);
	check(value.kind == WXF_INT, "expected integer argument");
	return value.as.integer;
}

double wxf_next_real(WxfArgs *args)
{
	WxfValue value = wxf_next(args);
	check(value.kind == WXF_REAL, "expected real argument");
	return value.as.real;
}

const char *wxf_next_string(WxfArgs *args)
{
	WxfValue value = wxf_next(args);
	check(value.kind == WXF_STRING, "expected string argument");
	return value.as.string;
}

const WxfArray *wxf_next_array(WxfArgs *args)
{
	WxfValue value = wxf_next(args);
	check(value.kind == WXF_ARRAY, "expected array argument");
	return value.as.array;
}

static unsigned char *reserve(Writer *w, size_t size)
{
	check(size <= (size_t)(w->end - w->cursor), "output buffer exhausted");
	unsigned char *dest = w->cursor;
	w->cursor += size;
	return dest;
}

static void write_byte(Writer *w, unsigned value)
{
	*reserve(w, 1) = (unsigned char)value;
}

static void write_varuint(Writer *w, uint32_t value)
{
	while (value >= 128) {
		write_byte(w, (value & 127) | 128);
		value >>= 7;
	}
	write_byte(w, value);
}

static void write_text(Writer *w, unsigned token, const char *text, size_t length)
{
	check(length <= UINT32_MAX, "output text is too long");
	write_byte(w, token);
	write_varuint(w, (uint32_t)length);
	memcpy(reserve(w, length), text, length);
}

static void write_scalar(Writer *w, unsigned token, uint64_t bits, size_t stride)
{
	unsigned char *out = reserve(w, stride + 1);
	*out++ = (unsigned char)token;
	for (size_t i = 0; i < stride; ++i)
		out[i] = (unsigned char)(bits >> (8 * i));
}

static void write_integer(Writer *w, int64_t value)
{
	if (value >= INT8_MIN && value <= INT8_MAX)
		write_scalar(w, 'C', (uint64_t)value, 1);
	else if (value >= INT16_MIN && value <= INT16_MAX)
		write_scalar(w, 'j', (uint64_t)value, 2);
	else if (value >= INT32_MIN && value <= INT32_MAX)
		write_scalar(w, 'i', (uint64_t)value, 4);
	else
		write_scalar(w, 'L', (uint64_t)value, 8);
}

static void write_real(Writer *w, double value)
{
	uint64_t bits;
	memcpy(&bits, &value, sizeof(bits));
	write_scalar(w, 'r', bits, sizeof(bits));
}

typedef struct {
	uint32_t node;
	uint32_t element;
	uint32_t override;
} ListOutput;

static void write_list(Writer *w, const WxfArray *array, ListOutput *state, uint32_t depth)
{
	uint32_t length = array->dims[depth];
	if (state->override < array->override_count) {
		WxfListSize size;
		memcpy(&size, array->overrides + state->override, sizeof(size));
		if (size.node == state->node) {
			length = size.length;
			++state->override;
		}
	}
	++state->node;
	write_byte(w, 'f');
	write_varuint(w, length);
	write_text(w, 's', "List", 4);
	if (depth + 1 < array->rank) {
		for (uint32_t i = 0; i < length; ++i)
			write_list(w, array, state, depth + 1);
	} else {
		for (uint32_t i = 0; i < length; ++i) {
			uint32_t index = state->element++;
			if (is_real(array->type))
				write_real(w, wxf_array_real(array, index));
			else
				write_integer(w, wxf_array_int(array, index));
		}
	}
}

static void write_array_header(Writer *w, const WxfArray *array)
{
	write_byte(w, array->numeric_array ? NUMERIC : PACKED);
	write_byte(w, array->type);
	write_varuint(w, array->rank);
	for (uint32_t i = 0; i < array->rank; ++i)
		write_varuint(w, array->dims[i]);
}

WxfValue wxf_output_array(WxfArgs *args, WxfNumberType type, uint32_t rank, const uint32_t *dims,
                          void **data)
{
	Reader *r = args->reader;
	require(args->depth == 1, "output arrays require the outermost callback");
	require(!r->output_array, "only one output array may be allocated per evaluation");
	require(data && dims && rank && rank <= MAX_RANK, "invalid output array dimensions");
	size_t stride = width(type);
	/* Reservation checks also apply in the trusted build. */
	uint32_t count = 1;
	for (uint32_t i = 0; i < rank; ++i)
		if (!dims[i]) {
			count = 0;
			break;
		}
	if (count) {
		for (uint32_t i = 0; i < rank; ++i) {
			require(count <= UINT32_MAX / dims[i], "too many output array elements");
			count *= dims[i];
		}
	}
	require(count <= SIZE_MAX / stride, "output array payload is too large");
	size_t bytes = (size_t)count * stride;
	void *payload = NULL;
	if (count) {
		/* Use the encoder's header writer to locate the payload, without
         * adding nonstandard padding to WXF or assuming an aligned buffer. */
		unsigned char header[4 + 5 * (MAX_RANK + 1)];
		Writer w = {header, header + sizeof(header)};
		memcpy(reserve(&w, 2), "8:", 2);
		WxfArray array = {
		    .rank = rank, .dims = dims, .type = type, .numeric_array = is_unsigned(type)};
		write_array_header(&w, &array);
		size_t prefix = (size_t)(w.cursor - header);
		require(prefix <= r->output_size && bytes <= r->output_size - prefix,
		        "output buffer exhausted");
		unsigned char *candidate = r->output + prefix;
		if ((stride == 1 || little_endian()) && (uintptr_t)candidate % stride == 0) {
			payload = candidate;
			r->output_direct = 1;
		}
	}
	if (!payload)
		payload = wxf_alloc(args, bytes);
	WxfValue value = wxf_make_array(args, type, payload, rank, dims);
	r->output_array = value.as.array;
	*data = payload;
	return value;
}

static void write_array(Writer *w, const WxfArray *array, unsigned direct)
{
	if (array->override_count || !array->count) {
		ListOutput state = {0};
		write_list(w, array, &state, 0);
		return;
	}

	write_array_header(w, array);
	size_t stride = width(array->type);
	size_t bytes = payload_size(array->count, stride);
	void *destination = reserve(w, bytes);
	if (direct)
		require(destination == array->data, "output array layout changed");
	else
		copy_elements(destination, array->data, bytes, stride,
		              !array->wire_order && !little_endian());
}

size_t wxf_eval(const void *input, size_t input_size, void *scratch, size_t scratch_size,
                void *output, size_t output_size, const WxfSlot *slots, size_t slot_count)
{
	unsigned char empty_scratch;
	require(input && output && (scratch || !scratch_size), "null buffer");
	unsigned char *base = scratch ? scratch : &empty_scratch;
	Reader r = {.cursor = input,
	            .end = (const unsigned char *)input + input_size,
	            .scratch = base,
	            .high = scratch_size,
	            .slots = slots,
	            .slot_count = slot_count,
	            .output = output,
	            .output_size = output_size};
	require(input_size >= 2 && memcmp(take(&r, 2), "8:", 2) == 0, "expected uncompressed WXF 8:");
	WxfValue result = read_value(&r, 0);
	check(r.cursor == r.end, "trailing bytes after WXF expression");
	require(!r.output_array || (result.kind == WXF_ARRAY && result.as.array == r.output_array),
	        "return the allocated output array unchanged");

	unsigned char *start = output;
	Writer w = {start, start + output_size};
	memcpy(reserve(&w, 2), "8:", 2);
	switch (result.kind) {
	case WXF_INT:
		write_integer(&w, result.as.integer);
		break;
	case WXF_REAL:
		write_real(&w, result.as.real);
		break;
	case WXF_STRING:
		write_text(&w, 'S', result.as.string, strlen(result.as.string));
		break;
	case WXF_ARRAY:
		write_array(&w, result.as.array, r.output_direct);
		break;
	default:
		require(0, "invalid callback return value");
	}
	return (size_t)(w.cursor - start);
}
