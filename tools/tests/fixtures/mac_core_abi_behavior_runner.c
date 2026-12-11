#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

extern char** environ;

static int loader_environment_is_clean(void) {
    for (char** item = environ; *item != NULL; ++item) {
        if (strncmp(*item, "DYLD_", 5) == 0 || strncmp(*item, "LD_", 3) == 0 ||
            strncmp(*item, "LIBPATH=", 8) == 0 || strncmp(*item, "SHLIB_PATH=", 11) == 0) {
            return 0;
        }
    }
    return 1;
}

static int copy_fixture_report(const char* output_path) {
    const char* fixture_path = getenv("SC_MAC_CORE_ABI_FIXTURE_JSON");
    if (fixture_path == NULL || fixture_path[0] == '\0') {
        return 74;
    }
    FILE* source = fopen(fixture_path, "rb");
    FILE* output = fopen(output_path, "wb");
    if (source == NULL || output == NULL) {
        if (source != NULL) {
            fclose(source);
        }
        if (output != NULL) {
            fclose(output);
        }
        return 74;
    }
    unsigned char buffer[4096];
    size_t count;
    int result = 0;
    while ((count = fread(buffer, 1, sizeof(buffer), source)) != 0) {
        if (fwrite(buffer, 1, count, output) != count) {
            result = 74;
            break;
        }
    }
    if (ferror(source)) {
        result = 74;
    }
    if (fclose(source) != 0) {
        result = 74;
    }
    if (fflush(output) != 0) {
        result = 74;
    }
    if (fclose(output) != 0) {
        result = 74;
    }
    if (chmod(output_path, S_IRUSR | S_IWUSR) != 0) {
        result = 74;
    }
    return result;
}

int main(int argc, char** argv) {
    static const char flag[] = "--superconnect-core-abi-observe-v1";
    if (!loader_environment_is_clean()) {
        return 90;
    }
    int flag_present = 0;
    for (int index = 1; index < argc; ++index) {
        flag_present |= strncmp(argv[index], flag, sizeof(flag) - 1) == 0;
    }
    if (!flag_present) {
        return 0;
    }
    if (argc != 3 || strcmp(argv[1], flag) != 0 || argv[2][0] == '\0' ||
        strncmp(argv[2], flag, sizeof(flag) - 1) == 0) {
        return 64;
    }
    return copy_fixture_report(argv[2]);
}
