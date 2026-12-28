#!/usr/bin/python3
"""fake_iwd.py: a stand-in for iwd's D-Bus API (net.connman.iwd) for tests without Wi-Fi hardware.

It keeps iwd's rules that omarkable's Wi-Fi code depends on: saved networks are files in iwd's
storage folder (NAME.psk, NAME.open, NAME.8021x, a name with other characters than letters, digits,
space, - and _ written as = and its bytes in hex), a Network has a KnownNetwork while such a file
exists, Connect to a psk network reads the file's Passphrase (no file and no agent: NoAgent; the
wrong one: Failed), a connected open network gets its .open file, Forget deletes the file (and
disconnects from it), Powered false removes the Station and every Network.

  host tests   FakeIwd(store) with FakeBus(fake): the in-process bus omarkable-settings-root's Iwd
               class talks to (apps/barpanels/tests/test_barpanels.py)
  simulator    sudo python3 fake_iwd.py serve [--store DIR]   owns net.connman.iwd on the system bus
               (the simulator has no Wi-Fi; apps/barpanels/tests/sim-wifi-panel.sh sets it up)

The networks are made up (NETS); nothing here is anyone's real network.
"""
import os
import re
import sys

IWD = "net.connman.iwd"
ROOT = "/net/connman/iwd"
ADAPTER = ROOT + "/0"
DEV = ROOT + "/0/4"
NETS = [
    {"name": "omk-sim-home", "type": "psk", "password": "correct horse battery", "signal": -4500},
    {"name": "omk-sim-cafe", "type": "open", "signal": -6200},
    {"name": "omk-sim-neighbour", "type": "psk", "password": "not yours either", "signal": -7100},
    {"name": "omk-sim-office", "type": "8021x", "signal": -8000},
]


class FakeError(Exception):
    def __init__(self, name, message):
        Exception.__init__(self, "%s: %s" % (name, message))
        self.name, self.message = name, "%s: %s" % (name, message)


def file_name(name):
    b = name.encode("utf-8")
    return name if re.fullmatch(rb"[A-Za-z0-9 _-]+", b) else "=" + b.hex()


def name_of(stem):
    return bytes.fromhex(stem[1:]).decode("utf-8", "replace") if stem.startswith("=") else stem


def hexpath(name):
    return name.encode("utf-8").hex()


class FakeIwd:
    def __init__(self, store, nets=None, powered=True, connected=None):
        self.store = store
        self.nets = [dict(n) for n in (NETS if nets is None else nets)]
        self.powered = powered
        self.connected = connected
        self.calls = []

    # --- state
    def known(self):
        """{(name, type): file path} for every saved-network file in the store."""
        res = {}
        try:
            names = sorted(os.listdir(self.store))
        except OSError:
            names = []
        for f in names:
            stem, _, ext = f.rpartition(".")
            if ext in ("psk", "open", "8021x") and stem:
                res[(name_of(stem), ext)] = os.path.join(self.store, f)
        return res

    def net_path(self, n):
        return "%s/%s_%s" % (DEV, hexpath(n["name"]), n["type"])

    def known_path(self, name, kind):
        return "%s/%s_%s" % (ROOT, hexpath(name), kind)

    def objects(self):
        known = self.known()
        o = {ROOT: {IWD + ".AgentManager": {}},
             ADAPTER: {IWD + ".Adapter": {"Powered": self.powered, "Name": "phy0", "Model": "fake"}},
             DEV: {IWD + ".Device": {"Name": "wlan0", "Powered": self.powered, "Address": "00:11:22:33:44:55",
                                     "Adapter": ADAPTER, "Mode": "station"}}}
        if self.powered:
            st = {"State": "connected" if self.connected else "disconnected", "Scanning": False}
            if self.connected:
                st["ConnectedNetwork"] = self.net_path(self.by_name(self.connected))
            o[DEV][IWD + ".Station"] = st
            for n in self.nets:
                p = {"Name": n["name"], "Type": n["type"], "Connected": n["name"] == self.connected, "Device": DEV}
                if (n["name"], n["type"]) in known:
                    p["KnownNetwork"] = self.known_path(n["name"], n["type"])
                o[self.net_path(n)] = {IWD + ".Network": p}
        for (name, kind), f in known.items():
            o[self.known_path(name, kind)] = {IWD + ".KnownNetwork": {
                "Name": name, "Type": kind, "Hidden": False, "AutoConnect": True,
                "LastConnectedTime": "2026-12-25T12:00:00Z"}}
        return o

    def by_name(self, name):
        for n in self.nets:
            if n["name"] == name:
                return n
        return None

    def by_path(self, path):
        for n in self.nets:
            if self.net_path(n) == path:
                return n
        return None

    def ordered(self):
        if not self.powered:
            raise FakeError("org.freedesktop.DBus.Error.UnknownMethod", "no Station interface (powered off)")
        return [(self.net_path(n), n["signal"]) for n in sorted(self.nets, key=lambda n: -n["signal"])]

    # --- methods, as iwd answers them
    def call(self, path, iface, method, args=()):
        self.calls.append((path, iface, method, args))
        objs = self.objects()
        if iface == "org.freedesktop.DBus.ObjectManager" and method == "GetManagedObjects":
            return (objs,)
        if iface == "org.freedesktop.DBus.Properties" and method == "Get":
            i, name = args
            try:
                return (objs[path][i][name],)
            except KeyError:
                raise FakeError("org.freedesktop.DBus.Error.InvalidArgs", "no property %s.%s on %s" % (i, name, path))
        if iface == "org.freedesktop.DBus.Properties" and method == "Set":
            i, name, value = args
            if path == DEV and i == IWD + ".Device" and name == "Powered":
                self.powered = bool(value)
                if not self.powered:
                    self.connected = None
                return ()
            raise FakeError("org.freedesktop.DBus.Error.PropertyReadOnly", name)
        if iface == IWD + ".Station" and path == DEV:
            if not self.powered:
                raise FakeError("org.freedesktop.DBus.Error.UnknownMethod", "no Station interface (powered off)")
            if method == "Scan":
                return ()
            if method == "GetOrderedNetworks":
                return (self.ordered(),)
            if method == "Disconnect":
                if not self.connected:
                    raise FakeError(IWD + ".NotConnected", "Not connected")
                self.connected = None
                return ()
        if iface == IWD + ".Network" and method == "Connect":
            n = self.by_path(path)
            if not n or not self.powered:
                raise FakeError("org.freedesktop.DBus.Error.UnknownObject", path)
            if self.connected == n["name"]:
                raise FakeError(IWD + ".AlreadyConnected", "Already connected")
            f = self.known().get((n["name"], n["type"]))
            if n["type"] == "8021x":
                raise FakeError(IWD + ".NotConfigured", "Not configured")
            if n["type"] == "psk":
                if not f:
                    raise FakeError(IWD + ".NoAgent", "No Agent registered")
                with open(f, encoding="utf-8") as fh:
                    m = re.search(r"^Passphrase=(.*)$", fh.read(), re.M)
                if not m or m.group(1) != n["password"]:
                    raise FakeError(IWD + ".Failed", "Operation failed")
            if n["type"] == "open" and not f:
                with open(os.path.join(self.store, file_name(n["name"]) + ".open"), "w") as fh:
                    fh.write("")
            self.connected = n["name"]
            return ()
        if iface == IWD + ".KnownNetwork" and method == "Forget":
            for (name, kind), f in self.known().items():
                if self.known_path(name, kind) == path:
                    os.unlink(f)
                    if self.connected == name:
                        self.connected = None
                    return ()
            raise FakeError("org.freedesktop.DBus.Error.UnknownObject", path)
        raise FakeError("org.freedesktop.DBus.Error.UnknownMethod", "%s.%s on %s" % (iface, method, path))


# --- the in-process bus for host tests: the slice of Gio and GLib omarkable-settings-root uses
class _Variant:
    def __init__(self, sig, value):
        self.sig, self.value = sig, value

    def unpack(self):
        return _plain(self.value)


def _plain(v):
    if isinstance(v, _Variant):
        return v.unpack()
    if isinstance(v, tuple):
        return tuple(_plain(x) for x in v)
    if isinstance(v, list):
        return [_plain(x) for x in v]
    if isinstance(v, dict):
        return {k: _plain(x) for k, x in v.items()}
    return v


class _Result:
    def __init__(self, t):
        self.t = t

    def unpack(self):
        return self.t


class FakeGLib:
    Variant = _Variant
    Error = FakeError


class FakeGio:
    class DBusCallFlags:
        NONE = 0


class _Conn:
    def __init__(self, fake, owners):
        self.fake, self.owners = fake, owners

    def call_sync(self, dest, path, iface, method, args, _reply, _flags, _timeout, _cancel):
        a = _plain(args) if args is not None else ()
        if dest == "org.freedesktop.DBus" and method == "NameHasOwner":
            return _Result((a[0] in self.owners,))
        if dest != IWD:
            raise FakeError("org.freedesktop.DBus.Error.ServiceUnknown", dest)
        return _Result(self.fake.call(path, iface, method, a))


class FakeBus:
    """Stands in for omarkable-settings-root's Bus: .bus, .Gio, .GLib."""
    Gio = FakeGio
    GLib = FakeGLib

    def __init__(self, fake, owners=(IWD,)):
        self.bus = _Conn(fake, set(owners))


# --- the simulator: a real service on the system bus
XML = """<node>
 <interface name="org.freedesktop.DBus.ObjectManager">
  <method name="GetManagedObjects"><arg type="a{oa{sa{sv}}}" direction="out"/></method>
 </interface>
 <interface name="net.connman.iwd.Device">
  <property name="Name" type="s" access="read"/><property name="Powered" type="b" access="readwrite"/>
  <property name="Address" type="s" access="read"/><property name="Adapter" type="o" access="read"/>
  <property name="Mode" type="s" access="readwrite"/>
 </interface>
 <interface name="net.connman.iwd.Station">
  <method name="Scan"/><method name="Disconnect"/>
  <method name="GetOrderedNetworks"><arg type="a(on)" direction="out"/></method>
  <property name="State" type="s" access="read"/><property name="Scanning" type="b" access="read"/>
  <property name="ConnectedNetwork" type="o" access="read"/>
 </interface>
 <interface name="net.connman.iwd.Network">
  <method name="Connect"/>
  <property name="Name" type="s" access="read"/><property name="Type" type="s" access="read"/>
  <property name="Connected" type="b" access="read"/><property name="Device" type="o" access="read"/>
  <property name="KnownNetwork" type="o" access="read"/>
 </interface>
 <interface name="net.connman.iwd.KnownNetwork">
  <method name="Forget"/>
  <property name="Name" type="s" access="read"/><property name="Type" type="s" access="read"/>
  <property name="Hidden" type="b" access="read"/><property name="AutoConnect" type="b" access="readwrite"/>
  <property name="LastConnectedTime" type="s" access="read"/>
 </interface>
</node>"""
TYPES = {"Name": "s", "Powered": "b", "Address": "s", "Adapter": "o", "Mode": "s", "State": "s", "Scanning": "b",
         "ConnectedNetwork": "o", "Type": "s", "Connected": "b", "Device": "o", "KnownNetwork": "o", "Hidden": "b",
         "AutoConnect": "b", "LastConnectedTime": "s", "Model": "s"}


def serve(store):
    from gi.repository import Gio, GLib
    fake = FakeIwd(store)
    node = Gio.DBusNodeInfo.new_for_xml(XML)
    info = {i.name: i for i in node.interfaces}
    registered = {}

    def wrap(props):
        return {k: GLib.Variant(TYPES.get(k, "s"), v) for k, v in props.items()}

    def on_call(_c, _s, path, iface, method, params, inv):
        try:
            args = params.unpack() if params is not None else ()
            out = fake.call(path, iface, method, args)
            sync()
            if method == "GetManagedObjects":
                objs = {p: {i: wrap(pr) for i, pr in ifs.items()} for p, ifs in out[0].items()}
                inv.return_value(GLib.Variant("(a{oa{sa{sv}}})", (objs,)))
            elif method == "GetOrderedNetworks":
                inv.return_value(GLib.Variant("(a(on))", (out[0],)))
            else:
                inv.return_value(None)
        except FakeError as e:
            inv.return_dbus_error(e.name, e.message)

    def on_get(_c, _s, path, iface, name):
        try:
            v = fake.objects()[path][iface][name]
        except KeyError:
            return None
        return GLib.Variant(TYPES.get(name, "s"), v)

    def on_set(_c, _s, path, iface, name, value):
        try:
            fake.call(path, "org.freedesktop.DBus.Properties", "Set", (iface, name, value.unpack()))
        except FakeError:
            return False
        sync()
        return True

    def sync():
        """Register the object paths that exist now, drop the ones that went (Power off, Forget)."""
        want = {p: [i for i in ifs if i in info] for p, ifs in fake.objects().items()}
        want["/"] = ["org.freedesktop.DBus.ObjectManager"]
        for key in list(registered):
            p, i = key
            if i not in want.get(p, []):
                conn.unregister_object(registered.pop(key))
        for p, ifs in want.items():
            for i in ifs:
                if (p, i) not in registered:
                    registered[(p, i)] = conn.register_object(p, info[i], on_call, on_get, on_set)

    conn = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    sync()
    Gio.bus_own_name_on_connection(conn, IWD, Gio.BusNameOwnerFlags.NONE, None,
                                   lambda *_: sys.exit("fake_iwd: cannot own %s" % IWD))
    GLib.timeout_add_seconds(2, lambda: (sync(), True)[1])   # files added or removed by hand
    GLib.MainLoop().run()


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["serve"]:
        store = a[2] if a[1:2] == ["--store"] and len(a) == 3 else "/var/lib/iwd"
        os.makedirs(store, mode=0o700, exist_ok=True)
        serve(store)
    else:
        print(__doc__.strip(), file=sys.stderr)
        sys.exit(2)
