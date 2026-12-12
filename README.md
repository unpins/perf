# perf

[perf](https://perf.wiki.kernel.org/) — the Linux profiler: counts hardware and software events, samples call stacks, and traces system calls and kernel tracepoints. A single self-contained binary, built natively for Linux.

[![CI](https://github.com/unpins/perf/actions/workflows/perf.yml/badge.svg)](https://github.com/unpins/perf/actions)
![Linux](https://img.shields.io/badge/Linux-✓-success?logo=linux&logoColor=white)

Part of the [unpins](https://unpins.org) catalog; install it with [`unpin`](https://github.com/unpins/unpin): `unpin install perf`.

Linux-only: perf is built on the Linux kernel's `perf_event_open` interface.

## Usage

Run the `perf` program with [unpin](https://github.com/unpins/unpin):

```bash
unpin perf stat -- ls                         # count cycles, instructions, … for a command
unpin perf record -g -- ./myprogram           # sample call stacks into perf.data
unpin perf report                             # browse the samples
unpin perf top                                # live view of the hottest functions
```

To install it onto your PATH:

```bash
unpin install perf
```

## Man pages

The man pages are embedded — read them with `unpin man perf` or, for a subcommand, `unpin man perf perf-record`.

## Build locally

```bash
nix build github:unpins/perf
./result/bin/perf --version
```

Or run directly:

```bash
nix run github:unpins/perf -- --version
```

The first invocation will offer to add the [unpins.cachix.org](https://unpins.cachix.org) substituter so most pulls come pre-built.

## Manual download

The [Releases](https://github.com/unpins/perf/releases) page has standalone binaries for manual download.

## Build notes

- **Platform:** Linux only (`perf_event_open`).
- **Disassembly:** `perf annotate` disassembles with the built-in capstone, so it needs no `objdump`.
- **Source lines:** `perf report --sort srcline` and `perf annotate` read file and line from the program's debug info with the built-in libdw. Upstream 7.3.5 failed this lookup for every position-independent executable and fell back to running `addr2line`; a patch fixes the lookup.
- **Call stacks of lld-linked programs:** `perf record --call-graph dwarf` stopped after one frame in programs linked with LLVM's lld (`address range overlaps an existing module`); a patch fixes how perf places them in memory.
- **`perf archive` and `perf iostat`:** upstream's scripts run in busybox's shell built into the binary, and the commands `perf archive` calls (`tar`, `find`, `grep`, …) are busybox applets built in beside it, so neither needs anything installed. A patch moves each script's regular expression into a variable, which busybox's shell needs and bash reads the same.
- **Built-in data:** `perf report`'s tips and `perf trace`'s syscall groups (`-e file`, `-e string`) are embedded. The system-wide configuration is read from `/etc/perfconfig`.
- **Not included:** Python scripting (`perf script -s *.py`, `perf script -g python`) — not yet embedded; the `dlfilter` examples (shared libraries loaded at run time); Java JIT support (`libperf-jvmti.so`, a shared library); Perl scripting, libunwind, libbfd, libLLVM and the GTK report (off in nixpkgs); CTF export with `perf data convert --to-ctf` (off in nixpkgs: perf needs babeltrace2).
- **Tests:** perf's test suite is not run: `perf test` needs `perf_event_open` and tracefs, which the build sandbox does not provide.
