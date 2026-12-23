#ifndef WXFC_H
#define WXFC_H

#include <stddef.h>
#include <stdint.h>

/* Worker runtime. Call from setup, loop, or a dispatched callback. */
void delay(unsigned long milliseconds);
int wxf_pending(void);
int wxf_raise(const char *event_id);

typedef struct WxfArgs WxfArgs;

typedef enum {
	WXF_I8 = 0x00,
	WXF_I16 = 0x01,
	WXF_I32 = 0x02,
	WXF_I64 = 0x03,
	WXF_U8 = 0x10,
	WXF_U16 = 0x11,
	WXF_U32 = 0x12,
	WXF_U64 = 0x13,
	WXF_F32 = 0x22,
	WXF_F64 = 0x23
} WxfNumberType;

/* Arity exceptions for ragged Lists. List nodes are numbered in preorder. */
typedef struct {
	uint32_t node;
	uint32_t length;
} WxfListSize;

typedef struct {
	uint32_t count;
	uint32_t rank;
	const uint32_t *dims;
	const void *data;
	WxfNumberType type;
	unsigned wire_order;    /* Little-endian, potentially unaligned WXF bytes */
	unsigned numeric_array; /* Preserve Wolfram's NumericArray wrapper */
	uint32_t override_count;
	const WxfListSize *overrides;
} WxfArray;

typedef enum {
	WXF_INT,
	WXF_REAL,
	WXF_STRING,
	WXF_ARRAY
} WxfKind;

typedef struct {
	WxfKind kind;

	union {
		int64_t integer;
		double real;
		const char *string;
		const WxfArray *array;
	} as;
} WxfValue;

typedef WxfValue (*WxfFunction)(WxfArgs *args, uint32_t argc);

typedef struct {
	const char *head;
	WxfFunction function;
} WxfBinding;

typedef struct {
	uint64_t hash;
	const WxfBinding *binding;
} WxfSlot;

/*
 * Initialize reusable, caller-owned dispatch slots. Use a power of two for
 * slot_count with room for all bindings. Twice as many slots as bindings keeps
 * probing short. Keep the bindings and names alive while using the slots.
 */
void wxf_dispatch_init(WxfSlot *slots, size_t slot_count, const WxfBinding *bindings,
                       size_t binding_count);

/*
 * Evaluate one uncompressed WXF expression and encode its result.
 * Input, scratch and output are disjoint. The caller owns all buffers.
 * Use allocated storage for scratch, and for output when wxf_output_array will
 * expose native multi-byte elements. Pass NULL, 0 for an unused slot table.
 * Returns output bytes used. Define WXFC_UNCHECKED when compiling wxfc.c to
 * omit hot-path checks for inputs, argument types and buffer capacity.
 */
size_t wxf_eval(const void *input, size_t input_size, void *scratch, size_t scratch_size,
                void *output, size_t output_size, const WxfSlot *slots, size_t slot_count);

/* Each reader consumes one argument, evaluating a registered head on demand. */
WxfValue wxf_next(WxfArgs *args);
int64_t wxf_next_int(WxfArgs *args);
double wxf_next_real(WxfArgs *args);
const char *wxf_next_string(WxfArgs *args);
const WxfArray *wxf_next_array(WxfArgs *args);

/*
 * Aligned scratch for callback data. It and decoded pointers remain valid
 * during the callback and can be returned through WxfValue. Array payloads
 * supplied to wxf_make_array must live in scratch, input, or persistent memory.
 * The dimensions are copied, so a callback-local dimensions array is fine.
 */
void *wxf_alloc(WxfArgs *args, size_t size);
WxfValue wxf_make_array(WxfArgs *args, WxfNumberType type, const void *data, uint32_t rank,
                        const uint32_t *dims);

/*
 * Allocate the final rectangular result and return writable native elements in
 * *data. Call once, only in the outermost callback, and return this WxfValue
 * unchanged. Dimensions are copied. Storage is uninitialized: fill every element.
 * Nonempty byte arrays use the output payload directly. Wider types do so when
 * the payload is naturally aligned and the host is little-endian; otherwise
 * aligned scratch is used. Empty arrays retain the usual empty-list encoding.
 * Metadata uses scratch in either case. Never free or retain *data after this
 * evaluation. The input, scratch and output buffers must still be disjoint.
 */
WxfValue wxf_output_array(WxfArgs *args, WxfNumberType type, uint32_t rank, const uint32_t *dims,
                          void **data);

/* Flat, row-major access, including for ragged Lists. */
int64_t wxf_array_int(const WxfArray *array, uint32_t index);
uint64_t wxf_array_uint(const WxfArray *array, uint32_t index);
double wxf_array_real(const WxfArray *array, uint32_t index);

/* Copy to a native C array of the matching element type, with count elements. */
void wxf_array_copy_native(const WxfArray *array, void *dest);

static inline WxfValue wxf_int(int64_t value)
{
	return (WxfValue){.kind = WXF_INT, .as.integer = value};
}

static inline WxfValue wxf_real(double value)
{
	return (WxfValue){.kind = WXF_REAL, .as.real = value};
}

static inline WxfValue wxf_string(const char *value)
{
	return (WxfValue){.kind = WXF_STRING, .as.string = value};
}

static inline WxfValue wxf_array(const WxfArray *value)
{
	return (WxfValue){.kind = WXF_ARRAY, .as.array = value};
}

#endif
