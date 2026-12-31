#!/usr/bin/env python3
"""wake-tablet.py: the sending half of tools/wake-tablet.sh. Standard library only, so it also runs on
another computer as `ssh HOST python3 - ARGS < tools/wake-tablet.py`.

  wake-tablet.py --mac MAC [--ip IP] [--name omarkable.local] [--broadcast ADDR] [--port 9]
                 [--ssh-port 22] [--mode both|magic|tcp] [--wait SECS]

- magic: the magic packet (6 bytes 0xff, then the MAC 16 times) as UDP to the broadcast address and,
  when the tablet's IP is known, to that IP as well, three times each. It wakes a tablet whose
  Wi-Fi driver turns the magic packet trigger into a firmware filter (omarkable-kernel, branch
  wip/wowlan).
- tcp: a TCP connection attempt to the tablet's SSH port. reMarkable's IW61x driver wakes the host on
  any TCP frame while it sleeps, so this wakes a tablet on the stock driver too. On omarkable's kernel
  with Wakes on set to Magic packet (the default) it does not, and neither does a plain ssh.
- --wait SECS: keep trying the SSH port until the tablet answers (exit 0) or SECS pass (exit 1), at
  every address it may have: --ip, the address this host's neighbor (ARP) table holds for --mac, and
  --name (mDNS; it answers only while the tablet is awake). So a tablet whose router gave it another
  address is found instead of looking offline. A network wake lasts 30 s with no SSH session: --wait
  must run right after the packet (it does), and a check must use this tool, never a plain ssh.

It never prints the MAC.
"""
import argparse
import re
import socket
import subprocess
import sys
import threading
import time


def magic_packet(mac):
    return b"\xff" * 6 + bytes.fromhex(mac.replace(":", "")) * 16


def send_magic(mac, targets, port):
    pkt = magic_packet(mac)
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sent = 0
    for t in targets:
        try:
            for _ in range(3):
                s.sendto(pkt, (t, port))
            sent += 1
        except OSError as e:
            print("magic packet to %s: %s" % (t, e))
    s.close()
    return sent


def mac_key(mac):
    """A MAC as 6 numbers: macOS's arp prints octets without their leading zero (2:6f:...)."""
    try:
        parts = [int(x, 16) for x in re.split(r"[:-]", mac.strip())]
    except ValueError:
        return None
    return tuple(parts) if len(parts) == 6 and all(0 <= x <= 255 for x in parts) else None


def neighbor_ips(mac):
    """The IPv4 addresses this host's neighbor table holds for MAC: `arp -an` (macOS, BSD, Linux net-tools),
    `ip -4 neigh` and /proc/net/arp (Linux). The tablet answers ARP while it sleeps (the firmware's ARP
    offload), so its entry stays fresh."""
    want, found = mac_key(mac), []
    texts = []
    for cmd in (["arp", "-an"], ["ip", "-4", "neigh", "show"]):
        try:
            texts.append(subprocess.run(cmd, capture_output=True, text=True, timeout=3).stdout)
        except (OSError, subprocess.SubprocessError):
            pass
    try:
        with open("/proc/net/arp") as f:
            texts.append(f.read())
    except OSError:
        pass
    ip_re = r"(\d{1,3}(?:\.\d{1,3}){3})"
    mac_re = r"([0-9a-fA-F]{1,2}(?::[0-9a-fA-F]{1,2}){5})"
    for text in texts:
        for line in text.splitlines():
            ip, hw = re.search(ip_re, line), re.search(mac_re, line)
            if ip and hw and mac_key(hw.group(1)) == want and ip.group(1) not in found:
                found.append(ip.group(1))
    return found


def resolve(name, timeout=2.0):
    """NAME's IPv4 addresses (mDNS for .local), given up after TIMEOUT: an unanswered .local lookup can
    take several seconds."""
    got = []

    def look():
        try:
            for info in socket.getaddrinfo(name, None, socket.AF_INET, socket.SOCK_STREAM):
                if info[4][0] not in got:
                    got.append(info[4][0])
        except (OSError, UnicodeError):
            pass
    if not name:
        return []
    t = threading.Thread(target=look, daemon=True)
    t.start()
    t.join(timeout)
    return list(got)


def candidates(ip, mac, name):
    """(address, where it came from) for every address the tablet may have now, IP= first."""
    out = []
    for addrs, why in (([ip] if ip else [], "IP= in wake.conf"), (neighbor_ips(mac), "this host's neighbor table"),
                       (resolve(name), name)):
        for a in addrs:
            if a not in [x for x, _ in out]:
                out.append((a, why))
    return out


def first_answer(cands, port, timeout):
    """The first (address, where) whose PORT accepts a TCP connection, all tried at once; None if none."""
    hit = []

    def knock(c):
        if tcp_answers(c[0], port, timeout):
            hit.append(c)
    ts = [threading.Thread(target=knock, args=(c,), daemon=True) for c in cands]
    for t in ts:
        t.start()
    for t in ts:
        t.join(timeout + 1)
    return hit[0] if hit else None


def tcp_answers(ip, port, timeout):
    try:
        with socket.create_connection((ip, port), timeout=timeout):
            return True
    except OSError:
        return False


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--mac", required=True)
    ap.add_argument("--ip", default="")
    ap.add_argument("--name", default="omarkable.local")
    ap.add_argument("--broadcast", default="255.255.255.255")
    ap.add_argument("--port", type=int, default=9)
    ap.add_argument("--ssh-port", type=int, default=22)
    ap.add_argument("--mode", choices=("both", "magic", "tcp"), default="both")
    ap.add_argument("--wait", type=int, default=0)
    a = ap.parse_args()
    if not re.fullmatch(r"([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", a.mac):
        print("wake-tablet: not a MAC address")
        return 2
    if a.mode == "tcp" and not a.ip:
        print("wake-tablet: the TCP nudge needs the tablet's IP (IP= in the config)")
        return 2
    if a.mode in ("both", "magic"):
        targets = [a.broadcast] + ([a.ip] if a.ip and a.ip != a.broadcast else [])
        for n in neighbor_ips(a.mac):   # the address it has now, when the router gave it another one
            if n not in targets:
                targets.append(n)
        n = send_magic(a.mac, targets, a.port)
        print("magic packet sent to %d address%s (UDP port %d)" % (n, "" if n == 1 else "es", a.port))
    if a.mode in ("both", "tcp") and a.ip:
        up = tcp_answers(a.ip, a.ssh_port, 1.5)
        print("TCP nudge to port %d: %s" % (a.ssh_port, "the tablet answers" if up else "sent (no answer yet)"))
        if up and a.wait:
            print("the tablet answers on port %d after 0 s" % a.ssh_port)
            return 0
    if a.wait:
        t0 = time.time()
        tried = []
        while time.time() - t0 < a.wait:
            cands = candidates(a.ip, a.mac, a.name)
            tried += [c for c in cands if c not in tried]
            hit = first_answer(cands, a.ssh_port, 2.0)
            if hit:
                print("the tablet answers on port %d at %s (%s) after %.0f s"
                      % (a.ssh_port, hit[0], hit[1], time.time() - t0))
                if a.ip and hit[0] != a.ip:
                    print("note: IP= in wake.conf is %s; the tablet is at %s now (update IP=, or reserve its "
                          "address in the router)" % (a.ip, hit[0]))
                return 0
            time.sleep(1.0)
        print("no answer on port %d after %d s (tried %s)" % (
            a.ssh_port, a.wait, ", ".join("%s (%s)" % c for c in tried) or "no address: set IP= in wake.conf"))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
