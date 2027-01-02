# Tailscale

Tailscale puts the tablet on your tailnet, your private network of devices. omarkable runs it the way Omarchy does: upstream's `tailscaled` service, upstream's Tailscale item in the bar, and the `tailscale` command. Signing in happens on your phone: the tablet shows a QR code.

## 1. Turn it on and sign in

1. Add the Tailscale item to the bar once, if it is not there yet: in a terminal, run `omarchy plugin enable omarchy.tailscale`.
2. Turn Tailscale on: open the Tailscale item in the bar and switch it on. Or, in a terminal, run `tailscale up`. No sudo is needed.
3. Expected: within a few seconds a small window, "Tailscale sign-in", shows a QR code and the sign-in link, and a notification says the same.
4. Scan the QR code with your phone's camera and sign in to Tailscale there. Or open the link on any computer.
5. Expected: the window says "Signed in. Tailscale is connected.", a notification says "Tailscale connected", the window closes, and the bar's item shows Tailscale on.

In the window, `B` (or a tap on the link) opens the link in the browser on the tablet instead. `Q` or `Esc` closes the window; turning Tailscale on again brings it back.
In a terminal, `tailscale up` prints the link itself, as on any Linux computer; `tailscale up --qr` adds a QR code there.

Status: the steps up to the QR code and the link were run on a tablet in full mode on omarkable's kernel (2026-12-26). The sign-in itself, and traffic over the tailnet, are in progress.

## 2. Turn it off and on

- Off: switch it off in the bar's item, or run `tailscale down`. The service keeps running, as on Omarchy, so turning it on again is quick.
- On: the same switch, or `tailscale up`. Once you are signed in, it connects without asking again.
- After a restart, Tailscale starts by itself once you have turned it on the first time (full mode).
- To keep it off after restarts too: `sudo systemctl disable --now tailscaled`.

## 3. How it runs

| | Full mode | Light mode |
| --- | --- | --- |
| Daemon | upstream's `tailscaled.service`, as root, enabled the first time you turn Tailscale on | `tailscaled` as your user, started by `tailscale up` |
| Network | the kernel's TUN device (interface `tailscale0`) with omarkable's kernel; userspace networking with reMarkable's kernel | userspace networking (reMarkable's kernel has no TUN device) |
| Apps reach the tailnet | directly | through the SOCKS5 and HTTP proxy on `localhost:1055` (`ALL_PROXY=socks5h://localhost:1055`) |
| State | `/var/lib/tailscale`, kept on the reMarkable's data partition | `~/.local/state/tailscale` |

`omarkable-tailscale status` says which way it runs. `journalctl -u tailscaled` shows the daemon's log in full mode.

### 3.1 Your login survives a reinstall (full mode)

Tailscale's node key and login live on the reMarkable's data partition, next to your home (`omarkable/full-state/var/lib/tailscale`, shown at `/var/lib/tailscale`). Reinstalling full mode or writing a new system slot keeps them: the tablet comes back as the same device in your tailnet, still signed in. Before, the state lived in the system slot, so every reinstall signed you out and added a new device to the tailnet.

- The first start after this update moves an existing login there (copied and checked, then removed from the slot). Nothing to do.
- With a reMarkable passcode, Tailscale starts once you unlock your files with it, not before. It never starts without its saved login.
- `./uninstall-omarchy.sh --full` or `--all` asks about full mode's files on the tablet: typing REMOVE DATA deletes them, Tailscale's login among them; pressing Enter keeps them for the next install.
- `omarkable-storage status` shows where it lives (`system_state: /var/lib/tailscale (tailscale): data partition`).

## 4. Known limits

- omarkable's kernel has TUN, but not everything Tailscale's firewall rules use (no nftables, no `xt_mark`) and no policy routing. So Tailscale runs there with its firewall rules off (`netfilter-mode=off`; the tablet has no firewall of its own), its routes in the main table, and without IPv6 inside the tailnet (IPv4 tailnet addresses only). Using the tablet as an exit node or subnet router needs those rules, so it is not supported.
- With reMarkable's kernel (and in light mode) it runs in userspace networking: only apps that use the proxy reach tailnet devices.
- If Tailscale connects in full mode but tailnet devices do not answer, switch it to userspace networking and tell us: `sudo sed -i 's/^FLAGS=.*/FLAGS="--tun=userspace-networking --socks5-server=localhost:1055 --outbound-http-proxy-listen=localhost:1055"/' /etc/default/tailscaled`, then `sudo systemctl restart tailscaled`. Put `FLAGS=""` back to return.

More detail for developers: `apps/tailscale/install.sh` and [Packages](../packages.md), "VPN".
