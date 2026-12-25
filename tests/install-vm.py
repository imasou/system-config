#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install from the live ISO in a virtual machine, then check the result.

Usage: install-vm.py ISO OVMF_CODE OVMF_VARS WORK-DIRECTORY [SCENARIO...]

Runs both scenarios by default:

whole-disk  Run install.sh on one system disk and two storage disks, with strong
            encryption, ZFS and the newest kernel.  Cut the power during the
            installation and continue it, boot the installed system, and check its
            users and file systems.  Then check that it still boots without the
            ZFS pools.
beside      Install into an existing partition, next to another system, without
            encryption and ZFS, and start glasses with startx.

The servers of the Guix source code are blocked, because installing must work
without them.  Needs KVM, qemu-system-x86 and network access.
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import traceback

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

    started = []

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
        self.started.append(self)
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
            self.serial.sendall(b"zpool status; zfs list; ls -l /etc/zfs /dev/zfs; "
                                b"grep -iE 'zfs|zpool|spl:' /var/log/messages | "
                                b"tail -n 40; tail -n 60 /tmp/startx.log; echo end-$((40+2))\n")
            print(self.read_until(rb"end-42", 60)[0].decode(errors="replace"),
                  flush=True)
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


class Scenario:
    """One set of virtual disks, and the machines that use them."""

    def __init__(self, iso, code, variables, work, sizes):
        os.makedirs(work, exist_ok=True)
        self.iso, self.code, self.work = iso, code, work
        self.variables = f"{work}/vars.fd"
        shutil.copy(variables, self.variables)
        self.disks = []
        for number, size in enumerate(sizes):
            self.disks.append(f"{work}/disk{number}.qcow2")
            subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2",
                            self.disks[-1], size], check=True)

    def boot_live(self, name):
        machine = Machine(self.work, name, self.disks, self.code,
                          self.variables, self.iso)
        time.sleep(60)
        machine.screenshot()            # the first console shows the installer
        machine.shell("f3", ["", SERIAL_SHELL], 300)
        machine.run("rm /etc/hosts; echo '127.0.0.1 localhost git.guix.gnu.org "
                    "codeberg.org' > /etc/hosts")
        machine.run("for i in $(seq 60); do getent hosts ci.guix.gnu.org && "
                    "break; sleep 2; done", 180)
        return machine

    def boot(self, name, passphrase=None):
        machine = Machine(self.work, name, self.disks, self.code, self.variables)
        time.sleep(25)
        machine.screenshot()
        if passphrase:
            machine.type(passphrase + "\n")
        time.sleep(60)
        machine.screenshot()
        machine.shell("f2", [USER, PASSWORD, f'sudo sh -c "{SERIAL_SHELL}"',
                             PASSWORD], 300)
        return machine


def options(name):
    return (f"--unattended --answers={TESTS}/{name}.scm "
            f"--credentials={TESTS}/credentials.scm")


def check_system(system):
    """Check what does not depend on the disks."""
    system.run(f"test $(stat -c %U /home/{USER}) = {USER}")
    system.run("grep -q '^root:!:' /etc/shadow && id bob")
    system.run("test $(hostname) = testhost")
    system.run(f"test -e /home/{USER}/.xinitrc && command -v alacritty")
    # The new system can be changed without downloading the channels.
    system.run("guix describe | grep nonguix")
    system.run("guix system build --no-grafts "
               "/etc/system-config/configuration.scm", 900)
    system.run("herd status")


def install_whole_disk(*arguments):
    """Encrypted, with ZFS, on empty disks, with a power cut."""
    scenario = Scenario(*arguments, ("80G", "10G", "10G"))
    live = scenario.boot_live("live")
    live.run(f"{INSTALL} --dry-run {options('answers')} 2>&1", 1200)
    live.run("test -z \"$(lsblk -nro FSTYPE /dev/vda | tr -d '[:space:]')\"")
    live.run(f"(({INSTALL} {options('answers')} > /root/install.log 2>&1; "
             "touch /root/ended) &)")
    # Cut the power once some downloads are finished.
    live.run("until test $(ls /mnt/tmp/guix-inst/store 2>/dev/null | wc -l) "
             "-gt 300 -o -e /root/ended; do sleep 5; done; "
             "tail -n 20 /root/install.log; test ! -e /root/ended",
             3600)
    live.process.kill()
    live.process.wait()

    live = scenario.boot_live("live-resumed")
    live.run(f"{INSTALL} --resume <<< '{PASSPHRASE}' 2>&1 | cat; "
             "test ${PIPESTATUS[0]} = 0", 3 * 3600)
    live.run("lsblk -nro PARTLABEL | grep guix-root")
    live.run("cryptsetup luksDump /dev/vda2 | grep argon2id")
    live.restart()

    for name in "first-boot", "second-boot":
        system = scenario.boot(name, PASSPHRASE)
        system.run("test $(findmnt -no FSTYPE /) = ext4")
        system.run("test $(findmnt -no FSTYPE /home) = zfs")
        system.run("test $(findmnt -no FSTYPE /storage) = zfs")
        system.run("test $(zfs get -Ho value encryption ssd/home) != off")
        system.run("test $(zfs get -Ho value keyformat ssd) = raw")
        system.run("uname -r | grep -v '^6'")        # the newest kernel
        system.run("zpool status -x | grep 'all pools are healthy'")
        system.run(f"test $(stat -c %U /storage) = {USER}")
        system.run("test -z \"$(ls /etc/zfs/create-*)\"")
        system.run("date | grep E[SD]T")
        system.run("ls -d /run/current-system/locale/*/de_DE.utf8")
        check_system(system)
        if name == "first-boot":
            system.run(f"echo kept > /home/{USER}/file; echo kept > /storage/file")
        system.run(f"grep kept /home/{USER}/file /storage/file")
        system.restart()

    system = scenario.boot("before-damage", PASSPHRASE)
    system.run("dd if=/dev/zero of=/dev/vda3 bs=1M count=8 conv=fsync; "
               "dd if=/dev/zero of=/dev/vda3 bs=1M count=8 conv=fsync "
               "seek=$(($(blockdev --getsize64 /dev/vda3) / 1048576 - 8))")
    system.process.kill()
    system.process.wait()
    system = scenario.boot("without-pool", PASSPHRASE)
    system.run("test $(findmnt -no FSTYPE /home) = ext4")
    system.run("herd status")
    system.restart()


def install_beside(*arguments):
    """Not encrypted, on Btrfs, next to another system on the same disk."""
    scenario = Scenario(*arguments, ("80G",))
    live = scenario.boot_live("live")
    live.run("mkdir -p /media; parted -s /dev/vda -- mklabel gpt mkpart ESP fat32 1MiB 513MiB "
             "set 1 esp on mkpart other 513MiB 5GiB mkpart new 5GiB 100% && "
             "sleep 3 && mkfs.fat -F 32 /dev/vda1 && mkfs.ext4 -q /dev/vda2")
    for number in 1, 2:
        live.run(f"mount /dev/vda{number} /media && mkdir -p /media/EFI/BOOT && "
                 "echo other > /media/EFI/BOOT/BOOTX64.EFI && umount /media")
    live.run(f"{INSTALL} {options('answers-beside')} 2>&1 | cat; "
             "test ${PIPESTATUS[0]} = 0", 3 * 3600)
    live.restart()

    system = scenario.boot("first-boot")
    system.run("test $(findmnt -no FSTYPE /) = btrfs")
    system.run("test ! -e /sys/module/zfs")
    system.run("grep other /efi/EFI/BOOT/BOOTX64.EFI")
    system.run("mount /dev/vda2 /mnt && grep other /mnt/EFI/BOOT/BOOTX64.EFI")
    check_system(system)
    # Start the default desktop from a text console.
    system.press("ctrl", "alt", "f3")
    time.sleep(2)
    for line in USER, PASSWORD, "startx >/tmp/startx.log 2>&1":
        system.type(f"{line}\n")
        time.sleep(4)
    time.sleep(20)
    system.screenshot()
    system.run(f"pgrep -u {USER} -x glasses && pgrep -u {USER} -x stream")
    system.restart()


def main(iso, code, variables, work, *names):
    scenarios = {"whole-disk": install_whole_disk, "beside": install_beside}
    failed = []
    for name in names or scenarios:
        print(f"=== {name}", flush=True)
        try:
            scenarios[name](iso, code, variables, f"{work}/{name}")
        except Exception:               # still try the others
            traceback.print_exc()
            failed.append(name)
            for machine in Machine.started:
                machine.process.kill()
                machine.process.wait()
        for disk in os.listdir(f"{work}/{name}"):
            if disk.endswith(".qcow2"):
                os.remove(f"{work}/{name}/{disk}")
    if failed:
        sys.exit(f"install-vm: failed: {', '.join(failed)}")
    print("install-vm: OK")


if __name__ == "__main__":
    main(*sys.argv[1:])
