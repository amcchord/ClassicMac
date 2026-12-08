#ifndef CM_VMNET_INFO_H
#define CM_VMNET_INFO_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns a malloc-allocated array of C strings for BSD interface names
/// reported by Apple's `vmnet_copy_shared_interface_list()` (e.g. "en0", "en1").
/// Caller must release with `cm_vmnet_free_interfaces`.
size_t cm_vmnet_copy_shared_interfaces(char ***out_names);

/// Frees the array and strings returned by `cm_vmnet_copy_shared_interfaces`.
void cm_vmnet_free_interfaces(char **names, size_t count);

#ifdef __cplusplus
}
#endif

#endif
