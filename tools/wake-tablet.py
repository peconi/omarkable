#!/usr/bin/env python3
"""wake-tablet.py: the sending half of tools/wake-tablet.sh. Standard library only, so it also runs on
another computer as `ssh HOST python3 - ARGS < tools/wake-tablet.py`.

  wake-tablet.py --mac MAC [--ip IP] [--broadcast ADDR] [--port 9] [--ssh-port 22]
                 [--mode both|magic|tcp] [--wait SECS]

- magic: the magic packet (6 bytes 0xff, then the MAC 16 times) as UDP to the broadcast address and,
  when the tablet's IP is known, to that IP as well, three times each. It wakes a tablet whose
  Wi-Fi driver turns the magic packet trigger into a firmware filter (omarkable-kernel, branch
  wip/wowlan).
- tcp: a TCP connection attempt to the tablet's SSH port. reMarkable's IW61x driver wakes the host on
  any TCP frame while it sleeps, so this wakes a tablet on the stock driver too.
- --wait SECS: keep trying the SSH port until the tablet answers (exit 0) or SECS pass (exit 1).

It never prints the MAC.
"""
import argparse
import re
import socket
import sys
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
    ap.add_argument("--broadcast", default="255.255.255.255")
    ap.add_argument("--port", type=int, default=9)
    ap.add_argument("--ssh-port", type=int, default=22)
    ap.add_argument("--mode", choices=("both", "magic", "tcp"), default="both")
    ap.add_argument("--wait", type=int, default=0)
    a = ap.parse_args()
    if not re.fullmatch(r"([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", a.mac):
        print("wake-tablet: not a MAC address")
        return 2
    if (a.mode == "tcp" or a.wait) and not a.ip:
        print("wake-tablet: the TCP nudge and --wait need the tablet's IP (IP= in the config)")
        return 2
    if a.mode in ("both", "magic"):
        targets = [a.broadcast] + ([a.ip] if a.ip and a.ip != a.broadcast else [])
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
        while time.time() - t0 < a.wait:
            if tcp_answers(a.ip, a.ssh_port, 2.0):
                print("the tablet answers on port %d after %.0f s" % (a.ssh_port, time.time() - t0))
                return 0
            time.sleep(1.0)
        print("no answer on port %d after %d s" % (a.ssh_port, a.wait))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
