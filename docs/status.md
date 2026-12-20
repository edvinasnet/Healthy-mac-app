# Status

A live overview of the Mac: one health score, eight cards and the apps using the most memory
or CPU. Readings are taken every 2 seconds while the screen is open and a HealthyMac window is on
screen; they stop when you leave it or when the window is hidden or covered. Nothing is stored; the small charts show the last 2 minutes.

## Where the numbers come from — `Status/SystemStats.swift`

Everything is read from the kernel or IOKit directly. No tool is run for the cards, and
nothing needs administrator rights or a privacy permission.

| Card | Source | Notes |
|---|---|---|
| **CPU** | `host_statistics(HOST_CPU_LOAD_INFO)` | Busy share of all cores between two readings. The counters wrap, so differences use wrapping subtraction. Load is the 1-minute load average. |
| **GPU** | IORegistry `IOAccelerator` → `PerformanceStatistics` → `Device Utilization %` | The busiest GPU. Shown as "–" if the driver doesn't report it. |
| **Memory** | `host_statistics64(HOST_VM_INFO64)`, `vm.swapusage`, `kern.memorystatus_level` | Used = app memory + wired + compressed, like Activity Monitor. Pressure is 100 − the share macOS says is still available. |
| **Battery** | `IOPowerSources`, IORegistry `AppleSmartBattery` | Charge, power source and adapter watts; cycle count, temperature, and health = full-charge capacity ÷ design capacity. Hidden details on Macs without a battery. |
| **Disk** | volume capacity of the home folder's volume | "Free" is what macOS can make available for important use. |
| **Network** | `getifaddrs` byte counters of `en*` and cellular interfaces | Tunnels (VPN) are left out so traffic isn't counted twice. |
| **Thermal** | `ProcessInfo.thermalState` | macOS's own verdict: Normal, Warm, Hot, Overheating. |

Not shown: CPU/GPU temperatures in degrees and fan speed. macOS only exposes those through
the System Management Controller, which has no public API.

## Health score — `HealthCheck.evaluate`

Starts at 100 and loses points for each problem found. Every deduction is listed on the card,
so the score is never a mystery.

| Check | Points |
|---|---|
| Disk free below 20% / 10% / 5% | 8 / 20 / 30 |
| Memory pressure warning / critical (the kernel's level) | 15 / 30 |
| Swap larger than half of the installed memory | 8 |
| Thermal state Warm / Hot / Overheating | 5 / 20 / 30 |
| Battery health below 80% / 70% | 8 / 15 |
| Load per core above 1.2 / 2 | 8 / 15 |

90 and up is Excellent, 70 Good, 50 Fair, below that Poor.

## Top apps and tools — `ProcessGroups`

One `ps -axww -o pid=,%cpu=,rss=,comm=` call every third reading (6 seconds). Processes are
grouped: everything inside an app bundle counts towards the outermost `.app` (helpers,
renderers, GPU processes), other processes are grouped by name. The ten largest groups are
shown, sorted by memory or CPU.

Memory here is resident size added up over the group, so it differs a little from Activity
Monitor's "Memory" column (which uses the physical footprint). CPU is percent of one core and
can exceed 100. To stop a process, use the Processes screen.
