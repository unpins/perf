# Changelog

## [Unreleased]

Initial release — `perf` 7.3.5 as a single self-contained binary, built
natively for Linux.

### Added

- Builds for Linux (x86_64, aarch64, armv7l, i686, ppc64le, riscv64).
- Call stacks through libdw (`--call-graph dwarf`), source lines, the
  terminal report browser, disassembly with capstone, BPF, libpfm4 events,
  SDT markers, NUMA, zstd-compressed traces.
- `perf archive` and `perf iostat` run upstream's scripts with busybox's
  built-in shell and applets.
- Man pages embedded in the binary — read them with `unpin man perf <page>`.

### Fixed

- Source lines of position-independent executables came from an external
  `addr2line` instead of the built-in libdw.
- DWARF call stacks of lld-linked programs stopped after one frame.
