// SPDX-License-Identifier: Apache-2.0
//
//  PTYSpawn.h
//  RackPilot
//
//  C shim for spawning a child process with a controlling pseudo-terminal.
//
//  Swift deliberately marks fork() unavailable. `posix_spawn` cannot make the slave
//  side the *controlling* terminal, and without that `ssh`'s read_passphrase() fails
//  with "can't open /dev/tty: Device not configured", so the password prompt can never
//  be answered. This file provides the one operation Swift cannot express.
//

#ifndef PTYSpawn_h
#define PTYSpawn_h

#include <sys/types.h>

/// Spawns `path` attached to a new pseudo-terminal.
///
/// The child calls setsid() and ioctl(TIOCSCTTY) so `/dev/tty` resolves to the pty,
/// which is what ssh requires to read a password from the terminal.
///
/// @param path        Absolute path of the executable.
/// @param argv        NULL-terminated argument vector, argv[0] is the program name.
/// @param envp        NULL-terminated environment vector.
/// @param master_out  Receives the master side file descriptor on success.
/// @param columns     Initial terminal width.
/// @param rows        Initial terminal height.
/// @return            Child pid on success, -1 on failure (errno is set).
pid_t rackpilot_spawn_pty(
    const char *path,
    char *const argv[],
    char *const envp[],
    int *master_out,
    int columns,
    int rows
);

/// Resizes the terminal and notifies the child, for window-size changes.
///
/// @return 0 on success, -1 on failure.
int rackpilot_resize_pty(int master_fd, int columns, int rows);

#endif /* PTYSpawn_h */
