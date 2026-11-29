#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#ifdef __APPLE__
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>

static void write_new(const char *path, const char *contents, int flags)
{
	int fd = open(path, O_WRONLY | flags, 0600);
	size_t size = strlen(contents);

	if (fd < 0 || write(fd, contents, size) != (ssize_t)size || close(fd)) {
		perror(path);
		_exit(100);
	}
}

static int clone_with_fault(const char *source, const char *destination, uint32_t flags)
{
	const char *match = getenv("COW_TEST_PATH");
	const char *action = getenv("COW_TEST_ACTION");

	if (!match || strcmp(source, match))
		return clonefile(source, destination, flags);

	write_new(getenv("COW_TEST_MARKER"), action, O_CREAT | O_EXCL);
	if (!strcmp(action, "fail")) {
		errno = EIO;
		return -1;
	}
	if (!strcmp(action, "mutate")) {
		write_new(source, "mutated donor\n", O_TRUNC);
	} else if (!strcmp(action, "restore")) {
		int result, saved_errno;

		write_new(source, "mutated donor!!\n", O_TRUNC);
		result = clonefile(source, destination, flags);
		saved_errno = errno;
		write_new(source, "committed donor\n", O_TRUNC);
		errno = saved_errno;
		return result;
	} else if (!strcmp(action, "symlink")) {
		if (unlink(source) || symlink("../unrelated", source)) {
			perror(source);
			_exit(100);
		}
	} else if (!strcmp(action, "add")) {
		char addition[PATH_MAX];

		if (snprintf(addition, sizeof(addition), "%s/foreign", source) >=
		    (int)sizeof(addition))
			_exit(100);
		write_new(addition, "donor only\n", O_CREAT | O_EXCL);
	} else {
		_exit(100);
	}
	return clonefile(source, destination, flags);
}

__attribute__((used, section("__DATA,__interpose")))
static const struct {
	int (*replacement)(const char *, const char *, uint32_t);
	int (*original)(const char *, const char *, uint32_t);
} interpose = { clone_with_fault, clonefile };

#elif defined(__linux__)
#include <linux/filter.h>
#include <linux/fs.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <sys/prctl.h>
#include <sys/syscall.h>

int main(int argc, char **argv)
{
	struct sock_filter filter[] = {
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_ioctl, 0, 3),
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[1])),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, FICLONE, 0, 1),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EIO),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
	};
	struct sock_fprog program = { sizeof(filter) / sizeof(filter[0]), filter };

	if (argc < 2)
		return 2;
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) ||
	    prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &program, 0, 0)) {
		perror("install FICLONE fault");
		return 1;
	}
	execv(argv[1], argv + 1);
	perror(argv[1]);
	return 1;
}
#endif
