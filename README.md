# `hotplug`

<!-- readmeter:views -->
![README](https://github.com/LIghtJUNction/gh-readmeter/releases/download/portfolio-readmeters/repo-1479905741.gif)![README views (estimated)](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fapi.github.com%2Frepos%2FLIghtJUNction%2Fgh-readmeter%2Freleases%2Fassets%2F872180792&query=%24.download_count&label=README%20%E6%9F%A5%E7%9C%8B%E6%AC%A1%E6%95%B0%EF%BC%88%E4%BC%B0%E7%AE%97%EF%BC%89&style=flat-square&labelColor=24292f&color=087f70)
<!-- /readmeter:views -->

Pure x86_64 Linux GAS assembly **seamless hot-reload & on-demand lazy-materialization engine** (`kind = "lib"`, zero libc, strict System V ABI).

## Features

- **Seamless Hot-Reload (`hotplug_hook` / `hotplug_restore`)**: Rewrites a target function's 14-byte entry with a zero-register-clobbering `jmpq *0(%rip); .quad addr` (full 64-bit address range), saves original bytes for rollback, and supports repeated re-hooking (`v1 -> v2 -> v3 -> restore v1`).
- **On-Demand Lazy Materialization (`HOTPLUG_LAZY_SLOT` / `hotplug_lazy_create`)**: First call invokes `resolver(ctx) -> real_fn`, patches the slot in-place into a 1-instruction direct jump, and tail-calls `real_fn` with all argument registers intact. Every subsequent call runs at native direct-jump speed with zero trampoline overhead.
- **Safe Page Management**: 4KB page-aligned `mprotect` (including cross-page boundary writes), W^X restoration (`PROT_READ | PROT_EXEC`), and `mfence` + `cpuid` I-cache serialization.

## Install & Use

```sh
asmr add hotplug
asmr build
```

```gas
.include "hotplug/hotplug.inc"

HOTPLUG_LAZY_SLOT my_func, my_resolver, 0x1234
```

## Documentation

[Project documentation](https://asmrsh.github.io/hotplug/) is generated from the package manifest and assembly source. Run `asmr docs` to open the same reference locally.
