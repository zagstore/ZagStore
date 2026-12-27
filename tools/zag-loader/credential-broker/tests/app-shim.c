// Test-only stand-in for the Zag Loader app's main executable: starts the
// broker with a socket on fd 0 (as the Swift CredentialRelay does) and relays
// JSON request lines from stdin, printing one response line per request.
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
int main(int argc, char **argv) {
    int s[2];
    if (argc != 2 || socketpair(AF_UNIX, SOCK_STREAM, 0, s) != 0) return 2;
    posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a);
    posix_spawn_file_actions_adddup2(&a, s[1], 0);
    posix_spawn_file_actions_addclose(&a, s[0]);
    char *args[] = {argv[1], "serve", NULL};
    pid_t pid;
    if (posix_spawn(&pid, argv[1], &a, NULL, args, environ) != 0) return 2;
    close(s[1]);
    FILE *sock = fdopen(s[0], "r+");
    char *line = NULL, *reply = NULL; size_t cap = 0, rcap = 0; ssize_t n;
    while ((n = getline(&line, &cap, stdin)) > 0) {
        fwrite(line, 1, n, sock); fflush(sock);
        ssize_t m = getline(&reply, &rcap, sock);
        if (m <= 0) { puts("{\"status\":-1}"); break; }
        fwrite(reply, 1, m, stdout); fflush(stdout);
    }
    shutdown(s[0], SHUT_RDWR); fclose(sock);
    int status; waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
