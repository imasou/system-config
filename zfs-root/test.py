#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install example.scm on an encrypted ZFS root, and start it in virtual machines.

Usage: test.py OVMF_CODE OVMF_VARS WORK-DIRECTORY

Needs root, KVM, Guix, ZFS, qemu-system-x86, gdisk and dosfstools.  Creates and
destroys a pool named "rpool", so do not run it on a computer that has one.
"""

import os
import re
import shutil
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
MODULES = os.path.join(os.path.dirname(HERE), "modules")
PASSPHRASE = "correct horse"
PROMPT = rb"root@zfs-root [^#\n]*# "


def run(*command, **options):
    print("+", *command, flush=True)
    return subprocess.run(command, check=True, text=True, **options)


def check(condition, message):
    if not condition:
        raise RuntimeError(message)
    print("ok:", message, flush=True)


class Disk:
    """A disk image with a FAT partition for /boot and a pool."""

    def __init__(self, path, mount_point):
        self.path, self.root = path, mount_point
        self.loop = None

    def attach(self):
        self.loop = run("losetup", "--find", "--show", "--partscan", self.path,
                        stdout=subprocess.PIPE).stdout.strip()
        run("udevadm", "settle")

    def detach(self):
        run("losetup", "--detach", self.loop)
        self.loop = None

    def create(self):
        run("truncate", "--size=16G", self.path)
        run("sgdisk", "--new=1:0:+1G", "--typecode=1:ef00",
            "--new=2:0:0", "--typecode=2:bf00", self.path)
        self.attach()
        run("mkfs.vfat", "-F", "32", "-n", "BOOT", f"{self.loop}p1")
        run("zpool", "create", "-o", "ashift=12", "-R", self.root,
            "-O", "mountpoint=none", "-O", "compression=zstd",
            "-O", "acltype=posixacl", "-O", "xattr=sa",
            "-O", "encryption=on", "-O", "keyformat=passphrase",
            "rpool", f"{self.loop}p2", input=PASSPHRASE + "\n")
        run("zfs", "create", "-o", "mountpoint=legacy", "rpool/root")
        run("mount", "-t", "zfs", "rpool/root", self.root)
        run("zfs", "create", "-o", "mountpoint=/home", "rpool/home")
        self.mount_boot()

    def mount_boot(self):
        os.makedirs(f"{self.root}/boot", exist_ok=True)
        run("mount", f"{self.loop}p1", f"{self.root}/boot")

    def unmount_boot(self):
        run("umount", f"{self.root}/boot")

    def export(self):
        self.unmount_boot()
        run("zfs", "unmount", "rpool/home")
        run("umount", self.root)
        run("zpool", "export", "rpool")
        self.detach()


class Machine:
    """A virtual machine that is used through its serial port."""

    def __init__(self, work, name, disk, code, variables):
        self.log = open(f"{work}/{name}.log", "wb")
        path = f"{work}/serial"
        if os.path.exists(path):
            os.remove(path)
        self.process = subprocess.Popen([
            "qemu-system-x86_64", "-machine", "q35,accel=kvm:tcg",
            "-cpu", "max", "-smp", "2", "-m", "4G", "-display", "none",
            "-no-reboot", "-nic", "none",
            "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
            "-drive", f"if=pflash,format=raw,file={variables}",
            "-drive", f"if=virtio,format=raw,cache=unsafe,file={disk}",
            "-serial", f"unix:{path},server,nowait"])
        for _ in range(50):
            try:
                self.serial = socket.socket(socket.AF_UNIX)
                self.serial.connect(path)
                break
            except OSError:
                time.sleep(0.2)
        self.serial.settimeout(1)
        self.data = b""

    def wait(self, pattern, timeout=120):
        """Return the output up to PATTERN."""
        deadline = time.time() + timeout
        while True:
            match = re.search(pattern, self.data)
            if match:
                before = self.data[:match.end()]
                self.data = self.data[match.end():]
                return before.decode(errors="replace")
            if time.time() > deadline:
                raise RuntimeError(f"no {pattern} within {timeout} s; the end of"
                                   f" the output:\n"
                                   + self.data[-3000:].decode(errors="replace"))
            try:
                chunk = self.serial.recv(65536)
            except TimeoutError:
                continue
            self.log.write(chunk)
            self.log.flush()
            self.data += chunk

    def send(self, text):
        time.sleep(0.5)                 # let the program read the terminal first
        self.serial.sendall(text.encode() + b"\n")

    def unlock(self):
        self.wait(rb"Enter passphrase for 'rpool':")
        self.send(PASSPHRASE)

    def log_in(self):
        self.wait(rb"zfs-root login: ", 180)
        self.send("root")
        self.wait(PROMPT)

    def run(self, command):
        self.send(command)
        return self.wait(PROMPT)

    def stop(self):
        self.send("reboot")
        # Keep reading: a full console would stop the machine, and the output
        # shows what it waits for if it does not end.
        deadline = time.time() + 300
        while self.process.poll() is None and time.time() < deadline:
            try:
                chunk = self.serial.recv(65536)
            except TimeoutError:
                continue
            if not chunk:
                time.sleep(0.2)
            self.log.write(chunk)
            self.log.flush()
            self.data += chunk
        if self.process.poll() is None:
            raise RuntimeError("the machine did not restart; the end of the output:\n"
                               + self.data[-3000:].decode(errors="replace"))
        self.data = b""

    def kill(self):
        self.process.kill()
        self.process.wait()


def main():
    code, variables, work = sys.argv[1:]
    os.makedirs(work, exist_ok=True)
    work = os.path.abspath(work)
    root = f"{work}/root"
    os.makedirs(root, exist_ok=True)
    shutil.copy(variables, f"{work}/vars.fd")
    disk = Disk(f"{work}/disk.img", root)

    def start(name):
        print(f"starting {name}", flush=True)
        return Machine(work, name, disk.path, code, f"{work}/vars.fd")

    # ZFS recognizes a pool that another computer uses by this number.
    if not os.path.exists("/etc/hostid"):
        run("zgenhostid")

    disk.create()
    os.makedirs(f"{root}/boot/guix/deleted-system")
    run("guix", "system", "init", "-L", MODULES, f"{HERE}/example.scm", root)
    run("find", f"{root}/boot", "-size", "+0", "-not", "-path", "*/x86_64-efi/*")
    check(not os.path.exists(f"{root}/boot/guix/deleted-system"),
          "the installer deleted the files of a system that is gone")
    disk.export()

    machine = start("first")
    machine.wait(rb"Enter passphrase for 'rpool':")
    machine.send("wrong")
    machine.unlock()
    machine.log_in()
    mounts = machine.run("cat /proc/mounts")
    check(re.search(r"^rpool/root / zfs rw", mounts, re.M), "the root is on ZFS")
    check(re.search(r"^rpool/home /home zfs rw", mounts, re.M), "/home is on ZFS")
    check("alice" in machine.run("stat -c %U /home/*"),
          "the home directory was created")
    machine.run("echo kept > /root/file; echo kept > /home/alice/file")
    machine.stop()

    machine = start("second")
    machine.unlock()
    machine.log_in()
    check(machine.run("cat /root/file /home/alice/file").count("kept") == 2,
          "files are kept over a restart")
    check("pools are healthy" in machine.run("zpool status -x"),
          "the pool is healthy")
    # As if the power had failed before the new kernel was copied.
    machine.run("sed -i 's|/guix/[^/ ]*/bzImage|/guix/missing/bzImage|' "
                "/boot/grub/grub.cfg")
    check("missing" in machine.run("grep bzImage /boot/grub/grub.cfg"),
          "the newest kernel is missing")
    machine.stop()

    machine = start("interrupted-update")
    machine.unlock()
    machine.log_in()
    check(True, "it starts the last good configuration after such an update")
    machine.run("cp /boot/grub/last-good.cfg /boot/grub/grub.cfg")
    machine.stop()

    # Use the pool on this computer, and do not export it.
    disk.attach()
    run("zpool", "import", "-f", "-N", "rpool")
    run("sync")
    run("cp", "--sparse=always", disk.path, f"{work}/used.img")
    run("zpool", "export", "rpool")
    disk.detach()
    disk.path = f"{work}/used.img"
    machine = start("used-elsewhere")
    machine.wait(rb"Could not import the ZFS pool 'rpool'")
    check(True, "it refuses a pool that another computer uses")
    machine.kill()

    disk.attach()
    disk.mount_boot()
    config = f"{root}/boot/grub/grub.cfg"
    with open(config) as file:
        text = file.read()
    with open(config, "w") as file:
        file.write(text.replace("nohibernate", "zfs.force nohibernate"))
    disk.unmount_boot()
    disk.detach()
    machine = start("forced")
    machine.unlock()
    machine.log_in()
    check(True, "zfs.force imports it")
    machine.stop()
    print("All tests passed.")


main()
