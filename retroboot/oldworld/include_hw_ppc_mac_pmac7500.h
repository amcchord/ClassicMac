/*
 * Power Macintosh 7500/8500/9500 ("TNT") machine definitions
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#ifndef HW_PPC_MAC_PMAC7500_H
#define HW_PPC_MAC_PMAC7500_H

#include "hw/core/boards.h"
#include "qom/object.h"

#define TYPE_PMAC7500_MACHINE MACHINE_TYPE_NAME("pmac7500")
OBJECT_DECLARE_SIMPLE_TYPE(Pmac7500MachineState, PMAC7500_MACHINE)

#define PMAC7500_CHAOS_BASE       0xF0000000U
#define PMAC7500_BANDIT_BASE      0xF2000000U
#define PMAC7500_HAMMERHEAD_BASE  0xF8000000U
#define PMAC7500_ROM_BASE         0xFFC00000U
#define PMAC7500_ROM_SIZE         0x00400000U /* 4 MiB */

struct Pmac7500MachineState {
    /*< private >*/
    MachineState parent_obj;

    /*< public >*/
};

#endif /* HW_PPC_MAC_PMAC7500_H */
