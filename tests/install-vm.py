#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Install from the live ISO in a virtual machine, then check the result.

Usage: install-vm.py ISO OVMF_CODE OVMF_VARS WORK-DIRECTORY SCENARIO...

whole-disk  Run install.sh on one system disk and two storage disks, with strong
            encryption, ZFS and the newest kernel.  Cut the power during the
            installation and continue it, boot the installed system, and check its
            users and file systems.  Then check that it still boots without the
            ZFS pools.
beside      Install into an existing partition, next to another system, without
            encryption and ZFS, and start glasses with startx.
offline     Install the NVIDIA driver from the offline ISO, without a network.
            NVIDIA_INSTALLER must name the file that the offline ISO asks for.
netboot     Start the netboot ISO, and let it load the live ISO named by LIVE_ISO
            from a web server.

The servers of the Guix source code are blocked, because installing must work
without them.  Needs KVM, qemu-system-x86 and network access, and mtools for the
scenario offline.
"""

import functools
import http.server
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
import traceback

PASSPHRASE = "correct horse"            # these are from credentials.scm
USER = "alice"
PASSWORD = "alice-password"
SERIAL_SHELL = "bash -l </dev/ttyS0 >/dev/ttyS0 2>&1"
INSTALL = "/etc/praxis/install.sh"
TESTS = "/etc/praxis/tests"
KEYS = {" ": "spc", "\n": "ret", "/": "slash", "-": "minus", ".": "dot",
        '"': "shift-apostrophe",
        ">": "shift-dot", "<": "shift-comma", "&": "shift-7", ";": "semicolon",
        ":": "shift-semicolon"}


class Machine:
    """A QEMU virtual machine with a shell on its serial port."""

    started = []

    def __init__(self, work, name, disks, code, variables, iso=None,
                 network=True):
        self.work, self.name, self.shots = work, name, 0
        self.log = open(f"{work}/{name}.log", "wb")
        qmp, serial = f"{work}/qmp", f"{work}/serial"
        for path in (qmp, serial):
            if os.path.exists(path):
                os.remove(path)
        command = [
            "qemu-system-x86_64", "-machine", "q35,accel=kvm", "-cpu", "host",
            "-smp", str(os.cpu_count()), "-m", "10G", "-display", "none",
            "-no-reboot", "-vga", "std",
            "-nic", "user,model=virtio-net-pci" if network else "none",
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

    def boot_live(self, name, network=True):
        machine = Machine(self.work, name, self.disks, self.code,
                          self.variables, self.iso, network)
        time.sleep(60)
        machine.screenshot()            # the first console shows the installer
        machine.shell("f3", ["", SERIAL_SHELL], 300)
        if not network:
            return machine
        machine.run("rm /etc/hosts; echo '127.0.0.1 localhost git.guix.gnu.org "
                    "codeberg.org' > /etc/hosts")
        machine.run("for i in $(seq 60); do getent hosts ci.guix.gnu.org && "
                    "break; sleep 2; done", 180)
        return machine

    def boot(self, name, passphrase=None, network=True):
        machine = Machine(self.work, name, self.disks, self.code, self.variables,
                          network=network)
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


def check_system(system, network=True):
    """Check what does not depend on the disks."""
    system.run(f"test $(stat -c %U /home/{USER}) = {USER}")
    system.run("grep -q '^root:!:' /etc/shadow && id bob")
    system.run("test $(hostname) = testhost")
    system.run(f"test -e /home/{USER}/.xinitrc && command -v alacritty")
    # The new system can be changed without downloading the channels.
    system.run("guix describe | grep praxis && test ! -e /etc/praxis")
    if network:
        system.run("guix system build --no-grafts "
                   "/etc/config.scm", 900)
    system.run("herd status")


def check_tuigreet(system):
    """Log in with tuigreet, and wait for the only desktop, Xfce."""
    system.press("ctrl", "alt", "f7")
    time.sleep(3)
    system.screenshot()
    for line in USER, PASSWORD:
        system.type(f"{line}\n")
        time.sleep(4)
    try:
        system.run(f"for i in $(seq 60); do pgrep -u {USER} -f xfce4-session && "
                   f"pgrep -u {USER} xfce4-panel && break; sleep 2; done; "
                   f"pgrep -u {USER} xfce4-panel", 180)
        time.sleep(5)
    finally:
        system.screenshot()
    system.run(f"test -S /run/user/$(id -u {USER})/pipewire-0")


def check_own_home(system):
    """Have the user change their own home environment."""
    home = f"/home/{USER}/.config/guix/guix-home-config.scm"
    system.run(f"test $(stat -c %U {home}) = {USER}")
    system.run(f"sed -i 's/;; \"git\"/\"tree\"/' {home} && grep '^ *\"tree\"' {home}")
    system.run(f"su - {USER} -c 'guix home reconfigure {home}' 2>&1 | tail -n 30; "
               "test ${PIPESTATUS[0]} = 0", 1800)


def check_praxis_command(system):
    """Save the key, back up and restore, and clean up."""
    system.run("cd /root && truncate -s 64M stick && truncate -s 2G backup && "
               "losetup /dev/loop6 stick && losetup /dev/loop7 backup && "
               "mkfs.fat /dev/loop6")
    system.run("praxis save-key /dev/loop6 && mount /dev/loop6 /mnt && "
               "cmp /etc/zfs/key /mnt/praxis-zfs-key-* && umount /mnt")
    system.run("printf 'erase\\nbackup-password\\nbackup-password\\n' | "
               "praxis backup-setup /dev/loop7", 120)
    system.run("praxis backup-if-due", 300)
    system.run("praxis backups | grep /home && ! mountpoint /run/praxis-backup")
    system.run(f"praxis restore /root/restored && "
               f"grep kept /root/restored/home/{USER}/file && "
               "cmp /etc/zfs/key /root/restored/etc/zfs/key", 300)
    system.run("praxis clean 2>&1 | tail -n 20; test -e /var/lib/praxis/clean", 900)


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
            check_tuigreet(system)
            check_own_home(system)
            check_praxis_command(system)
        # The system must not replace it at the next start.
        system.run(f"test -x /home/{USER}/.guix-home/profile/bin/tree")
        system.run("test ! -e /home/bob/.guix-home/profile/bin/tree")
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
    # Glasses writes its settings when it first starts.
    system.run(f"test -w /home/{USER}/.config/glasses/config.scm")
    system.restart()


def install_offline(*arguments):
    """Encrypted, with ZFS and the NVIDIA driver, without a network."""
    scenario = Scenario(*arguments, ("80G",))
    live = scenario.boot_live("live-without-file", network=False)
    # It must notice the missing file before it changes the disk.
    live.run(f"! {INSTALL} {options('answers-offline')} 2>&1", 600)
    live.run("test -z \"$(lsblk -nro FSTYPE /dev/vda | tr -d '[:space:]')\"")
    live.process.kill()
    live.process.wait()

    # A USB stick with the file.
    stick = f"{scenario.work}/stick"
    with open(stick, "wb") as image:
        image.truncate(1 << 30)
    file = os.environ["NVIDIA_INSTALLER"]
    subprocess.run(["mformat", "-i", stick, "-F", "::"], check=True)
    subprocess.run(["mcopy", "-i", stick, file,
                    "::" + re.sub("^[a-z0-9]{32}-", "", os.path.basename(file))],
                   check=True)
    system_disks = list(scenario.disks)
    scenario.disks.append(f"{stick}.qcow2")
    subprocess.run(["qemu-img", "convert", "-O", "qcow2", stick,
                    scenario.disks[-1]], check=True)
    os.remove(stick)

    live = scenario.boot_live("live", network=False)
    live.run(f"{INSTALL} {options('answers-offline')} 2>&1 | cat; "
             "test ${PIPESTATUS[0]} = 0", 3 * 3600)
    live.restart()

    scenario.disks = system_disks
    system = scenario.boot("first-boot", PASSPHRASE, network=False)
    system.run("test $(findmnt -no FSTYPE /home) = zfs")
    system.run("modinfo -k $(uname -r) nvidia || "
               "ls /run/booted-system/kernel/lib/modules/*/*/ | grep nvidia")
    check_system(system, network=False)
    system.restart()


def netboot(iso, code, variables, work):
    """Load the live ISO from a web server that the user types."""
    live_iso = os.path.realpath(os.environ["LIVE_ISO"])
    server = http.server.ThreadingHTTPServer(
        ("127.0.0.1", 0),
        functools.partial(http.server.SimpleHTTPRequestHandler,
                          directory=os.path.dirname(live_iso)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    scenario = Scenario(iso, code, variables, work, ())
    machine = Machine(work, "netboot", [], code, scenario.variables, iso)
    time.sleep(8)
    machine.screenshot()
    machine.press("end")                # the last menu entry asks for an address
    machine.press("ret")
    time.sleep(45)
    machine.screenshot()
    machine.type(f"http://10.0.2.2:{server.server_port}/"
                 f"{os.path.basename(live_iso)}\n")
    time.sleep(60)
    machine.shell("f3", ["", SERIAL_SHELL], 600)
    machine.run("test -x /etc/praxis/install.sh")
    machine.run("findmnt / && losetup -a")
    # The live system must set up the network again by itself.
    machine.run("for i in $(seq 60); do getent hosts ci.guix.gnu.org && "
                "break; sleep 2; done; getent hosts ci.guix.gnu.org", 180)
    machine.run("herd status")
    machine.process.kill()
    machine.process.wait()


def main(iso, code, variables, work, *names):
    scenarios = {"whole-disk": install_whole_disk, "beside": install_beside,
                 "offline": install_offline, "netboot": netboot}
    failed = []
    for name in names:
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
