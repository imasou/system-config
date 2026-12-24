#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install from the live ISO in a virtual machine, then check the result.

Usage: install-vm.py ISO OVMF_CODE OVMF_VARS WORK-DIRECTORY

Runs install.sh on one system disk and two storage disks, with the answers in
this directory.  Cuts the power during the installation and continues it, boots
the installed system, and checks its users and file systems.  Then checks that it
still boots without the ZFS pools.  The servers of the Guix source code are
blocked, because installing must work without them.  Needs KVM, qemu-system-x86
and network access.
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time

PASSPHRASE = "correct horse"            # these are from credentials.scm
USER = "alice"
PASSWORD = "alice-password"
SERIAL_SHELL = "bash -l </dev/ttyS0 >/dev/ttyS0 2>&1"
INSTALL = "/etc/system-config/install.sh"
TESTS = "/etc/system-config/tests"
KEYS = {" ": "spc", "\n": "ret", "/": "slash", "-": "minus", ".": "dot",
        '"': "shift-apostrophe",
        ">": "shift-dot", "<": "shift-comma", "&": "shift-7", ";": "semicolon"}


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
            "-no-reboot", "-vga", "std", "-nic", "user,model=virtio-net-pci",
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
        """Type the lines LOGIN on virtual console CONSOLE to log in, and start
        a root shell on the serial port."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            self.screenshot()
            self.press("ctrl", "alt", console)
            time.sleep(2)
            for line in login:
                self.type(f"{line}\n")
                time.sleep(4)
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

    def restart(self):
        """Restart the system, which ends QEMU because of '-no-reboot'."""
        self.serial.sendall(b"sync; herd stop root\n")
        try:
            self.process.wait(180)
        except subprocess.TimeoutExpired:
            self.screenshot()
            self.process.kill()
            raise


def main(iso, code, variables, work):
    os.makedirs(work, exist_ok=True)
    shutil.copy(variables, f"{work}/vars.fd")
    variables = f"{work}/vars.fd"
    disks = [f"{work}/disk{number}.qcow2" for number in range(3)]
    for disk, size in zip(disks, ("80G", "10G", "10G")):
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", disk, size],
                       check=True)

    def boot_live(name):
        machine = Machine(work, name, disks, code, variables, iso)
        time.sleep(60)
        machine.screenshot()            # the first console shows the installer
        machine.shell("f3", ["", SERIAL_SHELL], 300)
        machine.run("rm /etc/hosts; echo '127.0.0.1 localhost git.guix.gnu.org "
                    "codeberg.org' > /etc/hosts")
        machine.run("for i in $(seq 60); do getent hosts ci.guix.gnu.org && "
                    "break; sleep 2; done", 180)
        return machine

    live = boot_live("live")
    options = (f"--unattended --answers={TESTS}/answers.scm "
               f"--credentials={TESTS}/credentials.scm")
    live.run(f"{INSTALL} --dry-run {options} 2>&1", 1200)
    live.run("test -z \"$(lsblk -nro FSTYPE /dev/vda | tr -d '[:space:]')\"")
    live.run(f"({INSTALL} {options} > /root/install.log 2>&1 &)")
    # Cut the power once some downloads are finished.
    live.run("until test $(ls /mnt/tmp/guix-inst/store 2>/dev/null | wc -l) "
             "-gt 300; do sleep 5; pgrep -f install.sh >/dev/null || break; "
             "done; tail -n 20 /root/install.log; pgrep -f install.sh; sync",
             3600)
    live.process.kill()
    live.process.wait()

    live = boot_live("live-resumed")
    live.run(f"{INSTALL} --resume <<< '{PASSPHRASE}' 2>&1 | cat; "
             "test ${PIPESTATUS[0]} = 0", 3 * 3600)
    live.run("lsblk -nro PARTLABEL | grep guix-root")
    live.restart()

    def boot(name):
        machine = Machine(work, name, disks, code, variables)
        time.sleep(25)
        machine.screenshot()
        machine.type(PASSPHRASE + "\n")
        time.sleep(60)
        machine.shell("f2", [USER, PASSWORD, f'sudo sh -c "{SERIAL_SHELL}"',
                             PASSWORD], 300)
        return machine

    for name in "first-boot", "second-boot":
        system = boot(name)
        system.run("test $(findmnt -no FSTYPE /) = ext4")
        system.run("test $(findmnt -no FSTYPE /home) = zfs")
        system.run("test $(findmnt -no FSTYPE /storage) = zfs")
        system.run("test $(zfs get -Ho value encryption ssd/home) != off")
        system.run("zpool status -x | grep 'all pools are healthy'")
        for path in f"/home/{USER}", "/storage":
            system.run(f"test $(stat -c %U {path}) = {USER}")
        system.run("grep -q '^root:!:' /etc/shadow && id bob")
        system.run("test $(hostname) = testhost && date | grep E[SD]T")
        system.run("ls -d /run/current-system/locale/*/de_DE.utf8")
        # The new system can be changed without downloading the channels.
        system.run("guix describe | grep nonguix")
        system.run("guix system build --no-grafts "
                   "/etc/system-config/configuration.scm", 900)
        if name == "first-boot":
            system.run(f"echo kept > /home/{USER}/file; echo kept > /storage/file")
        system.run(f"grep kept /home/{USER}/file /storage/file")
        system.run("herd status")
        system.restart()

    system = boot("before-damage")
    system.run("dd if=/dev/zero of=/dev/vda3 bs=1M count=8 conv=fsync; "
               "dd if=/dev/zero of=/dev/vda3 bs=1M count=8 conv=fsync "
               "seek=$(($(blockdev --getsize64 /dev/vda3) / 1048576 - 8))")
    system.process.kill()
    system.process.wait()
    system = boot("without-pool")
    system.run("test $(findmnt -no FSTYPE /home) = ext4")
    system.run("herd status")
    system.restart()
    print("install-vm: OK")


if __name__ == "__main__":
    main(*sys.argv[1:])
