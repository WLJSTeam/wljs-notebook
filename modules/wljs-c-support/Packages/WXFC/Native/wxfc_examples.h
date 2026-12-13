#ifndef WXFC_EXAMPLES_H
#define WXFC_EXAMPLES_H
/* Example callbacks shared by the CLI and persistent worker. */
#include "wxfc.h"
#include <assert.h>

static WxfValue my_symbol1(WxfArgs *args, uint32_t argc)
{
	assert(argc == 3);
	(void)argc;
	int64_t a = wxf_next_int(args);
	int64_t b = wxf_next_int(args);
	int64_t c = wxf_next_int(args);
	return wxf_int(a + b + c);
}

static WxfValue my_symbol2(WxfArgs *args, uint32_t argc)
{
	assert(argc == 1);
	(void)argc;
	return wxf_array(wxf_next_array(args));
}

static WxfValue my_symbol(WxfArgs *args, uint32_t argc)
{
	/* Convenient identity call for the queued-worker example. */
	if (argc == 1)
		return wxf_next(args);
	assert(argc == 3);
	(void)argc;
	WxfValue first = wxf_next(args);
	if (first.kind == WXF_STRING)
		(void)wxf_next_int(args);
	else {
		assert(first.kind == WXF_ARRAY);
		(void)wxf_next_real(args);
	}
	(void)wxf_next_real(args);
	return first;
}

static const WxfBinding bindings[] = {{"Global`MySymbol1", my_symbol1}, {"MySymbol1", my_symbol1},
                                      {"Global`MySymbol2", my_symbol2}, {"MySymbol2", my_symbol2},
                                      {"Global`MySymbol", my_symbol},   {"MySymbol", my_symbol}};

#endif
