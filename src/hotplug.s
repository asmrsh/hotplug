# src/hotplug.s — Pure x86_64 Linux GAS hot-reload & on-demand lazy-materialization engine
# Zero libc dependencies; strict System V AMD64 ABI.
#
# Uses 14-byte RIP-relative indirect jump (`FF 25 00 00 00 00 <imm64>`) so:
#   - Zero registers are clobbered (preserves all args & %rax)
#   - Full 64-bit address range (works across mmap / >2GB boundaries)
#   - W^X enforced: pages are flipped RWX only during the 14-byte write, then restored RX.

.include "gas-macros/equ.inc"
.include "gas-macros/elf.inc"

gas_enum SYS_, 9, MMAP, MPROTECT, MUNMAP

gas_equ PROT_, "READ, 1", "WRITE, 2", "EXEC, 4", "RW, 3", "RX, 5", "RWX, 7"

gas_equ MAP_, "PRIVATE, 0x02", "ANON, 0x20", "FLAGS, 0x22"

.equ PAGE_SIZE,    4096
.equ PAGE_MASK,    -4096
.equ EINVAL_NEG,   -22

# HotplugPatch layout (32 bytes):
gas_equ HP_, "TARGET, 0", "ORIG, 8", "ACTIVE, 24", "JMP_LEN, 14"

.section .text

# Internal: hotplug_sync_icache() — serialize instruction fetch after self-modifying write
hotplug_sync_icache:
    pushq %rbx
    mfence
    xorl  %eax, %eax
    cpuid
    popq  %rbx
    ret

# Internal: hotplug_write_bytes(rdi=dst, rsi=src, rdx=len) -> rax = 0 ok, <0 -errno
# Handles 4KB page alignment (including cross-page writes), flips RWX -> writes -> restores RX.
hotplug_write_bytes:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15

    movq  %rdi, %r12            # dst
    movq  %rsi, %r13            # src
    movq  %rdx, %r14            # len

    # Compute 4KB-aligned page start & total length covering [dst, dst + len)
    movq  %r12, %r15
    andq  $PAGE_MASK, %r15      # page_start
    leaq  -1(%r12,%r14,1), %rcx # last_byte
    andq  $PAGE_MASK, %rcx
    subq  %r15, %rcx
    addq  $PAGE_SIZE, %rcx      # mprotect_len (4096 or 8192)
    pushq %rcx                  # save mprotect_len

    # mprotect(page_start, mprotect_len, PROT_READ|PROT_WRITE|PROT_EXEC)
    movq  $SYS_MPROTECT, %rax
    movq  %r15, %rdi
    movq  %rcx, %rsi
    movq  $PROT_RWX, %rdx
    syscall
    testq %rax, %rax
    js    .Lhwb_err

    # Copy len bytes from src -> dst
    xorq  %rcx, %rcx
.Lhwb_copy:
    cmpq  %r14, %rcx
    jae   .Lhwb_copied
    movb  (%r13,%rcx,1), %al
    movb  %al, (%r12,%rcx,1)
    incq  %rcx
    jmp   .Lhwb_copy
.Lhwb_copied:

    # Restore W^X: mprotect(page_start, mprotect_len, PROT_READ|PROT_EXEC)
    movq  $SYS_MPROTECT, %rax
    movq  %r15, %rdi
    movq  (%rsp), %rsi
    movq  $PROT_RX, %rdx
    syscall
    testq %rax, %rax
    js    .Lhwb_err

    call  hotplug_sync_icache
    xorq  %rax, %rax

.Lhwb_err:
    popq  %rcx
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbp
    ret

# Internal: hotplug_write_jmp14(rdi=slot_addr, rsi=target_fn) -> rax = 0 ok, <0 -errno
hotplug_write_jmp14:
    pushq %rbp
    movq  %rsp, %rbp
    subq  $16, %rsp
    # Build 14-byte `jmpq *0(%rip); .quad target_fn` on stack
    movb  $0xff, 0(%rsp)
    movb  $0x25, 1(%rsp)
    movl  $0x00000000, 2(%rsp)
    movq  %rsi, 6(%rsp)

    movq  %rsp, %rsi
    movq  $HP_JMP_LEN, %rdx
    call  hotplug_write_bytes
    leave
    ret

# hotplug_hook(rdi=patch, rsi=target_fn, rdx=replacement_fn) -> rax = 0 ok, <0 -errno
# Rewrites target_fn entry to jump to replacement_fn. Saves original 14 bytes
# on first hook (so repeated re-hooks still restore cleanly to original target).
.gas_comdat hotplug_hook
.globl hotplug_hook
hotplug_hook:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %r12
    pushq %r13
    pushq %r14

    testq %rdi, %rdi
    jz    .Lhh_einval
    testq %rsi, %rsi
    jz    .Lhh_einval
    testq %rdx, %rdx
    jz    .Lhh_einval

    movq  %rdi, %r12            # patch
    movq  %rsi, %r13            # target_fn
    movq  %rdx, %r14            # replacement_fn

    # Save original 14 bytes only if patch is not already active on same target
    cmpq  $1, HP_ACTIVE(%r12)
    jne   .Lhh_save_orig
    cmpq  %r13, HP_TARGET(%r12)
    je    .Lhh_do_write

.Lhh_save_orig:
    movq  %r13, HP_TARGET(%r12)
    xorq  %rcx, %rcx
.Lhh_save_loop:
    cmpq  $HP_JMP_LEN, %rcx
    jae   .Lhh_do_write
    movb  (%r13,%rcx,1), %al
    movb  %al, HP_ORIG(%r12,%rcx,1)
    incq  %rcx
    jmp   .Lhh_save_loop

.Lhh_do_write:
    movq  %r13, %rdi
    movq  %r14, %rsi
    call  hotplug_write_jmp14
    testq %rax, %rax
    js    .Lhh_done
    movq  $1, HP_ACTIVE(%r12)
    xorq  %rax, %rax
    jmp   .Lhh_done

.Lhh_einval:
    movq  $EINVAL_NEG, %rax

.Lhh_done:
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbp
    ret

# hotplug_restore(rdi=patch) -> rax = 0 ok, <0 -errno
# Restores the original 14 entry bytes saved by hotplug_hook.
.gas_comdat hotplug_restore
.globl hotplug_restore
hotplug_restore:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %r12

    testq %rdi, %rdi
    jz    .Lhr_einval
    cmpq  $1, HP_ACTIVE(%rdi)
    jne   .Lhr_noop
    movq  HP_TARGET(%rdi), %rax
    testq %rax, %rax
    jz    .Lhr_einval

    movq  %rdi, %r12
    movq  HP_TARGET(%r12), %rdi
    leaq  HP_ORIG(%r12), %rsi
    movq  $HP_JMP_LEN, %rdx
    call  hotplug_write_bytes
    testq %rax, %rax
    js    .Lhr_done
    movq  $0, HP_ACTIVE(%r12)
    xorq  %rax, %rax
    jmp   .Lhr_done

.Lhr_noop:
    xorq  %rax, %rax
    jmp   .Lhr_done

.Lhr_einval:
    movq  $EINVAL_NEG, %rax

.Lhr_done:
    popq  %r12
    popq  %rbp
    ret

# hotplug_is_active(rdi=patch) -> rax = 1 if hooked, 0 otherwise
.gas_comdat hotplug_is_active
.globl hotplug_is_active
hotplug_is_active:
    testq %rdi, %rdi
    jz    .Lhia_zero
    movq  HP_ACTIVE(%rdi), %rax
    ret
.Lhia_zero:
    xorq  %rax, %rax
    ret

# hotplug_lazy_create(rdi=resolver_fn, rsi=ctx) -> rax = callable slot ptr (or 0 on failure)
# Allocates a 4KB page, emits the 38-byte lazy-binding slot, and flips to PROT_READ|PROT_EXEC.
.gas_comdat hotplug_lazy_create
.globl hotplug_lazy_create
hotplug_lazy_create:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %r12
    pushq %r13
    pushq %r14

    testq %rdi, %rdi
    jz    .Lhlc_fail

    movq  %rdi, %r12            # resolver_fn
    movq  %rsi, %r13            # ctx

    # mmap(NULL, 4096, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0)
    movq  $SYS_MMAP, %rax
    xorq  %rdi, %rdi
    movq  $PAGE_SIZE, %rsi
    movq  $PROT_RW, %rdx
    movq  $MAP_FLAGS, %r10
    movq  $-1, %r8
    xorq  %r9, %r9
    syscall
    cmpq  $-4095, %rax
    jae   .Lhlc_fail
    movq  %rax, %r14            # slot_ptr

    # +0..5: callq *8(%rip) -> +14
    movb  $0xff, 0(%r14)
    movb  $0x15, 1(%r14)
    movl  $0x00000008, 2(%r14)
    # +6..13: 8-byte NOP
    movb  $0x0f, 6(%r14)
    movb  $0x1f, 7(%r14)
    movb  $0x84, 8(%r14)
    movb  $0x00, 9(%r14)
    movl  $0x00000000, 10(%r14)
    # +14: hotplug_lazy_trampoline
    leaq  hotplug_lazy_trampoline(%rip), %rax
    movq  %rax, 14(%r14)
    # +22: resolver_fn
    movq  %r12, 22(%r14)
    # +30: ctx
    movq  %r13, 30(%r14)

    # Flip page to W^X PROT_READ|PROT_EXEC
    movq  $SYS_MPROTECT, %rax
    movq  %r14, %rdi
    movq  $PAGE_SIZE, %rsi
    movq  $PROT_RX, %rdx
    syscall
    testq %rax, %rax
    js    .Lhlc_mprot_fail

    call  hotplug_sync_icache
    movq  %r14, %rax
    jmp   .Lhlc_done

.Lhlc_mprot_fail:
    movq  $SYS_MUNMAP, %rax
    movq  %r14, %rdi
    movq  $PAGE_SIZE, %rsi
    syscall
.Lhlc_fail:
    xorq  %rax, %rax
.Lhlc_done:
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbp
    ret

# hotplug_lazy_destroy(rdi=slot_ptr) -> rax = 0 ok, <0 -errno
.gas_comdat hotplug_lazy_destroy
.globl hotplug_lazy_destroy
hotplug_lazy_destroy:
    testq %rdi, %rdi
    jz    .Lhld_einval
    movq  $SYS_MUNMAP, %rax
    movq  $PAGE_SIZE, %rsi
    syscall
    ret
.Lhld_einval:
    movq  $EINVAL_NEG, %rax
    ret

# hotplug_lazy_trampoline — invoked on the FIRST call to any lazy slot via `callq *8(%rip)`.
# Entry stack: (%rsp) = slot_addr + 6, 8(%rsp) = original caller return address (%rsp is 16B-aligned).
# Resolves real target via resolver(ctx), patches slot[0..14) to direct jmp14,
# restores all GP argument/caller-saved registers, and tail-calls real_fn_addr via `ret`.
.gas_comdat hotplug_lazy_trampoline
.globl hotplug_lazy_trampoline
hotplug_lazy_trampoline:
    # Save all argument + caller-saved GP registers + rbx (10 pushes = 80 bytes -> 16B aligned)
    pushq %rax
    pushq %rdi
    pushq %rsi
    pushq %rdx
    pushq %rcx
    pushq %r8
    pushq %r9
    pushq %r10
    pushq %r11
    pushq %rbx

    # 80(%rsp) holds (slot_addr + 6)
    movq  80(%rsp), %rbx
    subq  $6, %rbx              # rbx = slot_addr

    # Call resolver_fn(ctx) -> rax = real_fn_addr
    movq  30(%rbx), %rdi        # ctx
    movq  22(%rbx), %rax        # resolver_fn
    call  *%rax
    testq %rax, %rax
    jz    .Lhlt_null

    # Stash real_fn_addr in 80(%rsp) (replacing slot_addr+6) and patch slot[0..14)
    movq  %rax, 80(%rsp)         # asff: allow (replace lazy slot's synthetic return address)
    movq  %rbx, %rdi
    movq  %rax, %rsi
    call  hotplug_write_jmp14
    jmp   .Lhlt_done

.Lhlt_null:
    # Resolver returned NULL: redirect tail-call to internal zero-return stub
    leaq  hotplug_null_stub(%rip), %rax
    movq  %rax, 80(%rsp)         # asff: allow (same slot return address on resolver failure)

.Lhlt_done:
    # Restore all saved registers and `ret` directly into target (at 80(%rsp))
    popq  %rbx
    popq  %r11
    popq  %r10
    popq  %r9
    popq  %r8
    popq  %rcx
    popq  %rdx
    popq  %rsi
    popq  %rdi
    popq  %rax
    ret

hotplug_null_stub:
    xorq  %rax, %rax
    ret
