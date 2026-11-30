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
#include <limits.h>
#include <linux/filter.h>
#include <linux/fs.h>
#include <linux/seccomp.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/ptrace.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <sys/wait.h>

struct cow_syscall_info {
	uint8_t op;
	uint32_t arch;
	uint64_t instruction_pointer;
	uint64_t stack_pointer;
	union {
		struct {
			uint64_t nr;
			uint64_t args[6];
		} entry;
		struct {
			int64_t rval;
			uint8_t is_error;
		} exit;
		struct {
			uint64_t nr;
			uint64_t args[6];
			uint32_t ret_data;
		} seccomp;
	};
};

static void die(const char *what)
{
	perror(what);
	_exit(100);
}

static void write_file(const char *path, const void *data, size_t size, int flags)
{
	const char *next = data;
	int fd = open(path, O_WRONLY | flags | O_NOFOLLOW, 0600);

	if (fd < 0)
		die(path);
	while (size) {
		ssize_t written = write(fd, next, size);

		if (written <= 0)
			die(path);
		next += written;
		size -= written;
	}
	if (fsync(fd) || close(fd))
		die(path);
}

static void write_string(const char *path, const char *text, int flags)
{
	write_file(path, text, strlen(text), flags);
}

static size_t read_file(const char *path, unsigned char *data, size_t size)
{
	struct stat st;
	size_t total = 0;
	int fd = open(path, O_RDONLY | O_NOFOLLOW);

	if (fd < 0)
		die(path);
	if (fstat(fd, &st) || st.st_size < 0 || (size_t)st.st_size > size) {
		errno = EFBIG;
		die(path);
	}
	size = (size_t)st.st_size;
	while (total < size) {
		ssize_t got = read(fd, data + total, size - total);

		if (got < 0)
			die(path);
		if (!got)
			break;
		total += got;
	}
	if (total != size || close(fd))
		die(path);
	return size;
}

static void install_filter(unsigned int result)
{
	struct sock_filter filter[] = {
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_ioctl, 0, 3),
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[1])),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, FICLONE, 0, 1),
		BPF_STMT(BPF_RET | BPF_K, result),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
	};
	struct sock_fprog program = { sizeof(filter) / sizeof(filter[0]), filter };

	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) ||
	    prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &program, 0, 0))
		die("install FICLONE fault");
}

static char donor_path[PATH_MAX];
static unsigned char donor_contents[4096];
static size_t donor_size;

struct pending {
	pid_t tid;
};

static struct pending pending[64];
static size_t pending_count;

static int pending_index(pid_t tid)
{
	for (size_t i = 0; i < pending_count; i++)
		if (pending[i].tid == tid)
			return (int)i;
	return -1;
}

static void pending_add(pid_t tid)
{
	if (pending_count == sizeof(pending) / sizeof(pending[0])) {
		fputs("too many pending FICLONE calls\n", stderr);
		_exit(100);
	}
	pending[pending_count++].tid = tid;
}

static void pending_remove(size_t index)
{
	pending[index] = pending[--pending_count];
}

static int source_matches(pid_t tid, unsigned long fd)
{
	char link[64], target[PATH_MAX];
	ssize_t length;

	if (snprintf(link, sizeof(link), "/proc/%d/fd/%lu", (int)tid, fd) >= (int)sizeof(link))
		return 0;
	length = readlink(link, target, sizeof(target) - 1);
	if (length < 0)
		return 0;
	target[length] = '\0';
	return !strcmp(target, donor_path);
}

static void set_options(pid_t tid)
{
	long options = PTRACE_O_TRACESECCOMP | PTRACE_O_TRACEFORK |
		       PTRACE_O_TRACEVFORK | PTRACE_O_TRACECLONE |
		       PTRACE_O_TRACEEXEC | PTRACE_O_TRACESYSGOOD |
		       PTRACE_O_EXITKILL;

	if (ptrace(PTRACE_SETOPTIONS, tid, 0, (void *)options))
		die("PTRACE_SETOPTIONS");
}

static int syscall_info(pid_t tid, struct cow_syscall_info *info)
{
	memset(info, 0, sizeof(*info));
	return ptrace(PTRACE_GET_SYSCALL_INFO, tid, (void *)sizeof(*info), info) < 0 ? -1 : 0;
}

static void mutate_donor(const char *marker)
{
	donor_size = read_file(donor_path, donor_contents, sizeof(donor_contents));
	write_string(donor_path, "mutated donor!!\n", O_TRUNC);
	write_string(marker, "restore", O_CREAT | O_EXCL);
}

static int supervise(char **argv)
{
	const char *marker = getenv("COW_TEST_MARKER");
	const char *path = getenv("COW_TEST_PATH");
	pid_t child;
	int status, exit_code = 100;

	if (!marker || !path || !realpath(path, donor_path)) {
		errno = EINVAL;
		die("restore donor path");
	}

	child = fork();
	if (child < 0)
		die("fork");
	if (!child) {
		if (ptrace(PTRACE_TRACEME, 0, 0, 0))
			die("PTRACE_TRACEME");
		install_filter(SECCOMP_RET_TRACE);
		execv(argv[0], argv);
		die(argv[0]);
	}
	if (waitpid(child, &status, 0) != child || !WIFSTOPPED(status))
		die("wait for tracee");
	set_options(child);
	if (ptrace(PTRACE_CONT, child, 0, 0))
		die("PTRACE_CONT");

	for (;;) {
		pid_t tid = waitpid(-1, &status, __WALL);
		unsigned int event;
		int signal;

		if (tid < 0) {
			if (errno == ECHILD)
				break;
			die("waitpid");
		}
		if (WIFEXITED(status)) {
			if (tid == child)
				exit_code = WEXITSTATUS(status);
			continue;
		}
		if (WIFSIGNALED(status)) {
			if (tid == child)
				exit_code = 128 + WTERMSIG(status);
			continue;
		}
		if (!WIFSTOPPED(status))
			continue;
		event = (unsigned int)status >> 16;
		signal = WSTOPSIG(status);

		if (event == PTRACE_EVENT_SECCOMP) {
			struct cow_syscall_info info;

			if (!syscall_info(tid, &info) &&
			    info.op == PTRACE_SYSCALL_INFO_SECCOMP &&
			    pending_index(tid) < 0 &&
			    source_matches(tid, info.seccomp.args[2])) {
				mutate_donor(marker);
				pending_add(tid);
				if (ptrace(PTRACE_SYSCALL, tid, 0, 0))
					die("PTRACE_SYSCALL");
				continue;
			}
			if (ptrace(PTRACE_CONT, tid, 0, 0))
				die("PTRACE_CONT");
			continue;
		}
		if (event) {
			set_options(tid);
			if (ptrace(PTRACE_CONT, tid, 0, 0))
				die("PTRACE_CONT");
			continue;
		}
		if (signal == (SIGTRAP | 0x80)) {
			struct cow_syscall_info info;
			int index = pending_index(tid);

			if (index >= 0 && !syscall_info(tid, &info) &&
			    info.op == PTRACE_SYSCALL_INFO_EXIT) {
				write_file(donor_path, donor_contents, donor_size, O_TRUNC);
				pending_remove((size_t)index);
				if (ptrace(PTRACE_CONT, tid, 0, 0))
					die("PTRACE_CONT");
				continue;
			}
			if (ptrace(PTRACE_CONT, tid, 0, 0))
				die("PTRACE_CONT");
			continue;
		}
		if (signal == SIGSTOP) {
			set_options(tid);
			signal = 0;
		}
		if (ptrace(PTRACE_CONT, tid, 0, signal))
			die("PTRACE_CONT");
	}
	return exit_code;
}

int main(int argc, char **argv)
{
	const char *action;

	if (argc < 2)
		return 2;
	action = getenv("COW_TEST_ACTION");
	if (action && !strcmp(action, "restore"))
		return supervise(argv + 1);
	install_filter(SECCOMP_RET_ERRNO | EIO);
	execv(argv[1], argv + 1);
	perror(argv[1]);
	return 1;
}
#endif
