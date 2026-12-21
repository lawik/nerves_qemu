#!/bin/sh
# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
# Runs a command and stops it when stdin closes.
#
# An Erlang port closes the stdin of what it started when the port is closed
# or the BEAM goes away, however it goes away. QEMU does not treat that as a
# reason to exit, so without this a crashed test run leaves a guest holding
# its disk image and its ports.

exec 3<&0
"$@" </dev/null 3<&- &
pid=$!

# Nothing is ever written to stdin, so this reads until it is closed. It is a
# shell builtin on purpose: killing the subshell then leaves no process behind
# holding the port's pipes open, which would keep the port from noticing that
# the command has exited.
{
    while read -r _ <&3; do :; done
    kill "$pid" 2>/dev/null
} >/dev/null 2>&1 &
watcher=$!
exec 3<&-

wait "$pid"
status=$?
kill "$watcher" 2>/dev/null

# The guest's own directory, with its disk. Removed here rather than by the
# BEAM so that it goes even when the BEAM went first.
if [ -n "$NERVES_QEMU_RUN_DIR" ]; then
    rm -rf "$NERVES_QEMU_RUN_DIR"
fi

exit "$status"
