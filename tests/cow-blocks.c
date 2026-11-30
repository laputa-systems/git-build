#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <sys/fcntl.h>
#elif defined(__linux__)
#include <linux/fiemap.h>
#include <linux/fs.h>
#include <sys/ioctl.h>
#endif

int main(int argc, char **argv)
{
	unsigned long long offset;
	char *end;
	int fd;

	if (argc != 3 || argv[2][0] == '-' || !*argv[2])
		return 2;
	errno = 0;
	offset = strtoull(argv[2], &end, 10);
	if (errno || *end) {
		fputs("invalid offset\n", stderr);
		return 2;
	}
	fd = open(argv[1], O_RDONLY | O_NOFOLLOW);
	if (fd < 0) {
		perror(argv[1]);
		return 1;
	}
#if defined(__APPLE__)
	{
		struct log2phys query = {
			.l2p_contigbytes = 1,
			.l2p_devoffset = (off_t)offset,
		};

		if (fcntl(fd, F_LOG2PHYS_EXT, &query)) {
			perror("F_LOG2PHYS_EXT");
			return 1;
		}
		printf("%llu 0\n", (unsigned long long)query.l2p_devoffset);
	}
#elif defined(__linux__)
	{
		struct fiemap *map = calloc(1, sizeof(*map) + sizeof(map->fm_extents[0]));

		if (!map) {
			perror("calloc");
			return 1;
		}
		map->fm_start = offset;
		map->fm_length = 1;
		map->fm_extent_count = 1;
		if (ioctl(fd, FS_IOC_FIEMAP, map)) {
			perror("FS_IOC_FIEMAP");
			free(map);
			return 1;
		}
		if (!map->fm_mapped_extents) {
			fputs("FS_IOC_FIEMAP returned no extents\n", stderr);
			free(map);
			return 1;
		}
		printf("%llu %u\n", (unsigned long long)map->fm_extents[0].fe_physical,
		       map->fm_extents[0].fe_flags);
		free(map);
	}
#else
	return 2;
#endif
	if (close(fd)) {
		perror("close");
		return 1;
	}
	return 0;
}
