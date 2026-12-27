// Test-only attacker for the successor handover (runs inside the test bundle,
// so the previous broker's bundle check passes and only peer checks remain).
//   attack direct <previous>                 : ask for the key itself
//   attack exec <previous> <successor> <out> : create the socket, then exec the
//       genuine successor (blocked on stdin) while a forked sibling keeps the
//       socket end and asks for the key once the exec has happened.
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
static pid_t spawn_previous(const char *previous, int fd) {
    posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a);
    posix_spawn_file_actions_adddup2(&a, fd, 0);
    char *argv[] = {(char *)previous, "serve-successor", NULL};
    pid_t pid; return posix_spawn(&pid, previous, &a, NULL, argv, environ) == 0 ? pid : -1;
}
static int ask(int fd) {
    unsigned char hello = 0x5a, buffer[64]; int total = 0; ssize_t n;
    if (write(fd, &hello, 1) != 1) return -1;
    while ((n = read(fd, buffer, sizeof buffer)) > 0) total += (int)n;
    return total;
}
int main(int argc, char **argv) {
    int s[2];
    if (argc < 3 || socketpair(AF_UNIX, SOCK_STREAM, 0, s) != 0) return 2;
    pid_t previous = spawn_previous(argv[2], s[1]);
    if (previous < 0) return 2;
    close(s[1]);
    if (argv[1][0] == 'd') {
        int got = ask(s[0]); int status; waitpid(previous, &status, 0);
        printf("%d %d\n", got, WEXITSTATUS(status)); return 0;
    }
    if (argc != 5) return 2;
    int p[2]; if (pipe(p) != 0) return 2;
    if (fork() == 0) {                              // sibling: holds the socket and the stdin writer
        sleep(2);                                   // after the parent has become the successor
        int got = ask(s[0]);
        FILE *out = fopen(argv[4], "w"); fprintf(out, "%d\n", got); fclose(out);
        sleep(30); _exit(0);
    }
    dup2(p[0], 0); close(p[1]);
    char scope[] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    char *args[] = {argv[3], "put", scope, NULL};
    execv(argv[3], args);                           // genuine successor code now owns this PID
    return 2;
}
