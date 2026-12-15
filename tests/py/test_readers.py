"""Readers: /proc/meminfo, PSI, swap and zram, and oomctl's settings."""

import os
import textwrap

from fakehost import GIB, OOMCTL, UID, HostCase

from novrin_memory_guard import readers

KB = 1024

# Release 28: Fedora's user@.service drop-in sets 50% for 10 s on the user's manager.
OOMCTL_R28 = textwrap.dedent(f"""\
    Dry Run: no
    Swap Used Limit: 90.00%
    Default Memory Pressure Limit: 60.00%
    Default Memory Pressure Duration: 20s
    System Context:
    \tMemory: Used: 11.2G, Total: 15.3G
    \tSwap: Used: 1.1G, Total: 7.9G
    Swap Monitored CGroups:
    \tPath: /
    \t\tSwap Usage: (see System Context)
    Memory Pressure Monitored CGroups:
    \tPath: /user.slice/user-{UID}.slice/user@{UID}.service
    \t\tMemory Pressure Limit: 50.00%
    \t\tMemory Pressure Duration: 10s
    \t\tPressure: Avg10: 0.00, Avg60: 0.00, Avg300: 0.00, Total: 0
    \t\tCurrent Memory Usage: 9.1G
    \tPath: /system.slice
    \t\tMemory Pressure Limit: 80.00%
    \t\tMemory Pressure Duration: 30s
    """)

# No user manager listed: oomd uses its defaults for it.
OOMCTL_NO_USER = textwrap.dedent("""\
    Dry Run: no
    Swap Used Limit: 85.00%
    Default Memory Pressure Limit: 60.00%
    Default Memory Pressure Duration: 1min 30s
    System Context:
    \tMemory: Used: 9.5G, Total: 15.3G
    Memory Pressure Monitored CGroups:
    \tPath: /system.slice
    \t\tMemory Pressure Limit: 80.00%
    \t\tMemory Pressure Duration: 20s
    """)


class Meminfo(HostCase):
    def test_meminfo_and_memory(self):
        self.host.write("proc/meminfo", "MemTotal:       16000000 kB\nMemAvailable:    4000000 kB\n"
                                        "Active(anon):     123 kB\nHugePages_Total:       0\n")
        info = readers.meminfo()
        self.assertEqual(info["MemTotal"], 16000000 * KB)
        self.assertEqual(info["Active(anon)"], 123 * KB)
        self.assertNotIn("HugePages_Total", info)
        self.assertEqual(readers.memory(), {"total": 16000000 * KB, "available": 4000000 * KB,
                                            "used": 12000000 * KB})

    def test_missing_meminfo(self):
        os.remove(self.host.p("proc/meminfo"))
        self.assertEqual(readers.memory(), {"total": 0, "available": 0, "used": 0})


class Pressure(HostCase):
    def test_pressure_from_proc(self):
        self.host.set_pressure(12.5, full10=3.25, some300=4.0)
        p = readers.pressure()
        self.assertEqual((p["some"]["avg10"], p["some"]["avg300"], p["full"]["avg10"]), (12.5, 4.0, 3.25))

    def test_pressure_missing_or_without_full(self):
        self.host.write("proc/pressure/memory", "some avg10=1.00 avg60=2.00 avg300=3.00 total=1\n")
        self.assertEqual(readers.pressure()["full"], {"avg10": 0.0, "avg60": 0.0, "avg300": 0.0})
        os.remove(self.host.p("proc/pressure/memory"))
        self.assertIsNone(readers.pressure())


class Swap(HostCase):
    def test_zram_swap(self):
        self.host.set_memory(total=15.3, available=6.0, swap_total=8.0, swap_free=6.0)
        sw = readers.swap()
        self.assertEqual(sw["total"], int(8.0 * GIB / KB) * KB)
        self.assertEqual(sw["used"], sw["total"] - int(6.0 * GIB / KB) * KB)
        self.assertEqual(sw["zram"], {"original": int(3.9 * GIB), "compressed": int(1.5 * GIB)})

    def test_missing_zram_device(self):
        self.host.write("proc/swaps", "Filename\tType\tSize\tUsed\tPriority\n"
                                      "/dev/zram0  partition\t8388604\t0\t100\n/dev/zram1  partition\t1\t0\t100\n")
        self.assertEqual(readers.swap()["zram"], {"original": int(3.9 * GIB), "compressed": int(1.5 * GIB)})
        os.remove(self.host.p("sys/block/zram0/mm_stat"))
        self.assertIsNone(readers.swap()["zram"])

    def test_disk_swap_has_no_zram(self):
        self.host.write("proc/swaps", "Filename\tType\tSize\tUsed\tPriority\n/swapfile  file\t8388604\t0\t-2\n")
        self.assertIsNone(readers.swap()["zram"])


class Oomctl(HostCase):
    def test_sample_80_20(self):
        self.host.set_oomctl(OOMCTL)
        o = readers.oomd()
        self.assertEqual((o["pressureLimit"], o["pressureDurationSec"], o["swapLimit"]), (80.0, 20, 90.0))

    def test_release_28_50_10(self):
        self.assertEqual(readers.parse_oomctl(OOMCTL_R28, UID),
                         {"pressureLimit": 50.0, "pressureDurationSec": 10, "swapLimit": 90.0})

    def test_without_user_manager_uses_defaults(self):
        self.assertEqual(readers.parse_oomctl(OOMCTL_NO_USER, UID),
                         {"pressureLimit": 60.0, "pressureDurationSec": 90, "swapLimit": 85.0})

    def test_oomctl_fails(self):
        self.host.set_oomctl("Failed to connect to systemd-oomd\n", rc=1)
        self.host.set_systemctl(active={"systemd-oomd": "active"})
        self.assertEqual(readers.oomd(), {"active": True, "pressureLimit": None, "pressureDurationSec": None,
                                          "swapLimit": None})
        self.host.set_systemctl(active={})
        self.assertFalse(readers.oomd()["active"])
