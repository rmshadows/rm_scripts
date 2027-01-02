#!/usr/bin/env python3
"""生成、查看、改写 KVM 域 XML。给 kvm_hw.sh 调用。"""

from __future__ import annotations

import argparse
import sys
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path

KVM_NS = "https://systweak.local/kvm"
ET.register_namespace("kvm", KVM_NS)


def die(msg: str, code: int = 1) -> None:
    print(msg, file=sys.stderr)
    raise SystemExit(code)


def parse_xml(text: str) -> ET.Element:
    try:
        return ET.fromstring(text)
    except ET.ParseError as exc:
        die(f"XML 无法解析: {exc}")
        raise


def dump(root: ET.Element) -> str:
    return ET.tostring(root, encoding="unicode")


def child(parent: ET.Element, tag: str) -> ET.Element | None:
    return parent.find(tag)


def ensure(parent: ET.Element, tag: str) -> ET.Element:
    node = parent.find(tag)
    if node is None:
        node = ET.SubElement(parent, tag)
    return node


def devices(root: ET.Element) -> ET.Element:
    return ensure(root, "devices")


def os_node(root: ET.Element) -> ET.Element:
    return ensure(root, "os")


def features(root: ET.Element) -> ET.Element:
    return ensure(root, "features")


def metadata_os(root: ET.Element) -> str:
    meta = root.find("metadata")
    if meta is None:
        return ""
    node = meta.find(f"{{{KVM_NS}}}os")
    if node is None or not (node.text or "").strip():
        return ""
    return node.text.strip()


def set_metadata_os(root: ET.Element, os_id: str) -> None:
    if not os_id:
        return
    meta = ensure(root, "metadata")
    node = meta.find(f"{{{KVM_NS}}}os")
    if node is None:
        node = ET.SubElement(meta, f"{{{KVM_NS}}}os")
    node.text = os_id


def firmware_of(root: ET.Element) -> str:
    loader = os_node(root).find("loader")
    if loader is None or not (loader.text or "").strip():
        return "bios"
    path = loader.text.strip().lower()
    if ".ms." in path or "secboot" in path:
        return "uefi-sb"
    return "uefi"


def first_disk(root: ET.Element) -> ET.Element | None:
    for disk in devices(root).findall("disk"):
        if disk.get("device") == "disk":
            return disk
    return None


def disk_bus_of(disk: ET.Element | None) -> str:
    if disk is None:
        return ""
    target = disk.find("target")
    if target is None:
        return ""
    return target.get("bus") or ""


def disk_target_of(disk: ET.Element | None) -> str:
    if disk is None:
        return ""
    target = disk.find("target")
    if target is None:
        return ""
    return target.get("dev") or ""


def nic_model_of(root: ET.Element) -> str:
    iface = devices(root).find("interface")
    if iface is None:
        return ""
    model = iface.find("model")
    if model is None:
        return ""
    return model.get("type") or ""


def video_model_of(root: ET.Element) -> str:
    video = devices(root).find("video")
    if video is None:
        return ""
    model = video.find("model")
    if model is None:
        return ""
    return model.get("type") or ""


def tpm_of(root: ET.Element) -> str:
    tpm = devices(root).find("tpm")
    return "1" if tpm is not None else "0"


def cdroms(root: ET.Element) -> list[ET.Element]:
    return [d for d in devices(root).findall("disk") if d.get("device") == "cdrom"]


def cdrom_path(disk: ET.Element) -> str:
    source = disk.find("source")
    if source is None:
        return ""
    return source.get("file") or ""


def virtio_iso_of(root: ET.Element) -> str:
    for disk in cdroms(root):
        path = cdrom_path(disk)
        name = Path(path).name.lower()
        if "virtio-win" in name or "virtio_win" in name:
            return path
    return ""


def used_targets(root: ET.Element) -> set[str]:
    found: set[str] = set()
    for disk in devices(root).findall("disk"):
        target = disk.find("target")
        if target is not None and target.get("dev"):
            found.add(target.get("dev") or "")
    return found


def next_sata_target(root: ET.Element, prefer: str = "") -> str:
    used = used_targets(root)
    if prefer and prefer not in used:
        return prefer
    for letter in "abcdefghijklmnopqrstuvwxyz":
        name = f"sd{letter}"
        if name not in used:
            return name
    die("没有空闲的 SATA 设备名")
    return "sdz"


def next_virtio_target(root: ET.Element, prefer: str = "vda") -> str:
    used = used_targets(root)
    if prefer and prefer not in used:
        return prefer
    for letter in "abcdefghijklmnopqrstuvwxyz":
        name = f"vd{letter}"
        if name not in used:
            return name
    die("没有空闲的 VirtIO 设备名")
    return "vdz"


def set_disk_target(disk: ET.Element, dev: str, bus: str) -> None:
    target = disk.find("target")
    if target is None:
        target = ET.SubElement(disk, "target")
    target.set("dev", dev)
    target.set("bus", bus)
    for addr in list(disk.findall("address")):
        disk.remove(addr)
    boot = disk.find("boot")
    if boot is not None:
        disk.remove(boot)


def add_cdrom(root: ET.Element, path: str, dev: str) -> None:
    disk = ET.SubElement(devices(root), "disk", {"type": "file", "device": "cdrom"})
    ET.SubElement(disk, "driver", {"name": "qemu", "type": "raw"})
    ET.SubElement(disk, "source", {"file": path})
    ET.SubElement(disk, "target", {"dev": dev, "bus": "sata"})
    ET.SubElement(disk, "readonly")


def set_firmware(root: ET.Element, mode: str, loader: str, nvram_tmpl: str, nvram: str) -> None:
    os_el = os_node(root)
    for tag in ("loader", "nvram", "bootmenu"):
        for node in list(os_el.findall(tag)):
            os_el.remove(node)
    feat = features(root)
    smm = feat.find("smm")
    if mode == "bios":
        if smm is not None:
            feat.remove(smm)
        return
    if not loader or not nvram_tmpl or not nvram:
        die("UEFI 需要 loader、nvram 模板和 nvram 路径")
    loader_el = ET.Element("loader", {"readonly": "yes", "type": "pflash"})
    loader_el.text = loader
    nvram_el = ET.Element("nvram", {"template": nvram_tmpl})
    nvram_el.text = nvram
    bootmenu = ET.Element("bootmenu", {"enable": "yes"})
    type_el = os_el.find("type")
    insert_at = list(os_el).index(type_el) + 1 if type_el is not None else 0
    os_el.insert(insert_at, loader_el)
    os_el.insert(insert_at + 1, nvram_el)
    os_el.insert(insert_at + 2, bootmenu)
    if mode == "uefi-sb":
        if smm is None:
            smm = ET.SubElement(feat, "smm")
        smm.set("state", "on")
    elif smm is not None and smm.get("state") == "on":
        # 普通 UEFI 不强制关 SMM，避免误伤已有配置
        pass


def set_tpm(root: ET.Element, enabled: bool) -> None:
    devs = devices(root)
    for tpm in list(devs.findall("tpm")):
        devs.remove(tpm)
    if not enabled:
        return
    tpm = ET.SubElement(devs, "tpm", {"model": "tpm-crb"})
    ET.SubElement(tpm, "backend", {"type": "emulator", "version": "2.0"})


def set_nic(root: ET.Element, model: str) -> None:
    iface = devices(root).find("interface")
    if iface is None:
        die("这台虚拟机没有网卡")
    node = iface.find("model")
    if node is None:
        node = ET.SubElement(iface, "model")
    node.set("type", model)


def set_video(root: ET.Element, model: str) -> None:
    video = devices(root).find("video")
    if video is None:
        video = ET.SubElement(devices(root), "video")
    node = video.find("model")
    if node is None:
        node = ET.SubElement(video, "model")
    node.set("type", model)
    node.set("heads", node.get("heads") or "1")
    node.set("primary", "yes")


def set_primary_disk_bus(root: ET.Element, bus: str) -> None:
    disk = first_disk(root)
    if disk is None:
        die("这台虚拟机没有系统盘")
    current = disk_target_of(disk)
    if bus == "virtio":
        dev = current if current.startswith("vd") else next_virtio_target(root, "vda")
        set_disk_target(disk, dev, "virtio")
        return
    if bus == "sata":
        target = disk.find("target")
        if target is not None:
            target.set("dev", "")
        prefer = "sdb" if any(
            (d.find("target") is not None and d.find("target").get("dev") == "sda")
            for d in cdroms(root)
        ) else "sda"
        dev = current if current.startswith("sd") else next_sata_target(root, prefer)
        set_disk_target(disk, dev, "sata")
        return
    die(f"不支持的磁盘总线: {bus}")


def attach_virtio_iso(root: ET.Element, path: str) -> None:
    existing = virtio_iso_of(root)
    if existing:
        for disk in cdroms(root):
            if cdrom_path(disk) == existing:
                source = disk.find("source")
                if source is None:
                    source = ET.SubElement(disk, "source")
                source.set("file", path)
                return
    add_cdrom(root, path, next_sata_target(root, "sdb" if "sda" in used_targets(root) else "sda"))


def attach_cdrom_path(root: ET.Element, path: str) -> None:
    for disk in cdroms(root):
        if cdrom_path(disk) == path:
            return
    add_cdrom(root, path, next_sata_target(root, "sdb" if "sda" in used_targets(root) else "sda"))


def ensure_memory_backing(root: ET.Element) -> None:
    backing = root.find("memoryBacking")
    if backing is None:
        backing = ET.Element("memoryBacking")
        insert_at = 0
        for idx, node in enumerate(list(root)):
            if node.tag in ("name", "uuid", "title", "description", "memory", "currentMemory", "maxMemory"):
                insert_at = idx + 1
        root.insert(insert_at, backing)
    source = ensure(backing, "source")
    source.set("type", "memfd")
    access = ensure(backing, "access")
    access.set("mode", "shared")


def ensure_guest_agent(root: ET.Element) -> None:
    for channel in devices(root).findall("channel"):
        target = channel.find("target")
        if target is not None and target.get("name") == "org.qemu.guest_agent.0":
            return
    channel = ET.SubElement(devices(root), "channel", {"type": "unix"})
    ET.SubElement(channel, "target", {"type": "virtio", "name": "org.qemu.guest_agent.0"})


def ensure_virtiofs(root: ET.Element) -> None:
    ensure_memory_backing(root)
    virtiofsd = Path("/usr/libexec/virtiofsd")
    for fs in devices(root).findall("filesystem"):
        driver = fs.find("driver")
        if driver is None:
            driver = ET.Element("driver")
            fs.insert(0, driver)
        driver.set("type", "virtiofs")
        if virtiofsd.is_file() and fs.find("binary") is None:
            binary = ET.Element("binary")
            binary.set("path", str(virtiofsd))
            binary.set("xattr", "on")
            fs.insert(1, binary)


def detach_virtio_iso(root: ET.Element) -> None:
    path = virtio_iso_of(root)
    if not path:
        return
    devs = devices(root)
    for disk in list(cdroms(root)):
        if cdrom_path(disk) == path:
            devs.remove(disk)


def inspect_text(root: ET.Element) -> str:
    disk = first_disk(root)
    loader = os_node(root).find("loader")
    nvram = os_node(root).find("nvram")
    machine = ""
    type_el = os_node(root).find("type")
    if type_el is not None:
        machine = type_el.get("machine") or ""
    lines = [
        f"os={metadata_os(root) or 'unknown'}",
        f"firmware={firmware_of(root)}",
        f"loader={(loader.text or '').strip() if loader is not None else ''}",
        f"nvram={(nvram.text or '').strip() if nvram is not None else ''}",
        f"disk_bus={disk_bus_of(disk)}",
        f"disk_target={disk_target_of(disk)}",
        f"nic={nic_model_of(root)}",
        f"video={video_model_of(root)}",
        f"tpm={tpm_of(root)}",
        f"virtio_iso={virtio_iso_of(root)}",
        f"machine={machine}",
        f"smm={'1' if features(root).find('smm') is not None and features(root).find('smm').get('state') == 'on' else '0'}",
    ]
    return "\n".join(lines) + "\n"


def generate(args: argparse.Namespace) -> str:
    boot = []
    if args.iso:
        boot.append("cdrom")
    boot.append("hd")

    root = ET.Element("domain", {"type": "kvm"})
    ET.SubElement(root, "name").text = args.name
    ET.SubElement(root, "uuid").text = str(uuid.uuid4())
    mem = ET.SubElement(root, "memory", {"unit": "KiB"})
    mem.text = str(args.mem_kib)
    cur = ET.SubElement(root, "currentMemory", {"unit": "KiB"})
    cur.text = str(args.mem_kib)
    vcpu = ET.SubElement(root, "vcpu", {"placement": "static"})
    vcpu.text = str(args.vcpus)

    os_el = ET.SubElement(root, "os")
    ET.SubElement(os_el, "type", {"arch": "x86_64", "machine": args.machine}).text = "hvm"
    for dev in boot:
        ET.SubElement(os_el, "boot", {"dev": dev})

    feat = ET.SubElement(root, "features")
    ET.SubElement(feat, "acpi")
    ET.SubElement(feat, "apic")
    ET.SubElement(feat, "vmport", {"state": "off"})
    ET.SubElement(root, "cpu", {"mode": "host-passthrough", "check": "none", "migratable": "on"})
    clock = "localtime" if args.os_id.startswith("win") else "utc"
    ET.SubElement(root, "clock", {"offset": clock})
    ET.SubElement(root, "on_poweroff").text = "destroy"
    ET.SubElement(root, "on_reboot").text = "restart"
    ET.SubElement(root, "on_crash").text = "destroy"

    set_metadata_os(root, args.os_id)
    set_firmware(root, args.firmware, args.loader, args.nvram_template, args.nvram)
    if args.os_id.startswith("win"):
        ensure_memory_backing(root)

    devs = ET.SubElement(root, "devices")
    ET.SubElement(devs, "emulator").text = "/usr/bin/qemu-system-x86_64"

    disk = ET.SubElement(devs, "disk", {"type": "file", "device": "disk"})
    ET.SubElement(disk, "driver", {"name": "qemu", "type": "qcow2"})
    ET.SubElement(disk, "source", {"file": args.disk})
    if args.disk_bus == "sata":
        target_dev = "sdb" if args.iso or args.virtio_iso else "sda"
        ET.SubElement(disk, "target", {"dev": target_dev, "bus": "sata"})
    else:
        ET.SubElement(disk, "target", {"dev": "vda", "bus": "virtio"})

    if args.iso:
        add_cdrom(root, args.iso, "sda")
    if args.virtio_iso:
        attach_virtio_iso(root, args.virtio_iso)

    iface = ET.SubElement(devs, "interface", {"type": "network"})
    ET.SubElement(iface, "source", {"network": "default"})
    ET.SubElement(iface, "model", {"type": args.nic})

    graphics = ET.SubElement(
        devs, "graphics", {"type": "spice", "autoport": "yes", "listen": "127.0.0.1"}
    )
    ET.SubElement(graphics, "listen", {"type": "address", "address": "127.0.0.1"})
    video = ET.SubElement(devs, "video")
    ET.SubElement(video, "model", {"type": args.video, "heads": "1", "primary": "yes"})

    channel = ET.SubElement(devs, "channel", {"type": "unix"})
    ET.SubElement(channel, "target", {"type": "virtio", "name": "org.qemu.guest_agent.0"})
    spice = ET.SubElement(devs, "channel", {"type": "spicevmc"})
    ET.SubElement(spice, "target", {"type": "virtio", "name": "com.redhat.spice.0"})
    ET.SubElement(devs, "input", {"type": "tablet", "bus": "usb"})
    ET.SubElement(devs, "input", {"type": "keyboard", "bus": "ps2"})
    ET.SubElement(devs, "memballoon", {"model": "virtio"})
    rng = ET.SubElement(devs, "rng", {"model": "virtio"})
    ET.SubElement(rng, "backend", {"model": "random"}).text = "/dev/urandom"

    if args.tpm:
        set_tpm(root, True)
    return dump(root) + "\n"


def read_stdin_xml() -> ET.Element:
    text = sys.stdin.read()
    if not text.strip():
        die("没有读到 XML")
    return parse_xml(text)


def main() -> None:
    parser = argparse.ArgumentParser(description="KVM XML 工具")
    sub = parser.add_subparsers(dest="cmd", required=True)

    gen = sub.add_parser("generate")
    gen.add_argument("--name", required=True)
    gen.add_argument("--disk", required=True)
    gen.add_argument("--mem-kib", required=True, type=int)
    gen.add_argument("--vcpus", required=True, type=int)
    gen.add_argument("--machine", required=True)
    gen.add_argument("--os-id", default="linux")
    gen.add_argument("--firmware", default="bios", choices=("bios", "uefi", "uefi-sb"))
    gen.add_argument("--disk-bus", default="virtio", choices=("virtio", "sata"))
    gen.add_argument("--nic", default="virtio")
    gen.add_argument("--video", default="virtio")
    gen.add_argument("--tpm", action="store_true")
    gen.add_argument("--iso", default="")
    gen.add_argument("--virtio-iso", default="")
    gen.add_argument("--loader", default="")
    gen.add_argument("--nvram-template", default="")
    gen.add_argument("--nvram", default="")

    sub.add_parser("inspect")

    fw = sub.add_parser("set-firmware")
    fw.add_argument("--mode", required=True, choices=("bios", "uefi", "uefi-sb"))
    fw.add_argument("--loader", default="")
    fw.add_argument("--nvram-template", default="")
    fw.add_argument("--nvram", default="")

    bus = sub.add_parser("set-disk-bus")
    bus.add_argument("--bus", required=True, choices=("virtio", "sata"))

    nic = sub.add_parser("set-nic")
    nic.add_argument("--model", required=True)

    video = sub.add_parser("set-video")
    video.add_argument("--model", required=True)

    tpm = sub.add_parser("set-tpm")
    tpm.add_argument("--enabled", required=True, choices=("0", "1"))

    att = sub.add_parser("attach-virtio-iso")
    att.add_argument("--path", required=True)

    sub.add_parser("detach-virtio-iso")

    cd = sub.add_parser("attach-cdrom")
    cd.add_argument("--path", required=True)

    sub.add_parser("ensure-virtiofs")
    sub.add_parser("ensure-guest-agent")

    meta = sub.add_parser("set-os")
    meta.add_argument("--os-id", required=True)

    args = parser.parse_args()
    if args.cmd == "generate":
        sys.stdout.write(generate(args))
        return

    root = read_stdin_xml()
    if args.cmd == "inspect":
        sys.stdout.write(inspect_text(root))
        return
    if args.cmd == "set-firmware":
        set_firmware(root, args.mode, args.loader, args.nvram_template, args.nvram)
    elif args.cmd == "set-disk-bus":
        set_primary_disk_bus(root, args.bus)
    elif args.cmd == "set-nic":
        set_nic(root, args.model)
    elif args.cmd == "set-video":
        set_video(root, args.model)
    elif args.cmd == "set-tpm":
        set_tpm(root, args.enabled == "1")
    elif args.cmd == "attach-virtio-iso":
        attach_virtio_iso(root, args.path)
    elif args.cmd == "detach-virtio-iso":
        detach_virtio_iso(root)
    elif args.cmd == "attach-cdrom":
        attach_cdrom_path(root, args.path)
    elif args.cmd == "ensure-virtiofs":
        ensure_virtiofs(root)
    elif args.cmd == "ensure-guest-agent":
        ensure_guest_agent(root)
    elif args.cmd == "set-os":
        set_metadata_os(root, args.os_id)
    else:
        die(f"未知命令: {args.cmd}")
    sys.stdout.write(dump(root) + "\n")


if __name__ == "__main__":
    main()
