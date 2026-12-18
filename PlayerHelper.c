// macOS keeps the adapter in a subprocess. Never put the key in argv.
#include "GuoguoMediaC.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    char key[33] = {0};
    if (argc != 4 || fread(key, 1, 32, stdin) != 32) return GG_MEDIA_FAILED;
    char *end;
    errno = 0;
    long long bytes = strtoll(argv[3], &end, 10);
    if (errno || *end || bytes <= 0) return GG_MEDIA_FAILED;
    return guoguo_prepare_mp4(argv[1], argv[2], key, bytes, NULL, NULL);
}
