/* Minimal SDK fallback for the worker. Zig supplies the Mach types and
   libSystem symbols, but not this generated header. -idirafter keeps a full
   installed SDK header authoritative when available. */
#ifndef WXFC_MACH_VM_FALLBACK_H
#define WXFC_MACH_VM_FALLBACK_H
#include <mach/mach.h>
#ifdef __cplusplus
extern "C" {
#endif
extern kern_return_t mach_vm_deallocate(vm_map_t target,
    mach_vm_address_t address, mach_vm_size_t size);
extern kern_return_t mach_vm_map(vm_map_t target, mach_vm_address_t *address,
    mach_vm_size_t size, mach_vm_offset_t mask, int flags,
    mem_entry_name_port_t object, memory_object_offset_t offset, boolean_t copy,
    vm_prot_t current_protection, vm_prot_t maximum_protection,
    vm_inherit_t inheritance);
#ifdef __cplusplus
}
#endif
#endif
