# tests/test_hotplug.s — Comprehensive test suite for hotplug
# Verifies:
#   1. Hot-reload hook (v1 -> v2 -> v3) preserving all 3 args, + rollback restore to v1
#   2. Static HOTPLUG_LAZY_SLOT: resolver runs ONCE on 1st call, direct-jumps on calls 2..50
#   3. Dynamic hotplug_lazy_create / destroy: mmap-allocated slot resolves once, direct-jumps after
#   4. Invalid/null pointer error codes returned cleanly without crashing

.include "hotplug/hotplug.inc"

.equ SYS_WRITE, 1
.equ SYS_EXIT,  60

.section .rodata
msg_ok:
    .ascii "✓ hotplug test passed (hot-reload, rollback, static & dynamic lazy-bind)\n"
.equ msg_ok_len, . - msg_ok

msg_fail:
    .ascii "✗ hotplug test FAILED\n"
.equ msg_fail_len, . - msg_fail

.section .bss
.align 8
patch_slot:
    .space HOTPLUG_PATCH_SIZE
static_resolve_cnt:
    .quad 0
dyn_resolve_cnt:
    .quad 0

.section .text

# Target function v1: returns (rdi + rsi + rdx). Padded >= 16 bytes for 14-byte hook.
.p2align 4
target_fn:
    movq  %rdi, %rax
    addq  %rsi, %rax
    addq  %rdx, %rax
    ret
    .rept 16
    nop
    .endr

# Replacement v2: returns (rdi * rsi + rdx)
.p2align 4
repl_v2:
    movq  %rdi, %rax
    imulq %rsi, %rax
    addq  %rdx, %rax
    ret

# Replacement v3: returns (rdi + rsi + rdx + 100)
.p2align 4
repl_v3:
    movq  %rdi, %rax
    addq  %rsi, %rax
    addq  %rdx, %rax
    addq  $100, %rax
    ret

# Materialized target for static lazy slot: returns (rdi * 10 + rsi)
.p2align 4
lazy_impl_static:
    imulq $10, %rdi, %rax
    addq  %rsi, %rax
    ret

# Resolver for static lazy slot: expects ctx == 0xCAFE, increments counter, returns lazy_impl_static
.p2align 4
static_resolver:
    cmpq  $0xcafe, %rdi
    jne   .Lsr_bad
    incq  static_resolve_cnt(%rip)
    leaq  lazy_impl_static(%rip), %rax
    ret
.Lsr_bad:
    xorq  %rax, %rax
    ret

# Static on-demand lazy slot
HOTPLUG_LAZY_SLOT lazy_calc, static_resolver, 0xcafe

# Materialized target for dynamic lazy slot: returns (rdi - rsi)
.p2align 4
lazy_impl_dyn:
    movq  %rdi, %rax
    subq  %rsi, %rax
    ret

# Resolver for dynamic lazy slot: expects ctx == 0xBEEF
.p2align 4
dyn_resolver:
    cmpq  $0xbeef, %rdi
    jne   .Ldr_bad
    incq  dyn_resolve_cnt(%rip)
    leaq  lazy_impl_dyn(%rip), %rax
    ret
.Ldr_bad:
    xorq  %rax, %rax
    ret

.globl _start
_start:
    # --- Test 1: Hot-reload v1 -> v2 -> v3 -> restore v1 ---
    movq  $3, %rdi
    movq  $4, %rsi
    movq  $5, %rdx
    call  target_fn
    cmpq  $12, %rax             # 3 + 4 + 5 = 12
    jne   .Lfail

    # Hook target_fn -> repl_v2
    leaq  patch_slot(%rip), %rdi
    leaq  target_fn(%rip), %rsi
    leaq  repl_v2(%rip), %rdx
    call  hotplug_hook
    testq %rax, %rax
    jnz   .Lfail

    leaq  patch_slot(%rip), %rdi
    call  hotplug_is_active
    cmpq  $1, %rax
    jne   .Lfail

    movq  $3, %rdi
    movq  $4, %rsi
    movq  $5, %rdx
    call  target_fn
    cmpq  $17, %rax             # 3 * 4 + 5 = 17
    jne   .Lfail

    # Re-hook target_fn -> repl_v3 (must preserve original v1 bytes!)
    leaq  patch_slot(%rip), %rdi
    leaq  target_fn(%rip), %rsi
    leaq  repl_v3(%rip), %rdx
    call  hotplug_hook
    testq %rax, %rax
    jnz   .Lfail

    movq  $3, %rdi
    movq  $4, %rsi
    movq  $5, %rdx
    call  target_fn
    cmpq  $112, %rax            # 3 + 4 + 5 + 100 = 112
    jne   .Lfail

    # Restore original target_fn (v1)
    leaq  patch_slot(%rip), %rdi
    call  hotplug_restore
    testq %rax, %rax
    jnz   .Lfail

    leaq  patch_slot(%rip), %rdi
    call  hotplug_is_active
    testq %rax, %rax
    jnz   .Lfail

    movq  $3, %rdi
    movq  $4, %rsi
    movq  $5, %rdx
    call  target_fn
    cmpq  $12, %rax             # restored to 3 + 4 + 5 = 12
    jne   .Lfail

    # --- Test 2: Static HOTPLUG_LAZY_SLOT (first call resolves, next 49 direct-jump) ---
    cmpq  $0, static_resolve_cnt(%rip)
    jne   .Lfail

    movq  $4, %rdi
    movq  $2, %rsi
    call  lazy_calc
    cmpq  $42, %rax             # 4 * 10 + 2 = 42
    jne   .Lfail
    cmpq  $1, static_resolve_cnt(%rip)
    jne   .Lfail

    # Call 49 more times — resolver must NOT run again
    movq  $49, %rbx
.Lstatic_loop:
    movq  $7, %rdi
    movq  $3, %rsi
    call  lazy_calc
    cmpq  $73, %rax
    jne   .Lfail
    decq  %rbx
    jnz   .Lstatic_loop

    cmpq  $1, static_resolve_cnt(%rip)
    jne   .Lfail

    # --- Test 3: Dynamic hotplug_lazy_create / destroy ---
    leaq  dyn_resolver(%rip), %rdi
    movq  $0xbeef, %rsi
    call  hotplug_lazy_create
    testq %rax, %rax
    jz    .Lfail
    movq  %rax, %r12            # dynamic callable slot ptr

    cmpq  $0, dyn_resolve_cnt(%rip)
    jne   .Lfail

    movq  $100, %rdi
    movq  $58, %rsi
    call  *%r12
    cmpq  $42, %rax
    jne   .Lfail
    cmpq  $1, dyn_resolve_cnt(%rip)
    jne   .Lfail

    # Second call: direct jump, resolver still == 1
    movq  $90, %rdi
    movq  $15, %rsi
    call  *%r12
    cmpq  $75, %rax
    jne   .Lfail
    cmpq  $1, dyn_resolve_cnt(%rip)
    jne   .Lfail

    movq  %r12, %rdi
    call  hotplug_lazy_destroy
    testq %rax, %rax
    jnz   .Lfail

    # --- Test 4: Null argument validation ---
    xorq  %rdi, %rdi
    xorq  %rsi, %rsi
    xorq  %rdx, %rdx
    call  hotplug_hook
    testq %rax, %rax
    jns   .Lfail                # must return negative errno

    xorq  %rdi, %rdi
    call  hotplug_restore
    testq %rax, %rax
    jns   .Lfail

    # Pass!
    movq  $SYS_WRITE, %rax
    movq  $1, %rdi
    leaq  msg_ok(%rip), %rsi
    movq  $msg_ok_len, %rdx
    syscall
    movq  $SYS_EXIT, %rax
    xorq  %rdi, %rdi
    syscall

.Lfail:
    movq  $SYS_WRITE, %rax
    movq  $2, %rdi
    leaq  msg_fail(%rip), %rsi
    movq  $msg_fail_len, %rdx
    syscall
    movq  $SYS_EXIT, %rax
    movq  $1, %rdi
    syscall
