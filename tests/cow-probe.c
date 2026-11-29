#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <sys/clonefile.h>
#include <sys/mount.h>
#include <string.h>
#elif defined(__linux__)
#include <linux/fs.h>
#include <linux/magic.h>
#include <sys/ioctl.h>
#include <sys/vfs.h>
#endif

int main(int argc, char **argv)
{
	struct statfs fs;

	if (argc != 3)
		return 2;
	if (statfs(argv[1], &fs)) {
		perror("statfs");
		return 1;
	}
#if defined(__APPLE__)
	if (strcmp(fs.f_fstypename, "apfs")) {
		fputs("CoW test requires APFS\n", stderr);
		return 1;
	}
	if (!clonefile(argv[1], argv[2], CLONE_NOFOLLOW))
		return 0;
	perror("clonefile");
#elif defined(__linux__)
	if (fs.f_type != XFS_SUPER_MAGIC) {
		fputs("CoW test requires XFS\n", stderr);
		return 1;
	}
	int source = open(argv[1], O_RDONLY);
	int target = open(argv[2], O_WRONLY | O_CREAT | O_EXCL, 0600);

	if (source >= 0 && target >= 0 && !ioctl(target, FICLONE, source))
		return 0;
	perror("FICLONE");
#endif
	return 1;
}
