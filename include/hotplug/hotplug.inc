.ifndef HOTPLUG_INC
.equ HOTPLUG_INC, 1

.include "gas-macros/equ.inc"
.include "gas-macros/nop.inc"

gas_equ HOTPLUG_, "PATCH_SIZE, 32", "JMP_LEN, 14"

.macro HOTPLUG_LAZY_SLOT name, resolver_fn, ctx_val
.p2align 4
\name:
    .byte 0xff, 0x15, 0x08, 0x00, 0x00, 0x00
    gas_nop8
    .quad hotplug_lazy_trampoline
    .quad \resolver_fn
    .quad \ctx_val
.endm

.endif
