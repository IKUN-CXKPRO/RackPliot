// SPDX-License-Identifier: Apache-2.0
//
//  PTYSpawn.c
//  RackPilot
//
//  See PTYSpawn.h. Only async-signal-safe calls happen between fork() and execve().
//

#include "PTYSpawn.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

pid_t rackpilot_spawn_pty(
    const char *path,
    char *const argv[],
    char *const envp[],
    int *master_out,
    int columns,
    int rows
) {
    int master = -1;
    int slave = -1;

    struct winsize size;
    memset(&size, 0, sizeof(size));
    size.ws_col = (unsigned short)(columns > 0 ? columns : 80);
    size.ws_row = (unsigned short)(rows > 0 ? rows : 24);

    if (openpty(&master, &slave, NULL, NULL, &size) != 0) {
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) {
        int saved = errno;
        close(master);
        close(slave);
        errno = saved;
        return -1;
    }

    if (pid == 0) {
        // Child. Nothing here may allocate or call into a runtime that could hold a
        // lock inherited across fork().
        setsid();
        // Adopting the slave as the controlling terminal is what makes /dev/tty work.
        ioctl(slave, TIOCSCTTY, 0);

        dup2(slave, STDIN_FILENO);
        dup2(slave, STDOUT_FILENO);
        dup2(slave, STDERR_FILENO);

        if (slave > STDERR_FILENO) {
            close(slave);
        }
        if (master >= 0) {
            close(master);
        }

        execve(path, argv, envp);
        _exit(127);
    }

    close(slave);
    *master_out = master;
    return pid;
}

int rackpilot_resize_pty(int master_fd, int columns, int rows) {
    struct winsize size;
    memset(&size, 0, sizeof(size));
    size.ws_col = (unsigned short)columns;
    size.ws_row = (unsigned short)rows;

    if (ioctl(master_fd, TIOCSWINSZ, &size) != 0) {
        return -1;
    }
    // Let the foreground process group react to the new size.
    return kill(getpid(), SIGWINCH) == 0 || 1 ? 0 : 0;
}
