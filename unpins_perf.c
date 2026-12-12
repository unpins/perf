/*
 * unpins: perf's shell scripts (perf archive, perf iostat) run in the
 * busybox ash linked into this binary, and the commands they call are
 * busybox applets linked in beside it, or perf itself. The scripts live in
 * the ZIP at the end of the binary, served by unpin-vfs, and the kernel can
 * exec neither them nor an applet: each such exec re-runs this binary under
 * the command's name (sh for the shell).
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define UNPINS_SELF "/proc/self/exe"

int unpins_bb_main(int argc, char **argv);
/* busybox's FAST_FUNC (include/platform.h): on i386 the argument is in a
 * register, and the callee pops */
#if defined(__i386__)
__attribute__((regparm(3), stdcall))
#endif
int unpins_bb_find_applet(const char *name);
FILE *unpin_vfs_fopen(const char *path, const char *mode);

static const char *base_name(const char *path)
{
	const char *s = strrchr(path, '/');

	return s ? s + 1 : path;
}

/* ash: a bare command name, besides the applets, that this binary runs. */
int unpins_ash_internal(const char *name)
{
	return !strcmp(name, "perf");
}

/* ash, in the forked child, about to exec `cmd`. */
void unpins_ash_exec(const char *cmd, char **args, char **env)
{
	if (unpins_ash_internal(cmd))
		execve(UNPINS_SELF, args, env);
}

/*
 * First thing in main: this process may be the shell for a script, or an
 * applet re-run by the shell or by busybox itself (tar runs its bzip2 this
 * way).
 */
int unpins_perf_dispatch(int argc, const char **argv, int *rc)
{
	const char *name;

	if (!argv[0])
		return 0;
	name = base_name(argv[0]);
	if (!strcmp(name, "perf") || !strncmp(name, "perf-", 5) ||
	    unpins_bb_find_applet(name) < 0)
		return 0;
	*rc = unpins_bb_main(argc, (char **)argv);
	return 1;
}

/*
 * perf about to exec the dashed command argv[0] (`perf-archive`): when the
 * ZIP holds it under exec_path, run it with the linked-in ash instead.
 * Returns only when it does not (or the exec failed).
 */
void unpins_perf_run_script(const char *exec_path, const char **argv)
{
	char *path, *script = NULL;
	size_t len = 0;
	FILE *f, *mem;
	const char **nargv;
	int argc, i, c;

	/* a perf-<cmd> on disk is perf's own exec to run */
	if (strncmp(exec_path, UNPINS_VFS_ROOT, strlen(UNPINS_VFS_ROOT)))
		return;
	if (asprintf(&path, "%s/%s", exec_path, argv[0]) < 0)
		return;
	f = unpin_vfs_fopen(path, "r");
	free(path);
	if (!f)
		return;
	mem = open_memstream(&script, &len);
	if (!mem) {
		fclose(f);
		return;
	}
	while ((c = getc(f)) != EOF)
		putc(c, mem);
	fclose(f);
	fclose(mem);

	for (argc = 0; argv[argc]; argc++)
		;
	nargv = calloc(argc + 4, sizeof(*nargv));
	if (!nargv)
		return;
	nargv[0] = "sh";
	nargv[1] = "-c";
	nargv[2] = script;
	for (i = 0; i < argc; i++)	/* argv[0] becomes the script's $0 */
		nargv[3 + i] = argv[i];
	execv(UNPINS_SELF, (char **)nargv);
	free(nargv);
	free(script);
}
