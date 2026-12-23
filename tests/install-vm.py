#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install from the live ISO in a virtual machine, then check the result.

Usage: install-vm.py ISO OVMF_CODE OVMF_VARS WORK-DIRECTORY

Runs install.sh on one system disk and two storage disks, boots the installed
system, and checks its file systems.  Then checks that it still boots without
the ZFS pools.  Needs KVM, qemu-system-x86 and network access.
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time

PASSPHRASE = "correct horse"
USER = "alice"
KEYS = {" ": "spc", "\n": "ret", "/": "slash", "-": "minus", ".": "dot",
        ">": "shift-dot", "<": "shift-comma", "&": "shift-7", ";": "semicolon"}

HANGS = []                              # machines that did not shut down


class Machine:
    """A QEMU virtual machine with a shell on its serial port."""

    def __init__(self, work, name, disks, code, variables, iso=None):
        self.work, self.name, self.shots = work, name, 0
        self.log = open(f"{work}/{name}.log", "wb")
        qmp, serial = f"{work}/qmp", f"{work}/serial"
        for path in (qmp, serial):
            if os.path.exists(path):
                os.remove(path)
        command = [
            "qemu-system-x86_64", "-machine", "q35,accel=kvm", "-cpu", "host",
            "-smp", str(os.cpu_count()), "-m", "10G", "-display", "none",
            "-vga", "std", "-nic", "user,model=virtio-net-pci",
            "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
            "-drive", f"if=pflash,format=raw,file={variables}",
            "-qmp", f"unix:{qmp},server,nowait",
            "-serial", f"unix:{serial},server,nowait"]
        for number, disk in enumerate(disks):
            command += [
                "-drive", f"if=none,id=d{number},format=qcow2,discard=unmap,"
                          f"cache=unsafe,file={disk}",
                "-device", f"virtio-blk-pci,drive=d{number},serial=disk{number},"
                           f"bootindex={number + 1}"]
        if iso:
            command += ["-drive", f"if=none,id=iso,media=cdrom,file={iso}",
                        "-device", "ide-cd,drive=iso,bootindex=0"]
        self.process = subprocess.Popen(command)
        self.qmp = self.connect(qmp).makefile("rw")
        self.qmp.readline()
        self.control("qmp_capabilities")
        self.serial = self.connect(serial)
        self.serial.settimeout(1)

    @staticmethod
    def connect(path):
        for _ in range(50):
            try:
                connection = socket.socket(socket.AF_UNIX)
                connection.connect(path)
                return connection
            except OSError:
                time.sleep(0.2)
        raise RuntimeError(f"cannot connect to {path}")

    def control(self, command, **arguments):
        self.qmp.write(json.dumps({"execute": command, "arguments": arguments}))
        self.qmp.flush()
        while True:
            reply = json.loads(self.qmp.readline())
            if "error" in reply:
                raise RuntimeError(reply["error"])
            if "return" in reply:
                return reply["return"]

    def press(self, *keys):
        self.control("send-key", keys=[{"type": "qcode", "data": key}
                                       for key in keys])
        time.sleep(0.15)

    def type(self, text):
        for character in text:
            key = KEYS.get(character, character.lower())
            if character.isupper():
                key = f"shift-{key}"
            self.press(*key.split("-"))

    def screenshot(self):
        self.shots += 1
        self.control("screendump", format="png",
                     filename=f"{self.work}/{self.name}-{self.shots:02}.png")

    def read_until(self, pattern, timeout):
        """Return the output before PATTERN, and the match."""
        data, deadline = bytearray(), time.time() + timeout
        while time.time() < deadline:
            try:
                chunk = self.serial.recv(65536)
            except TimeoutError:
                chunk = b""
            else:
                if not chunk:
                    raise OSError("the machine stopped")
            self.log.write(chunk)
            self.log.flush()
            # Search only the new data: an installation prints a lot.
            start = max(0, len(data) - 100)
            data += chunk
            match = re.compile(pattern).search(data, start)
            if match:
                return bytes(data[:match.start()]), match
        self.screenshot()
        raise TimeoutError(f"no {pattern!r} within {timeout} s")

    def shell(self, console, login, timeout):
        """Log in on virtual console CONSOLE, and move the shell to the
        serial port."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.screenshot()
            self.press("ctrl", "alt", console)
            time.sleep(2)
            self.type(login)
            time.sleep(4)
            self.type("bash -l </dev/ttyS0 >/dev/ttyS0 2>&1\n")
            time.sleep(2)
            self.serial.sendall(b"stty -echo; PS1=; echo shell-$((40+2))\n")
            try:
                self.read_until(rb"shell-42", 15)
                return
            except TimeoutError:
                pass
        raise TimeoutError("could not log in")

    def run(self, command, timeout=60):
        print(f"{self.name}# {command}", flush=True)
        self.serial.sendall(f"{command}; echo exit-$?-\n".encode())
        output, match = self.read_until(rb"exit-(\d+)-", timeout)
        output = output.decode(errors="replace").strip()
        print(output[-3000:], flush=True)
        if match[1] != b"0":
            self.screenshot()
            raise RuntimeError(f"{command!r} failed")
        return output

    def power_off(self):
        """Shut down.  If that hangs, record why, and go on with the test."""
        self.serial.sendall(
            b"echo 1 >/proc/sys/kernel/sysrq; echo 7 >/proc/sys/kernel/printk\n"
            b"tail -n0 -f /var/log/messages &\n"
            b"(trap '' TERM HUP; while sleep 3; do date; "
            b"ps -eo pid,ppid,stat,wchan:20,args | grep -v ' \\['; done) &\n"
            b"sync; herd stop root\n")
        try:
            self.read_until(rb"never printed", 120)
        except (TimeoutError, OSError):
            pass
        try:
            self.process.wait(1)
            return
        except subprocess.TimeoutExpired:
            pass
        print(f"{self.name}: did not shut down", flush=True)
        HANGS.append(self.name)
        for console in "f1", "f3", "f12":
            self.press("ctrl", "alt", console)
            time.sleep(2)
            self.screenshot()
        for key in "w", "t":                    # blocked tasks, all tasks
            self.press("alt", "sysrq", key)
            time.sleep(3)
            self.screenshot()
        self.process.kill()
        self.process.wait()


def main(iso, code, variables, work):
    os.makedirs(work, exist_ok=True)
    shutil.copy(variables, f"{work}/vars.fd")
    variables = f"{work}/vars.fd"
    disks = [f"{work}/disk{number}.qcow2" for number in range(3)]
    for disk, size in zip(disks, ("80G", "10G", "10G")):
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", disk, size],
                       check=True)

    live = Machine(work, "live", disks, code, variables, iso)
    time.sleep(60)
    live.shell("f3", "\n", 300)
    live.run("for i in $(seq 60); do getent hosts git.guix.gnu.org && break; "
             "sleep 2; done", 180)
    answers = "\\n".join([USER, "testhost", "Europe/Berlin", "60", "mirror",
                          PASSPHRASE, PASSPHRASE, "erase", ""])
    live.run(f"printf '{answers}' | /etc/system-config/install.sh "
             "/dev/vda /dev/vdb /dev/vdc 2>&1 | cat; test ${PIPESTATUS[1]} = 0",
             3 * 3600)
    live.power_off()

    def boot(name):
        machine = Machine(work, name, disks, code, variables)
        time.sleep(25)
        machine.screenshot()
        machine.type(PASSPHRASE + "\n")
        time.sleep(60)
        machine.shell("f2", "root\n", 300)
        return machine

    for name in "first-boot", "second-boot":
        system = boot(name)
        system.run("test $(findmnt -no FSTYPE /) = ext4")
        system.run("test $(findmnt -no FSTYPE /home) = zfs")
        system.run("test $(findmnt -no FSTYPE /storage) = zfs")
        system.run("test $(zfs get -Ho value encryption ssd/home) != off")
        system.run("zpool status -x | grep 'all pools are healthy'")
        system.run(f"test $(stat -c %U /home/{USER}) = {USER}")
        if name == "first-boot":
            system.run(f"echo kept > /home/{USER}/file; echo kept > /storage/file")
        system.run(f"grep kept /home/{USER}/file /storage/file")
        system.run("herd status")
        system.power_off()

    system = boot("before-damage")
    system.run("dd if=/dev/zero of=/dev/vda3 bs=1M count=8 conv=fsync; "
               "dd if=/dev/zero of=/dev/vda3 bs=1M count=8 conv=fsync "
               "seek=$(($(blockdev --getsize64 /dev/vda3) / 1048576 - 8))")
    system.process.kill()
    system.process.wait()
    system = boot("without-pool")
    system.run("test $(findmnt -no FSTYPE /home) = ext4")
    system.run("herd status")
    system.power_off()
    if HANGS:
        sys.exit(f"install-vm: did not shut down: {', '.join(HANGS)}")
    print("install-vm: OK")


if __name__ == "__main__":
    main(*sys.argv[1:])
