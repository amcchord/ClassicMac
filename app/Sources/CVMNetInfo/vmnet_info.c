#include "vmnet_info.h"

#include <stdlib.h>
#include <string.h>
#include <vmnet/vmnet.h>
#include <xpc/xpc.h>

size_t cm_vmnet_copy_shared_interfaces(char ***out_names) {
    if (!out_names) {
        return 0;
    }
    *out_names = NULL;

    xpc_object_t if_list = vmnet_copy_shared_interface_list();
    if (!if_list) {
        return 0;
    }

    size_t raw_count = xpc_array_get_count(if_list);
    if (raw_count == 0) {
        xpc_release(if_list);
        return 0;
    }

    char **names = (char **)calloc(raw_count, sizeof(char *));
    if (!names) {
        xpc_release(if_list);
        return 0;
    }

    size_t count = 0;
    for (size_t i = 0; i < raw_count; i++) {
        const char *str = xpc_array_get_string(if_list, i);
        if (!str || str[0] == '\0') {
            continue;
        }
        char *dup = strdup(str);
        if (!dup) {
            continue;
        }
        names[count++] = dup;
    }

    xpc_release(if_list);
    if (count == 0) {
        free(names);
        return 0;
    }

    *out_names = names;
    return count;
}

void cm_vmnet_free_interfaces(char **names, size_t count) {
    if (!names) {
        return;
    }
    for (size_t i = 0; i < count; i++) {
        free(names[i]);
    }
    free(names);
}
