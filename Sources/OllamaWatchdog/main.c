#include <stdio.h>
#include <string.h>

static const char *kWatchdogVersion = "0.1.0";

int main(int argc, const char *argv[]) {
    if (argc >= 2 && strcmp(argv[1], "--version") == 0) {
        printf("ollama-watchdog %s\n", kWatchdogVersion);
        return 0;
    }

    fprintf(stderr, "Usage: ollama-watchdog --version | --parent-pid <pid> --pgid <pgid>\n");
    return 0;
}
