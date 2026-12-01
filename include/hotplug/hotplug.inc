.ifndef HOTPLUG_INC
.equ HOTPLUG_INC, 1

.equ HOTPLUG_PATCH_SIZE, 32
.equ HOTPLUG_JMP_LEN,    14

.macro HOTPLUG_LAZY_SLOT name, resolver_fn, ctx_val
.p2align 4
\name:
    .byte 0xff, 0x15, 0x08, 0x00, 0x00, 0x00
    .byte 0x0f, 0x1f, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00
    .quad hotplug_lazy_trampoline
    .quad \resolver_fn
    .quad \ctx_val
.endm

.endif
