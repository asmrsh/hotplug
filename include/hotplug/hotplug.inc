.ifndef HOTPLUG_INC
.equ HOTPLUG_INC, 1

.include "gas-macros/equ.inc"
.include "gas-macros/nop.inc"

# HotplugPatch struct size (32 bytes):
#   +0:  target_addr (8B)
#   +8:  orig_bytes  (16B, saves 14-byte entry)
#   +24: active      (8B, 0=inactive, 1=hooked)
gas_equ HOTPLUG_, "PATCH_SIZE, 32", "JMP_LEN, 14"

# Emit a static on-demand lazy-binding slot in .text.
# First call invokes resolver(ctx) -> real_fn_addr, patches the 14-byte entry
# in-place to `jmpq *0(%rip); .quad real_fn_addr`, and tail-calls real_fn_addr
# with all argument registers preserved. Subsequent calls jump directly.
# Pass only the label to emit the 14-byte prefix for a dynamic slot.
.macro HOTPLUG_LAZY_SLOT name, resolver_fn=, ctx_val=
.p2align 4
\name:
    .byte 0xff, 0x15, 0x08, 0x00, 0x00, 0x00  # callq *8(%rip)
    gas_nop8
    .ifnb \resolver_fn
    .quad hotplug_lazy_trampoline                   # +14
    .quad \resolver_fn                              # +22
    .quad \ctx_val                                  # +30
    .endif
.endm

# API (Linux x86_64 System V ABI):
#   hotplug_hook(rdi=patch, rsi=target_fn, rdx=replacement_fn) -> rax (0 ok, <0 err)
#   hotplug_restore(rdi=patch)                                 -> rax (0 ok, <0 err)
#   hotplug_is_active(rdi=patch)                               -> rax (0 or 1)
#   hotplug_lazy_create(rdi=resolver_fn, rsi=ctx)              -> rax (slot_ptr or 0)
#   hotplug_lazy_destroy(rdi=slot_ptr)                         -> rax (0 ok, <0 err)
#   hotplug_lazy_trampoline                                    (internal stub target)

.endif
