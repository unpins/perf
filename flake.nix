{
  description = "perf (linux-perf) as a single self-contained binary";

  nixConfig = {
    extra-substituters = [ "https://unpins.cachix.org" ];
    extra-trusted-public-keys = [ "unpins.cachix.org-1:DDaShjbZ8VvcqxeTcAU3kV9vxZQBlyb7V/uLBHfTynI=" ];
  };

  inputs.unpins-lib.url = "github:unpins/nix-lib";

  outputs = { self, unpins-lib }:
    let
      ulib = unpins-lib.lib;
      # perf's install prefix, served by unpin-vfs from the binary's ZIP.
      vfsRoot = "/__unpins_perf__";
      # What perf reads under its prefix at run time: perf report's tips,
      # perf trace's syscall groups (-e file, -e string) and the scripts behind
      # perf archive and perf iostat, which install-tools copies verbatim. Text,
      # so one build-host copy serves every target.
      dataTree = pkgs: pkgs.buildPackages.runCommand "perf-data" { } ''
        mkdir src
        tar -xf ${pkgs.perf.src} -C src --strip-components=3 --wildcards \
          '*/tools/perf/Documentation/tips.txt' '*/tools/perf/trace/strace/groups/*' \
          '*/tools/perf/perf-archive.sh' '*/tools/perf/perf-iostat.sh'
        patch -d src -p3 < ${./scripts-ash-regex.patch}
        install -Dm644 src/Documentation/tips.txt -t "$out/share/doc/perf-tip"
        mkdir -p "$out/share/perf-core/strace"
        cp -r src/trace/strace/groups "$out/share/perf-core/strace/"
        install -Dm644 src/perf-archive.sh "$out/libexec/perf-core/perf-archive"
        install -Dm644 src/perf-iostat.sh "$out/libexec/perf-core/perf-iostat"
        test -s "$out/share/perf-core/strace/groups/file"
      '';
    in
    ulib.mkStandaloneFlake {
      inherit self;
      name = "perf";
      smoke = [ "--version" ];
      smokePattern = "^perf version [0-9]+\\.[0-9]+";

      engine = "unpin-llvm";
      # No `multicall`, as in busybox: perf links through kbuild's `ld -r`
      # partial links, which come out native, so the bitcode fold would hold
      # no main. The shipped binary is the build's own perf, which re-runs
      # itself through /proc/self/exe as busybox applets (its shell included).
      runtimeEmbed.native = pkgs: base: {
        runtimeStage = ''
          cp -a ${dataTree pkgs}/. "$__unpin_stage/"
          chmod -R u+w "$__unpin_stage"
        '';
      };
      linuxOnly = true; # perf_event_open
      # Dead store paths: libpsl serves its built-in suffix list, and a static
      # libtraceevent loads no plugins from its plugin dir.
      removeReferences = [ "publicsuffix-list" "libtraceevent" ];

      # Off in nixpkgs too: perl scripting, libunwind and libbfd (all opt-in
      # upstream), libLLVM, GTK, and the CTF export (perf wants babeltrace2,
      # nixpkgs has 1.x). Python scripting is still to come.
      build = pkgs:
        let
          p = pkgs.pkgsStatic;
          # perf is GPL-2.0-only, which cannot take OpenSSL 3 (Apache-2.0), so
          # libdebuginfod's curl is on GnuTLS, as git's is (same recipe, see
          # there): the catalog's CA policy via `--enable-ca-native`, no
          # compiled CA path. No HTTP/3 and no libssh2 (both pull OpenSSL;
          # debuginfod speaks http(s)).
          curl = (p.curl.override {
            opensslSupport = false;
            http3Support = false;
            scpSupport = false;
          }).overrideAttrs (o: {
            configureFlags = builtins.filter (f:
              !(builtins.elem f [ "--without-ssl" "--without-gnutls" ])
              && !(p.lib.hasPrefix "--with-ca-" f)
              && !(p.lib.hasPrefix "--without-ca-" f))
              (o.configureFlags or [ ]) ++ [
                # bare: a path skips pkg-config, and with it the static
                # Libs.private (nettle, gmp, tasn1, ...) the link test needs
                "--with-gnutls"
                "--without-ca-bundle"
                "--without-ca-path"
                "--without-ca-fallback"
                "--enable-ca-native"
                # the link test finds gnulib's memset_explicit inside the static
                # libgnutls.a; musl declares none, so the compile then fails
                "ac_cv_func_memset_explicit=no"
              ];
            buildInputs = (o.buildInputs or [ ]) ++ [ p.gnutls ];
            propagatedBuildInputs = (o.propagatedBuildInputs or [ ]) ++ [ p.gnutls ];
            postConfigure = (o.postConfigure or "") + ''
              h=lib/curl_config.h
              grep -q '^#define CURL_CA_NATIVE 1' $h \
                || { echo "perf: libcurl lacks the native CA store" >&2; exit 1; }
              for m in CURL_CA_PATH CURL_CA_BUNDLE CURL_CA_FALLBACK USE_APPLE_SECTRUST USE_OPENSSL; do
                if grep -q "^#define $m\b" $h; then
                  echo "perf: libcurl defines $m" >&2; exit 1
                fi
              done
            '';
          });
          # The plugins are -shared DSOs, which the engine does not produce on
          # i686, and a static libtraceevent loads none of them.
          libtraceevent = p.libtraceevent.overrideAttrs (o: {
            postPatch = (o.postPatch or "") + ''
              sed -i "/^subdir('plugins')$/d" meson.build
            '';
          });
          # nixpkgs marks elfutils static-bad: its build always links the .so
          # files and the eu-* tools. perf needs libelf.a, libdw.a and the
          # debuginfod client, libdebuginfod.a; the debuginfod server is a
          # program of its own (sqlite, libmicrohttpd, libarchive).
          elfutils = (p.elfutils.override { enableDebuginfod = false; }).overrideAttrs (o: {
            nativeBuildInputs = o.nativeBuildInputs ++ [ pkgs.buildPackages.pkg-config ];
            buildInputs = o.buildInputs ++ [ curl p.json_c ];
            # The __thread probe links a -shared DSO, which the engine does not
            # produce on i686; libelf.a is static, where __thread works.
            configureFlags = o.configureFlags ++ [
              "--disable-demangler" "ac_cv_tls=yes" "--enable-libdebuginfod"
            ];
            outputs = [ "out" "dev" ];
            # libelf.a folds in libeu's objects; libeu's crc32 would collide
            # with zlib's. libdw.a takes libdwfl, libdwelf and
            # libdwfl_stacktrace through their manifests, so those are built
            # first (a missing manifest drops them silently). Upstream folds
            # ebl, the backends and libcpu into libdw.so only.
            buildPhase = ''
              runHook preBuild
              make() { command make -j$NIX_BUILD_CORES "$@"; }
              make -C lib
              sed -i 's/\bcrc32\.o\b//' lib/libeu.manifest
              make -C libelf libelf.a
              for d in libebl backends libcpu libdwelf libdwfl libdwfl_stacktrace; do make -C $d; done
              make -C libdw libdw.a
              make -C debuginfod libdebuginfod.a
              mkdir merge && cd merge
              for a in ../libebl/libebl.a ../backends/libebl_backends.a ../libcpu/libcpu.a; do
                $AR x $a; $AR q ../libdw/libdw.a *.o; rm -f *.o
              done
              cd .. && $AR s libdw/libdw.a
              runHook postBuild
            '';
            installPhase = ''
              runHook preInstall
              make -C libelf install-libLIBRARIES install-includeHEADERS install-pkgincludeHEADERS
              make -C libdw install-libLIBRARIES install-includeHEADERS install-pkgincludeHEADERS
              make -C libdwfl install-pkgincludeHEADERS
              make -C libdwelf install-pkgincludeHEADERS
              make -C debuginfod install-pkgincludeHEADERS
              install -Dm644 debuginfod/libdebuginfod.a -t $out/lib
              make install-pkgincludeHEADERS # elfutils/version.h
              install -Dm644 config/libelf.pc config/libdw.pc -t $out/lib/pkgconfig
              runHook postInstall
            '';
            doCheck = false;
            meta = o.meta // { badPlatforms = [ ]; };
          });

          # perf archive and perf iostat are bash scripts. Both run in busybox's
          # ash linked into perf (bash is GPL-3.0+), and the programs
          # perf-archive.sh calls are busybox applets beside it
          # (unpins_perf.c). busybox comes as one relocatable object whose
          # only globals are its entry points: perf and busybox both define
          # xmalloc and the like.
          relocatable = { name, entries, objs, libs }: ''
            $LD -r -o ${name}.o -u main --start-group ${objs} --end-group
            $OBJCOPY ${p.lib.concatMapStrings (e: "--redefine-sym ${e.from}=${e.to} ") entries}${name}.o
            $OBJCOPY ${p.lib.concatMapStrings (e: "--keep-global-symbol=${e.to} ") entries}${name}.o
            echo ${libs} > ${name}.libs
          '';
          objOnly = name: {
            installPhase = ''
              install -Dm644 ${name}.o ${name}.libs -t $out/lib
            '';
            outputs = [ "out" ];
            postInstall = "";
            separateDebugInfo = false;
            doCheck = false;
            doInstallCheck = false;
            dontFixup = true;
          };
          bbApplets = [
            # GNU tar reads a .tar.bz2 without -j and stores names past 100 bytes
            "TAR" "FEATURE_TAR_CREATE" "FEATURE_TAR_FROM" "FEATURE_SEAMLESS_BZ2" "BZIP2"
            "FEATURE_TAR_AUTODETECT" "FEATURE_TAR_GNU_EXTENSIONS"
            "FIND" "FEATURE_FIND_REGEX" "GREP" "COMM" "CUT" "TR" "WC" "MKTEMP"
            # sorted: perf archive --unpack hands its listing to comm
            "LS" "FEATURE_LS_SORTFILES"
            "READLINK" "FEATURE_READLINK_FOLLOW" "HOSTNAME" "DATE" "RM"
            # an applet's exec of another applet re-runs the binary under that
            # name (tar's bzip2, with busybox-tar-compress-applet.patch)
            "FEATURE_PREFER_APPLETS"
            # the scripts' shell: [[ =~ ]], <(…), ${v:0:2}, ${v::-1} (an empty
            # offset is arithmetic), echo -e; an applet name runs the applet,
            # never a program on PATH
            "SH_IS_ASH" "ASH" "ASH_BASH_COMPAT" "ASH_TEST" "ASH_ECHO" "FEATURE_FANCY_ECHO"
            "FEATURE_SH_MATH"
            "FEATURE_SH_STANDALONE"
          ];
          busybox = (p.busybox.override {
            enableMinimal = true;
            extraConfig = p.lib.concatMapStrings (c: "CONFIG_${c} y\n") bbApplets;
          }).overrideAttrs (o: objOnly "busybox" // {
            pname = "busybox-for-perf";
            patches = o.patches ++ [
              # the catalog busybox's fixdep patch
              ./busybox-fixdep-engine-vroot.patch
              ./busybox-ash-exec-internal.patch
              ./busybox-tar-compress-applet.patch
            ];
            postConfigure = (o.postConfigure or "") + ''
              for c in ${toString bbApplets}; do
                grep -qx "CONFIG_$c=y" .config || { echo "busybox: CONFIG_$c did not stick" >&2; exit 1; }
              done
            '';
            # trylink leaves its last link line in busybox_unstripped.out.
            postBuild = ''
              line=$(sed -n 's/.*-o busybox_unstripped //p' busybox_unstripped.out | tr ' ' '\n')
              objs=$(echo "$line" | grep -E '\.(o|a)$')
              libs=$(echo "$line" | grep -E '^-l' | awk '!seen[$0]++' || true)
            '' + relocatable {
              name = "busybox";
              entries = [
                { from = "main"; to = "unpins_bb_main"; }
                { from = "find_applet_by_name"; to = "unpins_bb_find_applet"; }
              ];
              objs = "$objs";
              libs = "$libs";
            };
          });
        in
        (p.perf.override {
          inherit elfutils;
          withPython = false;
        }).overrideAttrs (o: {
          patches = (o.patches or [ ]) ++ [
            ./libdw-addr2line-pie.patch
            ./libdw-unwind-lld-layout.patch
            ./vfs-runtime-data.patch
            ./embedded-scripts.patch
          ];
          # pkgsStatic moves buildInputs here; babeltrace (1.x) serves nothing
          # perf still links, and systemtap only lends sys/sdt.h (below).
          propagatedBuildInputs = [ ];
          buildInputs = [
            elfutils p.slang p.ncurses libtraceevent p.libpfm p.capstone p.numactl
            p.libcap p.zlib p.zstd p.xz p.bzip2
            # libdebuginfod's
            curl p.json_c
          ];
          # audit and libiberty feed nothing in this build (libiberty only the
          # opt-in libbfd demangler).
          nativeBuildInputs = p.lib.filter (d: !(p.lib.elem (d.pname or "") [ "audit" "libiberty" ]))
            o.nativeBuildInputs;
          # Built for the VFS mount and installed under DESTDIR; the system-wide
          # perfconfig is /etc/perfconfig, as in a distro's /usr build.
          makeFlags = p.lib.remove "prefix=$(out)" o.makeFlags ++ [
            "prefix=${vfsRoot}" "ETC_PERFCONFIG=/etc/perfconfig"
            "LDFLAGS=-static" "NO_JVMTI=1"
            # Rust only builds a test workload, and perf 7.3 stops a cross build
            # whose ARCH (i386 among them) its Rust target table lacks
            "NO_RUST=1"
          ];
          installFlags = (o.installFlags or [ ]) ++ [ "DESTDIR=$(out)" ];
          postPatch = o.postPatch + ''
            # Static links name each library's own dependencies after it.
            dlibs="-lelf -lfts $($PKG_CONFIG --static --libs libcurl json-c)"
            sed -i "s|-ldebuginfod\$|-ldebuginfod $dlibs|" ../build/feature/Makefile Makefile.config
            sed -i 's/-lelf\b/-lelf -lz -lzstd -llzma -lbz2/g' ../build/feature/Makefile Makefile.config
            sed -i 's/EXTLIBS += -lslang$/EXTLIBS += -lslang -lncursesw/' Makefile.config
            # The engine's C++ runtime is libc++.
            sed -i 's/-lstdc++/-lc++/' Makefile.config
            # dlfilters are example .so plugins for `perf script --dlfilter`.
            sed -i -e 's/^DLFILTERS := dlfilter.*/DLFILTERS :=/' \
              -e "s|\$(INSTALL) \$(DLFILTERS) .*dlfilters';|true;|" Makefile.perf
          '' + p.lib.optionalString p.stdenv.hostPlatform.isRiscV64 ''
            # riscv has no arch tests, so arch/perf-test-in.o would be an
            # `ld -r` of one empty archive, which lld cannot take a target (nor
            # a float ABI) from; one empty test object carries them
            mkdir arch/riscv/tests
            echo 'perf-test-y += unpins-empty.o' > arch/riscv/tests/Build
            echo 'typedef int unpins_empty;' > arch/riscv/tests/unpins-empty.c
            echo 'perf-test-y += tests/' >> arch/riscv/Build
          '';
          # nixpkgs' list also carries gcc-only warnings; under clang the feature
          # probes' -Werror turns them into a failure of every probe. The
          # timerfd and file-handle probes trip clang-only warnings.
          env = o.env // {
            NIX_CFLAGS_COMPILE = toString [
              "-Wno-error=cpp" "-Wno-error=deprecated-declarations"
              "-Wno-error=uninitialized-const-pointer"
              "-Wno-error=gnu-variable-sized-type-not-at-end"
              "-isystem ${pkgs.buildPackages.systemtap-unwrapped}/include"
            ];
          };
          preBuild = (o.preBuild or "") + ''
            mkdir unpin-vfs
            cp ${ulib.vfsCore}/{vfs,miniz,unpin_zstd}.[ch] unpin-vfs/
            chmod u+w unpin-vfs/*
            MZ="-DMINIZ_USE_ZSTD -DMINIZ_NO_TIME -DMINIZ_NO_ARCHIVE_WRITING_APIS -DMINIZ_NO_ZLIB_APIS -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES"
            ( cd unpin-vfs
              $CC -O2 -c vfs.c -DUNPIN_VFS_DIRS -DUNPIN_VFS_SELF -DUNPIN_VFS_NOWRAP \
                -DUNPIN_VFS_ROOT='"${vfsRoot}/"' $MZ -o vfs.o
              $CC -O2 -c miniz.c      -D_GNU_SOURCE -w $MZ -o miniz.o
              # inflates with the libzstd perf already links
              $CC -O2 -c unpin_zstd.c -D_GNU_SOURCE -w $MZ -o unpin_zstd.o
              $CC -O2 -c ${./unpins_perf.c} -DUNPINS_VFS_ROOT='"${vfsRoot}/"' -o unpins_perf.o
            )
            makeFlagsArray+=("EXTRA_PERFLIBS=${p.lib.concatMapStringsSep " " (o: "$PWD/unpin-vfs/${o}.o")
              [ "vfs" "miniz" "unpin_zstd" "unpins_perf" ]} ${busybox}/lib/busybox.o")
            echo "EXTLIBS += $(tr '\n' ' ' < ${busybox}/lib/busybox.libs)" >> Makefile.config
          '';
          # A binding that does not take fails silently: perf would read the
          # real filesystem and find nothing.
          postBuild = (o.postBuild or "") + ''
            $NM util/strlist.o | grep -q unpin_vfs_fopen
            $NM builtin-trace.o | grep -q unpin_vfs_access
          '';
          # `make install-*` re-checks every object and feature probe against
          # the headers its .cmd/.d file names, and the engine serves libc's
          # from a virtual root (/__unpin_ziglib__) no rule can remake: the
          # probes would all read as off and the libraries fail with "No rule
          # to make target". fixdep cannot drop them, since kbuild falls back
          # to the raw depfile when fixdep is not built yet.
          preInstall = (o.preInstall or "") + ''
            { grep -rlZ --include='*.cmd' --include='*.d' /__unpin_ .. || true; } \
              | xargs -0r sed -i -E 's#(^|[[:space:]])/__unpin_[^[:space:]]*##g'
          '';
          postInstall = ''
            mv "$out${vfsRoot}"/* "$out/"
            rmdir "$out${vfsRoot}"
          '' + o.postInstall;
          # nixpkgs wraps perf to put binutils' objdump on PATH for annotate;
          # here capstone disassembles in-process.
          preFixup = "";
          separateDebugInfo = false;
          # busybox is linked in by path, not through buildInputs.
          passthru = (o.passthru or { }) // { unpinComponents = [ busybox ]; };
        });
    };
}
